import AVFoundation

/// Sends a demo camera's video at the pace a real camera would.
enum DemoLive {
    static func packets(from name: String) -> AsyncThrowingStream<LivePacket, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task.detached {
                do {
                    let packets = try await load(name)
                    guard let first = packets.lastIndex(where: {
                        $0.isVideo && $0.isKeyframe && $0.time.seconds <= position()
                    }) else { throw FrigateError.cameraUnavailable }

                    let began = ContinuousClock.now, origin = packets[first].time.seconds
                    var index = first, laps = 0
                    while !Task.isCancelled {
                        let shift = Double(laps) * DemoServer.loop
                        let packet = packets[index]
                        try await Task.sleep(
                            until: began + .seconds(packet.time.seconds + shift - origin),
                            clock: .continuous
                        )
                        continuation.yield(try packet.moved(by: shift))
                        index += 1
                        if index == packets.count { (index, laps) = (0, laps + 1) }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static func position() -> Double {
        Date.now.timeIntervalSince1970.truncatingRemainder(dividingBy: DemoServer.loop)
    }

    /// Everything in the loop, in the order it plays.
    static func load(_ name: String) async throws -> [LivePacket] {
        let asset = try DemoServer.video(named: name)
        let packets = try await video(in: asset) + sound(in: asset)
        return packets.sorted { $0.time < $1.time }
    }

    private static func video(in asset: AVAsset) async throws -> [LivePacket] {
        try await read(asset, .video, settings: nil).map { buffer in
            let all = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false)
                as? [[CFString: Any]]
            let isKeyframe = all?.first?[kCMSampleAttachmentKey_NotSync] as? Bool != true
            return LivePacket(
                isVideo: true, isKeyframe: isKeyframe, time: buffer.presentationTimeStamp, buffer: buffer
            )
        }
    }

    /// Decoded first, because compressed sound can't be joined end to start without a gap.
    private static func sound(in asset: AVAsset) async throws -> [LivePacket] {
        let buffers = try await read(asset, .audio, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        guard let format = buffers.first?.formatDescription,
              let rate = format.audioStreamBasicDescription?.mSampleRate, rate > 0
        else { return [] }
        var samples = Data()
        for buffer in buffers {
            if let data = try buffer.dataBuffer?.dataBytes() { samples += data }
        }
        // Exactly one loop long, whatever the encoder added.
        let wanted = Int(DemoServer.loop * rate) * 2
        samples = samples.prefix(wanted) + Data(count: max(0, wanted - samples.count))

        let size = 1000
        return try stride(from: 0, to: samples.count / 2, by: size).map { start in
            let count = min(size, samples.count / 2 - start)
            let bytes = Data(samples[start * 2 ..< (start + count) * 2])
            let time = CMTime(value: Int64(start), timescale: Int32(rate))
            let buffer = try CMSampleBuffer(
                dataBuffer: block(copying: bytes), formatDescription: format,
                numSamples: count, presentationTimeStamp: time, packetDescriptions: []
            )
            return LivePacket(isVideo: false, isKeyframe: true, time: time, buffer: buffer)
        }
    }

    private static func read(
        _ asset: AVAsset, _ type: AVMediaType, settings: [String: Any]?
    ) async throws -> [CMSampleBuffer] {
        guard let track = try await asset.loadTracks(withMediaType: type).first else {
            throw FrigateError.cameraUnavailable
        }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? FrigateError.cameraUnavailable }
        var buffers: [CMSampleBuffer] = []
        while let buffer = output.copyNextSampleBuffer() {
            if buffer.numSamples > 0 { buffers.append(buffer) }
        }
        if reader.status == .failed { throw reader.error ?? FrigateError.cameraUnavailable }
        return buffers
    }
}

private func block(copying data: Data) throws -> CMBlockBuffer {
    let block = try CMBlockBuffer(length: data.count, flags: .assureMemoryNow)
    try data.withUnsafeBytes { try block.replaceDataBytes(with: $0) }
    return block
}

private extension LivePacket {
    func moved(by seconds: Double) throws -> LivePacket {
        let time = time + CMTime(seconds: seconds, preferredTimescale: self.time.timescale)
        let buffer = try CMSampleBuffer(copying: buffer, withNewTiming: [CMSampleTimingInfo(
            duration: buffer.duration.isValid && isVideo
                ? buffer.duration
                : CMTime(value: 1, timescale: self.time.timescale),
            presentationTimeStamp: time, decodeTimeStamp: .invalid
        )])
        return LivePacket(isVideo: isVideo, isKeyframe: isKeyframe, time: time, buffer: buffer)
    }
}
