import AVFoundation

struct Snapshot: Sendable {
    let data: Data
    /// Frigate sends its last saved frame when a camera is down.
    let isStale: Bool
}

/// Talks to Frigate's HTTP API, logging in when the server asks for it.
actor FrigateClient {
    nonisolated let server: FrigateServer
    private let password: String?
    private let trust: CertificateTrust
    private let session: URLSession
    private var loginTask: Task<Void, any Error>?
    private var relay: VideoRelay?

    init(
        server: FrigateServer,
        password: String?,
        configuration: URLSessionConfiguration = .ephemeral
    ) {
        self.server = server
        self.password = password
        trust = CertificateTrust(trustedFingerprint: server.trustedFingerprint)
        configuration.timeoutIntervalForRequest = 10
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: configuration, delegate: trust, delegateQueue: nil)
    }

    deinit { session.finishTasksAndInvalidate() }

    /// Returns a client once the server has answered as Frigate, trying other
    /// spellings of a short host name if the first can't be found.
    static func connect(to server: FrigateServer, password: String?) async throws -> FrigateClient {
        for candidate in [server] + server.alternatives {
            let client = FrigateClient(server: candidate, password: password)
            do {
                _ = try await client.version()
                _ = try await client.cameras()
                return client
            } catch FrigateError.hostNotFound {
                continue
            }
        }
        throw FrigateError.hostNotFound
    }

    func version() async throws -> String {
        if server.isDemo { return "Demo" }
        let (data, _) = try await get("api/version")
        let text = String(decoding: data, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // Anything else on this port is likely to answer with a web page.
        guard text.first?.isNumber == true, text.count < 64 else { throw FrigateError.notFrigate }
        return text
    }

    func cameras() async throws -> [Camera] {
        if server.isDemo { return DemoServer.cameras }
        let (data, _) = try await get("api/config")
        do {
            return try JSONDecoder().decode(FrigateConfig.self, from: data).enabledCameras
        } catch {
            throw FrigateError.notFrigate
        }
    }

    func snapshot(of camera: Camera, height: Int) async throws -> Snapshot {
        if server.isDemo {
            return Snapshot(data: try await DemoServer.picture(
                of: camera.id, at: Date.now.timeIntervalSince1970, height: height
            ), isStale: false)
        }
        let (data, response) = try await get(
            "api/\(camera.id)/latest.jpg",
            query: [URLQueryItem(name: "height", value: String(height))]
        )
        return Snapshot(
            data: data,
            isStale: response.value(forHTTPHeaderField: "X-Frigate-Offline") == "true"
        )
    }

    /// Opens the live view socket for a go2rtc stream.
    func liveSocket(for stream: String) async throws -> URLSessionWebSocketTask {
        // A refused socket doesn't say why, so check the server and log in first.
        _ = try await version()

        let url = server.baseURL.appending(path: "live/mse/api/ws")
            .appending(queryItems: [URLQueryItem(name: "src", value: stream)])
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw FrigateError.notFrigate
        }
        parts.scheme = parts.scheme == "https" ? "wss" : "ws"
        guard let socketURL = parts.url else { throw FrigateError.notFrigate }

        var request = URLRequest(url: socketURL)
        // Cookies are stored against the http(s) address, so they're added by hand.
        request.httpShouldHandleCookies = false
        let cookies = session.configuration.httpCookieStorage?.cookies(for: server.baseURL) ?? []
        for (field, value) in HTTPCookie.requestHeaderFields(with: cookies) {
            request.setValue(value, forHTTPHeaderField: field)
        }
        let socket = session.webSocketTask(with: request)
        socket.maximumMessageSize = 16 << 20
        socket.resume()
        return socket
    }

    /// Whether a camera can play sound sent to it. go2rtc only knows once the stream is running.
    func canTalk(through stream: String) async throws -> Bool {
        if server.isDemo { return true }
        let (data, _) = try await get("api/go2rtc/streams")
        return try decode([String: StreamStatus].self, from: data)[stream]?.acceptsSpeech ?? false
    }

    // MARK: - Recordings

    /// Midnight at the start of each day with recordings, newest first.
    func recordedDays(for camera: Camera) async throws -> [Date] {
        if server.isDemo { return DemoServer.recordedDays(now: Date.now.timeIntervalSince1970) }
        let (data, _) = try await get("api/recordings/summary", query: [
            URLQueryItem(name: "timezone", value: TimeZone.current.identifier),
            URLQueryItem(name: "cameras", value: camera.id),
        ])
        let format = Date.ISO8601FormatStyle(timeZone: .current).year().month().day()
        return try decode([String: Bool].self, from: data)
            .filter(\.value)
            .compactMap { try? format.parse($0.key) }
            .sorted(by: >)
    }

    func recordings(for camera: Camera, in range: Range<Double>) async throws -> [Recording] {
        if server.isDemo {
            return DemoServer.recordings(for: camera, in: range, now: Date.now.timeIntervalSince1970)
        }
        let (data, _) = try await get("api/\(camera.id)/recordings", query: Self.query(for: range))
        return try decode([Recording].self, from: data)
    }

    func reviews(for camera: Camera, in range: Range<Double>) async throws -> [ReviewItem] {
        if server.isDemo {
            return DemoServer.reviews(for: camera, in: range, now: Date.now.timeIntervalSince1970)
        }
        let (data, _) = try await get(
            "api/review",
            query: Self.query(for: range) + [URLQueryItem(name: "cameras", value: camera.id)]
        )
        return try decode([ReviewItem].self, from: data)
    }

    func previewClips(for camera: Camera, in range: Range<Double>) async throws -> [PreviewClip] {
        if server.isDemo { return [] }
        let (data, _) = try await get(Self.previewPath(for: camera, in: range))
        return try decode([PreviewClip].self, from: data)
    }

    func previewFrames(for camera: Camera, in range: Range<Double>) async throws -> [String] {
        if server.isDemo {
            return DemoServer.previewFrames(for: camera, in: range, now: Date.now.timeIntervalSince1970)
        }
        let (data, _) = try await get(Self.previewPath(for: camera, in: range) + "/frames")
        return try decode([String].self, from: data)
    }

    func previewFrame(named name: String) async throws -> Data {
        if server.isDemo { return try await DemoServer.previewFrame(named: name) }
        return try await get("api/preview/\(name)/thumbnail.webp").0
    }

    func file(at path: String) async throws -> Data {
        try await get(path).0
    }

    /// Recorded video, ready for AVPlayer, which makes its own requests.
    func recordedVideo(
        for camera: Camera, from start: Double, to end: Double
    ) async throws -> sending AVAsset {
        if server.isDemo {
            return try await DemoServer.recordedVideo(for: camera, from: start, to: end)
        }
        let path = "vod/\(camera.id)/start/\(Int(start))/end/\(Int(end))/master.m3u8"
        if server.trustedFingerprint != nil {
            let relay = relay ?? VideoRelay { [weak self] path in
                guard let self else { throw CancellationError() }
                return try await file(at: path)
            }
            self.relay = relay
            return AVURLAsset(url: try await relay.baseURL().appending(path: path))
        }
        // AVPlayer can't log in, so make sure there's a session for it to borrow.
        _ = try await version()
        let cookies = session.configuration.httpCookieStorage?.cookies(for: server.baseURL) ?? []
        return AVURLAsset(
            url: server.baseURL.appending(path: path),
            options: [AVURLAssetHTTPCookiesKey: cookies]
        )
    }

    private static func query(for range: Range<Double>) -> [URLQueryItem] {
        [
            URLQueryItem(name: "after", value: String(Int(range.lowerBound))),
            URLQueryItem(name: "before", value: String(Int(range.upperBound))),
        ]
    }

    private static func previewPath(for camera: Camera, in range: Range<Double>) -> String {
        "api/preview/\(camera.id)/start/\(Int(range.lowerBound))/end/\(Int(range.upperBound))"
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw FrigateError.notFrigate
        }
    }

    // MARK: - Requests

    private func get(
        _ path: String,
        query: [URLQueryItem] = []
    ) async throws -> (Data, HTTPURLResponse) {
        var url = server.baseURL.appending(path: path)
        if !query.isEmpty { url.append(queryItems: query) }
        let request = URLRequest(url: url)

        var (data, response) = try await send(request)
        if response.statusCode == 401 {
            try await logIn()
            (data, response) = try await send(request)
            if response.statusCode == 401 { throw FrigateError.loginRequired }
        }
        guard response.statusCode == 200 else { throw FrigateError.http(response.statusCode) }
        return (data, response)
    }

    private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw FrigateError.notFrigate }
            return (data, http)
        } catch let error as URLError {
            if Task.isCancelled { throw CancellationError() }
            if let fingerprint = trust.rejectedFingerprint {
                throw FrigateError.untrustedCertificate(fingerprint: fingerprint)
            }
            throw FrigateError(error, url: request.url)
        }
    }

    /// Requests that hit an expired session together share a single login.
    private func logIn() async throws {
        if let loginTask { return try await loginTask.value }
        let task = Task { try await performLogin() }
        loginTask = task
        defer { loginTask = nil }
        try await task.value
    }

    private func performLogin() async throws {
        guard let username = server.username, !username.isEmpty, let password else {
            throw FrigateError.loginRequired
        }
        var request = URLRequest(url: server.baseURL.appending(path: "api/login"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["user": username, "password": password])

        // The session token arrives as a cookie, which URLSession stores and resends.
        let (_, response) = try await send(request)
        switch response.statusCode {
        case 200: return
        case 400, 401, 403: throw FrigateError.invalidCredentials
        default: throw FrigateError.http(response.statusCode)
        }
    }
}
