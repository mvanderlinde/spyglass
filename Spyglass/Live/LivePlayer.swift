import AVFoundation
import Observation
import UIKit

/// The view video is drawn into. The player owns it, so it outlives any one screen.
final class LiveVideoView: UIView {
    private(set) var displayLayer = AVSampleBufferDisplayLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        install(displayLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        displayLayer.frame = videoFrame
        CATransaction.commit()
    }

    /// The part of the picture in the frames being shown. Keeps it where it belongs in the whole.
    var crop = CGRect.wholePicture {
        didSet { if crop != oldValue { setNeedsLayout() } }
    }

    private var videoFrame: CGRect {
        CGRect(
            x: crop.minX * bounds.width, y: crop.minY * bounds.height,
            width: crop.width * bounds.width, height: crop.height * bounds.height
        )
    }

    func replaceDisplayLayer() {
        displayLayer.removeFromSuperlayer()
        displayLayer = AVSampleBufferDisplayLayer()
        install(displayLayer)
    }

    private func install(_ layer: AVSampleBufferDisplayLayer) {
        layer.videoGravity = .resizeAspect
        layer.frame = videoFrame
        self.layer.addSublayer(layer)
    }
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
    /// The go2rtc stream to play, or nil if the camera only has snapshots.
    let stream: String?
    private(set) var state = State.stopped
    var isMuted = true {
        didSet { if isMuted != oldValue { applyMute() } }
    }

    /// The part of the picture to play, from 0 to 1 each way. Changes at the next keyframe.
    @ObservationIgnored var crop = CGRect.wholePicture
    @ObservationIgnored private var currentCrop = CGRect.wholePicture
    @ObservationIgnored private var cropper: VideoCropper?

