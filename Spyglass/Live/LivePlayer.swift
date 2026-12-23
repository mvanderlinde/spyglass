import AVFoundation
import Observation
import UIKit

/// The view video is drawn into. The player owns it, so it outlives any one screen.
final class LiveVideoView: UIView {
    override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }
    var displayLayer: AVSampleBufferDisplayLayer { layer as! AVSampleBufferDisplayLayer }
}

/// Plays one camera's live stream, reconnecting when it drops.
@MainActor @Observable
final class LivePlayer {
    enum State: Equatable {
        case stopped
        case connecting
        case live
        case reconnecting(String)
    }

    let camera: Camera
    private(set) var state = State.stopped
    var isMuted = true {
        didSet { if isMuted != oldValue { applyMute() } }
    }

    @ObservationIgnored let view = LiveVideoView()
    @ObservationIgnored private let client: FrigateClient
    @ObservationIgnored private let synchronizer = AVSampleBufferRenderSynchronizer()
    @ObservationIgnored private var audio: AVSampleBufferAudioRenderer?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var clock = LiveClock()
    @ObservationIgnored private var lastPacket = ContinuousClock.now

    /// How long a stream can go quiet before it's treated as lost.
    private static let stallLimit = Duration.seconds(6)

    private var video: AVSampleBufferVideoRenderer { view.displayLayer.sampleBufferRenderer }

    init(camera: Camera, client: FrigateClient) {
        self.camera = camera
        self.client = client
        view.displayLayer.videoGravity = .resizeAspect
        view.isUserInteractionEnabled = false
        // Live frames should start showing straight away, not wait for audio to fill up.
        synchronizer.delaysRateChangeUntilHasSufficientMediaData = false
        synchronizer.addRenderer(video)
    }

    func start() {
        guard task == nil, let stream = camera.liveStreams.first else { return }
        state = .connecting
        AudioSession.configure(audible: !isMuted)
        task = Task { [weak self] in
            var failures = 0
            while !Task.isCancelled {
                do {
                    try await self?.play(stream) { failures = 0 }
                } catch {
                    guard !Task.isCancelled, let self else { return }
                    state = .reconnecting(error.localizedDescription)
                }
                failures += 1
                try? await Task.sleep(for: .seconds(min(8, 1 << min(failures - 1, 3))))
            }
        }
    }

    /// Stops the stream but leaves the last frame showing.
    func stop() {
        task?.cancel()
        task = nil
        synchronizer.rate = 0
        audio?.flush()
        state = .stopped
    }

    // MARK: - Playback

    private func play(_ stream: String, onLive: @escaping () -> Void) async throws {
        let connection = try await LiveConnection.open(from: client, stream: stream)
        clock = LiveClock()
        lastPacket = .now
        video.flush()
        audio?.flush()

        let monitor = Task { [weak self] in
            while !Task.isCancelled, let self {
                if .now - lastPacket > Self.stallLimit { return connection.close() }
                if state != .live, clock.isRunning, view.displayLayer.isReadyForDisplay {
                    state = .live
                    onLive()
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        defer {
            monitor.cancel()
            connection.close()
        }
        for try await packet in connection.packets { try enqueue(packet) }
        try Task.checkCancellation()
        throw FrigateError.cameraUnavailable
    }

    private func enqueue(_ packet: LivePacket) throws {
        lastPacket = .now
        guard packet.isVideo else {
            if clock.isRunning { audio?.enqueue(packet.buffer) }
            return
        }
        if video.status == .failed || video.requiresFlushToResumeDecoding {
            // Reconnecting gets a fresh keyframe at once instead of waiting for the next one.
            throw FrigateError.cameraUnavailable
        }
        guard clock.isRunning || packet.isKeyframe else { return }

        let now = synchronizer.currentTime().seconds
        switch clock.advance(newest: packet.time.seconds, now: now, rate: synchronizer.rate) {
        case .keep:
            break
        case .setRate(let rate):
            synchronizer.rate = rate
        case .jump(let time):
            audio?.flush()
            synchronizer.setRate(1, time: CMTime(seconds: time, preferredTimescale: 90000))
        }
        video.enqueue(packet.buffer)
    }

    private func applyMute() {
        if isMuted {
            if let audio {
                audio.isMuted = true
                synchronizer.removeRenderer(audio, at: .invalid)
            }
            audio = nil
            AudioSession.configure(audible: false)
        } else {
            AudioSession.configure(audible: true)
            let renderer = AVSampleBufferAudioRenderer()
            renderer.audioTimePitchAlgorithm = .timeDomain
            synchronizer.addRenderer(renderer)
            audio = renderer
        }
    }
}

/// Keeps playback a short, steady distance behind the newest frame.
///
/// Too close and Wi-Fi hiccups cause stutter; too far and it stops being live.
struct LiveClock {
    enum Action: Equatable {
        case keep
        case setRate(Float)
        case jump(to: Double)
    }

    private(set) var isRunning = false
    private(set) var target = 0.35

    /// `newest` and `now` are positions in the stream, in seconds.
    mutating func advance(newest: Double, now: Double, rate: Float) -> Action {
        guard isRunning else {
            isRunning = true
            return .jump(to: newest - target)
        }
        let lead = newest - now
        if lead < 0 {
            // Ran dry, so allow a bit more slack from here on.
            target = min(target + 0.15, 1)
            return .jump(to: newest - target)
        }
        if rate == 0 || lead > 4 { return .jump(to: newest - target) }
        if rate == 1, lead > target + 0.6 { return .setRate(1.1) }
        if rate > 1, lead <= target { return .setRate(1) }
        return .keep
    }
}

/// Picture-in-picture needs the playback category even when silent, but a muted
/// camera shouldn't interrupt music.
enum AudioSession {
    static func configure(audible: Bool) {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(
            .playback, mode: .moviePlayback, options: audible ? [] : .mixWithOthers
        )
        try? session.setActive(true)
    }
}
