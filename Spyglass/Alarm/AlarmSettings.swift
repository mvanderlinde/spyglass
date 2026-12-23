import Foundation

/// When one camera should sound the alarm.
struct AlarmSettings: Codable, Equatable, Sendable {
    static let secondsRange = 5 ... 300

    var isOn = false
    /// How long it has to be gone.
    var seconds = 15
    /// Also counts lost sound while listening, even if the picture is fine.
    var includesSound = true

    static func load(
        for camera: Camera, on server: FrigateServer, from defaults: UserDefaults = .standard
    ) -> AlarmSettings {
        defaults.data(forKey: key(camera, server))
            .flatMap { try? JSONDecoder().decode(AlarmSettings.self, from: $0) } ?? AlarmSettings()
    }

    func save(
        for camera: Camera, on server: FrigateServer, to defaults: UserDefaults = .standard
    ) {
        defaults.set(try? JSONEncoder().encode(self), forKey: Self.key(camera, server))
    }

    private static func key(_ camera: Camera, _ server: FrigateServer) -> String {
        prefix(server) + camera.id
    }

    private static func prefix(_ server: FrigateServer) -> String {
        "alarm.\(server.baseURL.absoluteString)."
    }

    /// Without this, giving the same server a new address would quietly turn every alarm off.
    static func copyAll(
        from old: FrigateServer, to new: FrigateServer, in defaults: UserDefaults = .standard
    ) {
        guard old.baseURL != new.baseURL else { return }
        let prefix = prefix(old)
        for (key, value) in defaults.dictionaryRepresentation() where key.hasPrefix(prefix) {
            defaults.set(value, forKey: Self.prefix(new) + key.dropFirst(prefix.count))
        }
    }
}

/// When video and sound last arrived.
struct StreamHealth: Equatable, Sendable {
    enum Loss: Equatable, Sendable { case video, sound }

    /// When to start counting from if nothing has arrived since.
    private var videoSince: ContinuousClock.Instant
    private var soundSince: ContinuousClock.Instant
    private(set) var lastVideo: ContinuousClock.Instant?
    private(set) var lastSound: ContinuousClock.Instant?

    /// How recent something has to be to count as working. Wi-Fi often pauses for a second or two.
    private static let fresh = Duration.seconds(3)

    init(now: ContinuousClock.Instant = .now) {
        videoSince = now
        soundSince = now
    }

    mutating func gotVideo(at now: ContinuousClock.Instant = .now) { lastVideo = now }
    mutating func gotSound(at now: ContinuousClock.Instant = .now) { lastSound = now }
    mutating func startedListening(at now: ContinuousClock.Instant = .now) { soundSince = now }

    /// Allows more time, without pretending that anything arrived.
    mutating func restartCount(at now: ContinuousClock.Instant = .now) {
        videoSince = now
        soundSince = now
    }

    func timeWithoutVideo(at now: ContinuousClock.Instant) -> Duration {
        now - max(videoSince, lastVideo ?? videoSince)
    }

    func timeWithoutSound(at now: ContinuousClock.Instant) -> Duration {
        now - max(soundSince, lastSound ?? soundSince)
    }

    /// What has been gone for too long, if anything.
    func loss(
        at now: ContinuousClock.Instant, isListening: Bool, settings: AlarmSettings
    ) -> Loss? {
        let limit = Duration.seconds(settings.seconds)
        if timeWithoutVideo(at: now) >= limit { return .video }
        if isListening, settings.includesSound, timeWithoutSound(at: now) >= limit { return .sound }
        return nil
    }

    /// Whether everything is really arriving. Not being lost for long enough to ring isn't
    /// the same thing, and mustn't be taken as the camera coming back.
    func isWorking(
        at now: ContinuousClock.Instant, isListening: Bool, settings: AlarmSettings
    ) -> Bool {
        func isFresh(_ time: ContinuousClock.Instant?) -> Bool {
            time.map { now - $0 < Self.fresh } ?? false
        }
        return isFresh(lastVideo) && (!isListening || !settings.includesSound || isFresh(lastSound))
    }
}
