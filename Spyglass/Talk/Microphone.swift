import AVFoundation

/// Speech from the device, at whatever rate the camera wants.
@MainActor
protocol VoiceSource: AnyObject {
    func start(sampleRate: Int) throws -> AsyncStream<[Int16]>
    func stop()
}

@MainActor
final class Microphone: VoiceSource {
    private let engine = AVAudioEngine()
    private var continuation: AsyncStream<[Int16]>.Continuation?

    static var isAllowed: Bool { AVAudioApplication.shared.recordPermission == .granted }
    static var isUndecided: Bool { AVAudioApplication.shared.recordPermission == .undetermined }

    nonisolated static func requestPermission() async {
        _ = await AVAudioApplication.requestRecordPermission()
    }

    func start(sampleRate: Int) throws -> AsyncStream<[Int16]> {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0,
              let output = AVAudioFormat(
                  commonFormat: .pcmFormatInt16, sampleRate: Double(sampleRate),
                  channels: 1, interleaved: true
              ),
              let converter = AVAudioConverter(from: format, to: output)
        else { throw FrigateError.microphoneFailed }

        let (samples, continuation) = AsyncStream<[Int16]>.makeStream()
        self.continuation = continuation
        Self.listen(to: input, format: format, converter: converter, continuation: continuation)
        engine.prepare()
        do {
            try engine.start()
        } catch {
            stop()
            throw FrigateError.microphoneFailed
        }
        return samples
    }

    func stop() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        continuation?.finish()
        continuation = nil
    }

    /// Sound arrives on its own thread, so this can't belong to the main one.
    private nonisolated static func listen(
        to input: AVAudioInputNode, format: AVAudioFormat, converter: AVAudioConverter,
        continuation: AsyncStream<[Int16]>.Continuation
    ) {
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            let samples = convert(buffer, with: converter)
            if !samples.isEmpty { continuation.yield(samples) }
        }
    }

    nonisolated static func convert(
        _ buffer: AVAudioPCMBuffer, with converter: AVAudioConverter
    ) -> [Int16] {
        let ratio = converter.outputFormat.sampleRate / converter.inputFormat.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
        guard let output = AVAudioPCMBuffer(
            pcmFormat: converter.outputFormat, frameCapacity: capacity
        ) else { return [] }
        nonisolated(unsafe) var next: AVAudioPCMBuffer? = buffer
        converter.convert(to: output, error: nil) { _, status in
            defer { next = nil }
            status.pointee = next == nil ? .noDataNow : .haveData
            return next
        }
        guard let samples = output.int16ChannelData?[0] else { return [] }
        return Array(UnsafeBufferPointer(start: samples, count: Int(output.frameLength)))
    }
}