    /// Plays sound without decoding video, for when the screen is locked.
    @ObservationIgnored var isAudioOnly = false {
        didSet {
            guard isAudioOnly != oldValue else { return }
            decoding = DecodeHealth()
            if !isAudioOnly { waitForKeyframe() }
        }
    }
    /// Silences the camera while the user talks through it, so they don't hear themselves.
    @ObservationIgnored var isTalking = false {
        didSet {
            guard isTalking != oldValue else { return }
            AudioSession.setTalking(isTalking)
            quietEnd?.cancel()
            if isTalking {
                isQuiet = true
            } else {
                // Live sound runs a little behind, so their last words are still on the way.
                quietEnd = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(1))
                    if !Task.isCancelled { self?.isQuiet = false }
                }
            }
        }
    }
    @ObservationIgnored private var quietEnd: Task<Void, Never>?
    @ObservationIgnored private var isQuiet = false {
        didSet {
            audio?.isMuted = isQuiet
            health.startedListening()
        }
    }
    var hasSound: Bool { timeline.hasAudio }
    /// When video and sound last arrived, for the alarm.
    @ObservationIgnored private(set) var health = StreamHealth()
    /// The same for every player showing this camera.
    var alarmID: String { "\(client.server.baseURL.absoluteString).\(camera.id)" }
    var alarmSettings: AlarmSettings { .load(for: camera, on: client.server) }
    /// True when sound is on but the camera isn't sending any.
    private(set) var isMissingSound = false
    var canStart: Bool { task == nil && stream != nil }

    @ObservationIgnored let view = LiveVideoView()
    @ObservationIgnored private let client: FrigateClient
    @ObservationIgnored private let synchronizer = AVSampleBufferRenderSynchronizer()
    @ObservationIgnored private var audio: AVSampleBufferAudioRenderer?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var clock = LiveClock()
    @ObservationIgnored private var timeline = LiveTimeline()
    @ObservationIgnored private var hasKeyframe = false
    @ObservationIgnored private var decoding = DecodeHealth()
    @ObservationIgnored private var needsNewDecoder = false
    /// Called when the video moves to a new layer.
    @ObservationIgnored var onLayerChange: () -> Void = {}
    @ObservationIgnored private var lastPacket = ContinuousClock.now

    /// How long a stream can go quiet before it's treated as lost.
    private static let stallLimit = Duration.seconds(6)

    private var video: AVSampleBufferVideoRenderer { view.displayLayer.sampleBufferRenderer }

    init(camera: Camera, stream: String?, client: FrigateClient) {
        self.camera = camera
        self.stream = stream
        self.client = client
        view.isUserInteractionEnabled = false
        // Live frames should start showing straight away, not wait for audio to fill up.
        synchronizer.delaysRateChangeUntilHasSufficientMediaData = false
        synchronizer.addRenderer(video)
    }

    func start() {
        guard task == nil, let stream else { return }
        state = .connecting
        health = StreamHealth()
        DropoutAlarm.shared.watch(self)
        AudioSession.configure(for: self, audible: !isMuted)
        defer { updateNowPlaying() }
        task = Task { [weak self] in
            var failures = 0
            while !Task.isCancelled {
                do {
                    try await self?.play(stream) { failures = 0 }
                } catch {
                    guard !Task.isCancelled, let self else { return }
                    state = .reconnecting(
                        FrigateError.message(for: error, otherwise: .connectionLost)
                    )
                }
                failures += 1
                try? await Task.sleep(for: .seconds(min(4, 1 << min(failures - 1, 2))))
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
        isMissingSound = false
        DropoutAlarm.shared.unwatch(self)
        updateNowPlaying()
    }

    /// Leaves out time the app spent suspended, which isn't a dropout.
    func restartHealthCount() { health.restartCount() }

    /// Picks sound back up after a phone call or alarm.
    func resumeAfterInterruption() {
        guard !isMuted, state != .stopped else { return }
        stop()
        start()
    }

    // MARK: - Playback

    private func play(_ stream: String, onLive: @escaping () -> Void) async throws {
        let connection = try await LiveConnection.open(from: client, stream: stream)
        if needsNewDecoder { replaceDecoder() }
        clock = LiveClock()
        clock.isAudible = !isMuted
        timeline = LiveTimeline()
        hasKeyframe = false
        if cropper != nil { cropper = makeCropper() }
        decoding = DecodeHealth()
        lastPacket = .now
        video.flush()
        audio?.flush()

        let failures = NotificationCenter.default.addObserver(
            forName: AVSampleBufferVideoRenderer.didFailToDecodeNotification,
            object: video, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.decoding.noteFailure() }
        }
        let monitor = Task { [weak self] in
            while !Task.isCancelled, let self {
                if .now - lastPacket > Self.stallLimit { return connection.close() }
                if state != .live, clock.hasStarted,
                   isAudioOnly || view.displayLayer.isReadyForDisplay {
                    state = .live
                    onLive()
                }
                // Many cameras stop listening while their speaker is in use.
                if isQuiet { health.startedListening() }
                let isMissing = !isMuted && state == .live && health.timeWithoutSound(at: .now) > .seconds(4)
                if isMissingSound != isMissing { isMissingSound = isMissing }
                if !isAudioOnly, decoding.isStuck(showingPicture: state == .live, at: .now) {
                    needsNewDecoder = true
                    return connection.close()
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        defer {
            monitor.cancel()
            NotificationCenter.default.removeObserver(failures)
            connection.close()
        }
        for try await packet in connection.packets { try enqueue(packet) }
        try Task.checkCancellation()
        throw FrigateError.cameraUnavailable
    }

    /// One damaged frame can leave iOS's decoder refusing every good one after it. Flushing
    /// doesn't help, because the layer keeps the same decoder, so the layer has to go.
    private func replaceDecoder() {
        needsNewDecoder = false
        synchronizer.removeRenderer(video, at: .invalid)
        view.replaceDisplayLayer()
        synchronizer.addRenderer(video)
        onLayerChange()
    }

    private func enqueue(_ packet: LivePacket) throws {
        lastPacket = .now
        if packet.isVideo {
            // Not while reconnecting, when packets can arrive without a picture to show.
            if state == .live { health.gotVideo() }
            let time = timeline.place(video: packet.time.seconds)
            if !timeline.hasAudio { updateClock(newest: time) }
            if isAudioOnly { return }

            if video.status == .failed { throw FrigateError.cameraUnavailable }
            // Happens when iOS takes the decoder away in the background. Sound carries on.
            if video.requiresFlushToResumeDecoding { waitForKeyframe() }
            guard hasKeyframe || packet.isKeyframe else { return }
            hasKeyframe = true
            if packet.isKeyframe {
                decoding.noteKeyframe(at: .now)
                if crop != currentCrop { changeCrop(at: time) }
            }
            let frame = try packet.buffer.moved(to: time)
            if let cropper {
                if !cropper.decode(frame) { restartCropper() }
            } else {
                video.enqueue(frame)
            }
        } else {
            health.gotSound()
            timeline.note(audio: packet.time.seconds)
            // Sound arrives steadily even when video frames go missing, so it sets the pace.
            updateClock(newest: packet.time.seconds)
            audio?.enqueue(packet.buffer)
        }
    }

    private func changeCrop(at time: Double) {
        currentCrop = crop
        cropper = crop == .wholePicture ? nil : makeCropper()
        let wait = max(0, time - synchronizer.currentTime().seconds)
        Task { [crop, view] in
            try? await Task.sleep(for: .seconds(min(wait, 5)))
            view.crop = crop
        }
    }

    private func makeCropper() -> VideoCropper {
        VideoCropper(area: currentCrop) { [weak self] frame in
            // Late frames from a decoder that's been replaced are no use.
            guard let self, cropper != nil, !isAudioOnly else { return }
            video.enqueue(frame)
        }
    }

    private func restartCropper() {
        cropper = makeCropper()
        hasKeyframe = false
    }

    /// Keeps the last picture up until video can restart cleanly.
    private func waitForKeyframe() {
        video.flush()
        hasKeyframe = false
    }

    private func updateNowPlaying() {
        if isMuted {
            NowPlaying.clear(self)
        } else {
            NowPlaying.show(self, isPlaying: task != nil)
        }
    }

    private func updateClock(newest: Double) {
        let now = synchronizer.currentTime().seconds
        switch clock.advance(newest: newest, now: now, rate: synchronizer.rate) {
        case .keep:
            break
        case .setRate(let rate):
            synchronizer.rate = rate
        case .hold(let time):
            audio?.flush()
            synchronizer.setRate(0, time: CMTime(seconds: time, preferredTimescale: 90000))
        case .play(let time):
            synchronizer.setRate(1, time: CMTime(seconds: time, preferredTimescale: 90000))
        case .skip(let time):
            audio?.flush()
            synchronizer.setRate(1, time: CMTime(seconds: time, preferredTimescale: 90000))
        }
    }

    private func applyMute() {
        clock.isAudible = !isMuted
        if isMuted {
            if let audio {
                audio.isMuted = true
                synchronizer.removeRenderer(audio, at: .invalid)
            }
            audio = nil
            AudioSession.configure(for: self, audible: false)
        } else {
            health.startedListening()
            AudioSession.configure(for: self, audible: true)
            let renderer = AVSampleBufferAudioRenderer()
            renderer.audioTimePitchAlgorithm = .timeDomain
            renderer.allowedAudioSpatializationFormats = []
            renderer.isMuted = isQuiet
            synchronizer.addRenderer(renderer)
            audio = renderer
        }
        updateNowPlaying()
    }
}

/// Picture-in-picture needs the playback category even when silent, but a muted
/// camera shouldn't interrupt music.
///
/// This avoids the movie playback mode, whose sound processing is meant for films and
/// seems to keep raising the volume of a quiet room.
@MainActor
enum AudioSession {
    private static weak var audiblePlayer: AnyObject?
    private static var isTalking = false

    /// Muted players start all the time on the wall, and mustn't undo the audible one's setup.
    static func configure(for player: AnyObject, audible: Bool) {
        if audible {
            audiblePlayer = player
        } else if audiblePlayer === player {
            audiblePlayer = nil
        }
        apply()
    }

    static func setTalking(_ talking: Bool) {
        isTalking = talking
        apply()
    }

    private static func apply() {
        let session = AVAudioSession.sharedInstance()
        if isTalking {
            // Headphones keep playing in full quality, with the device's own microphone.
            try? session.setCategory(
                .playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothA2DP]
            )
            try? session.setAllowHapticsAndSystemSoundsDuringRecording(true)
        } else {
            try? session.setCategory(
                .playback, mode: .default, options: audiblePlayer != nil ? [] : .mixWithOthers
            )
        }
        try? session.setActive(true)
    }

    static func onInterruptionEnded(
        _ action: @escaping @MainActor () -> Void
    ) -> Task<Void, Never> {
        Task {
            let ended = NotificationCenter.default
                .notifications(named: AVAudioSession.interruptionNotification)
                .compactMap { $0.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt }
                .filter { $0 == AVAudioSession.InterruptionType.ended.rawValue }
            for await _ in ended { action() }
        }
    }
}

private extension CMSampleBuffer {
    func moved(to seconds: Double) throws -> CMSampleBuffer {
        try CMSampleBuffer(copying: self, withNewTiming: [CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: CMTime(seconds: seconds, preferredTimescale: 90000),
            decodeTimeStamp: .invalid
        )])
    }
}

extension CGRect {
    /// All of a picture, whatever its size.
    static let wholePicture = CGRect(x: 0, y: 0, width: 1, height: 1)
}
