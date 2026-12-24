import Accessibility
import Foundation
import Observation

/// Talking through a camera's speaker, for as long as a button is held.
@MainActor @Observable
final class Talk {
    enum State { case idle, connecting, talking }

    private(set) var state = State.idle
    /// Whether the camera has a speaker that can be used.
    private(set) var isAvailable = false
    /// What went wrong, or how to use the button. Goes away by itself.
    private(set) var notice: String?
    /// The user has turned the microphone off for Spyglass.
    var isMicrophoneBlocked = false

    @ObservationIgnored private let player: LivePlayer
    @ObservationIgnored private let client: FrigateClient
    @ObservationIgnored private let port: UInt16
    @ObservationIgnored private let makeSource: () -> any VoiceSource
    @ObservationIgnored private let needsPermission: Bool
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var noticeTimer: Task<Void, Never>?
    @ObservationIgnored private var pressed: ContinuousClock.Instant?
    /// Set when the button is let go, so the last word isn't cut off.
    @ObservationIgnored private var ending: ContinuousClock.Instant?

    private static let tail = Duration.milliseconds(250)

    init(
        player: LivePlayer, client: FrigateClient, port: UInt16 = TalkConnection.defaultPort,
        makeSource: (() -> any VoiceSource)? = nil
    ) {
        self.player = player
        self.client = client
        self.port = port
        self.makeSource = makeSource ?? { Microphone() }
        needsPermission = makeSource == nil
    }

    /// Only works while the camera is playing, because until then go2rtc doesn't know.
    func checkAvailability() async {
        guard let stream = player.stream,
              let canTalk = try? await client.canTalk(through: stream) else { return }
        isAvailable = canTalk
    }

    func begin() {
        guard task == nil, let stream = player.stream else { return }
        guard isMicrophoneAllowed() else { return }
        guard let host = client.server.baseURL.host() else { return }
        pressed = .now
        ending = nil
        show(nil)
        state = .connecting
        player.isTalking = true
        task = Task { [weak self] in
            do {
                try await self?.talk(to: stream, on: host)
            } catch {
                if !Task.isCancelled {
                    self?.show(FrigateError.message(for: error, otherwise: .connectionLost))
                }
            }
            self?.finished()
        }
    }

    /// iOS asks in an alert, which takes the finger off the button, so talking waits for next time.
    private func isMicrophoneAllowed() -> Bool {
        guard needsPermission, !Microphone.isAllowed else { return true }
        if Microphone.isUndecided {
            Task {
                await Microphone.requestPermission()
                if Microphone.isAllowed { show("Now hold the button to talk") }
            }
        } else {
            isMicrophoneBlocked = true
        }
        return false
    }

    /// Lets go of the button.
    func end() {
        guard task != nil, ending == nil else { return }
        if let pressed, .now - pressed < .milliseconds(400) { show("Hold the button to talk") }
        if state == .talking {
            ending = .now + Self.tail
        } else {
            task?.cancel()
        }
    }

    /// Stops at once, such as when leaving the app.
    func stop() { task?.cancel() }

    private func talk(to stream: String, on host: String) async throws {
        // The demo uses the microphone like any other camera, but has nobody to send it to.
        let connection = client.server.isDemo
            ? nil : try await TalkConnection.open(host: host, port: port, stream: stream)
        let source = makeSource()
        // Nothing arriving means the microphone was taken away, such as by a phone call.
        let watch = Watch()
        let monitor = Task {
            while !Task.isCancelled {
                if .now - watch.last > .seconds(2) {
                    watch.isLost = true
                    return source.stop()
                }
                if let ending, .now >= ending { return source.stop() }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
        defer {
            monitor.cancel()
            source.stop()
            Task { await connection?.finish() }
        }
        let rate = if let connection { await connection.format?.sampleRate } else { 16000 }
        guard let rate else { throw FrigateError.cannotTalk }
        try Task.checkCancellation()
        for await samples in try source.start(sampleRate: rate) {
            watch.last = .now
            try Task.checkCancellation()
            if state != .talking {
                state = .talking
                AccessibilityNotification.Announcement("Talking").post()
            }
            try await connection?.send(samples)
        }
        if watch.isLost { throw FrigateError.microphoneFailed }
        if connection == nil { show("In the demo, nobody hears you") }
    }

    private final class Watch {
        var last = ContinuousClock.now
        var isLost = false
    }

    private func finished() {
        task = nil
        state = .idle
        player.isTalking = false
    }

    private func show(_ text: String?) {
        noticeTimer?.cancel()
        notice = text
        guard let text else { return }
        AccessibilityNotification.Announcement(text).post()
        noticeTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled { self?.notice = nil }
        }
    }
}
