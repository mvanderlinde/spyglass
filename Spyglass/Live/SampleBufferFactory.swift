import CoreMedia
import Foundation

/// One encoded frame or audio packet, ready to hand to a renderer.
///
/// The buffer is never changed after it's made, so it's safe to pass between threads.
struct LivePacket: @unchecked Sendable {
    let isVideo: Bool
    let isKeyframe: Bool
    let time: CMTime
    let buffer: CMSampleBuffer
}

/// Turns demuxed samples into Core Media buffers.
struct SampleBufferFactory {
    private var formats: [UInt32: (track: FragmentedMP4Demuxer.Track, format: CMFormatDescription)] = [:]

    mutating func packet(
        for sample: FragmentedMP4Demuxer.Sample, track: FragmentedMP4Demuxer.Track
    ) throws -> LivePacket {
        let format: CMFormatDescription
        if let known = formats[sample.trackID], known.track == track {
            format = known.format
        } else {
            format = try Self.format(for: track.codec)
            formats[sample.trackID] = (track, format)
        }

        let time = CMTime(value: sample.presentationTime, timescale: track.timescale)
        let block = try Self.block(sample.data)
        var buffer: CMSampleBuffer?

        if case .aac = track.codec {
            var description = AudioStreamPacketDescription(
                mStartOffset: 0, mVariableFramesInPacket: 0,
                mDataByteSize: UInt32(sample.data.count)
            )
            try check(CMAudioSampleBufferCreateReadyWithPacketDescriptions(
                allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1,
                presentationTimeStamp: time, packetDescriptions: &description,
                sampleBufferOut: &buffer
            ))
            guard let buffer else { throw FragmentedMP4Demuxer.Failure.malformed }
            return LivePacket(isVideo: false, isKeyframe: true, time: time, buffer: buffer)
        }

        var timing = CMSampleTimingInfo(
            duration: CMTime(value: sample.duration, timescale: track.timescale),
            presentationTimeStamp: time,
            decodeTimeStamp: CMTime(value: sample.decodeTime, timescale: track.timescale)
        )
        var size = sample.data.count
        try check(CMSampleBufferCreateReady(
            allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1,
            sampleTimingEntryCount: 1, sampleTimingArray: &timing,
            sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &buffer
        ))
        guard let buffer else { throw FragmentedMP4Demuxer.Failure.malformed }
        if !sample.isKeyframe,
           let all = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: true)
               as? [NSMutableDictionary] {
            all.first?[kCMSampleAttachmentKey_NotSync] = true
        }
        return LivePacket(isVideo: true, isKeyframe: sample.isKeyframe, time: time, buffer: buffer)
    }

    private static func format(for codec: FragmentedMP4Demuxer.Codec) throws -> CMFormatDescription {
        switch codec {
        case .h264(let width, let height, let configuration):
            return try videoFormat(kCMVideoCodecType_H264, width, height, ["avcC": configuration])
        case .hevc(let width, let height, let configuration):
            return try videoFormat(kCMVideoCodecType_HEVC, width, height, ["hvcC": configuration])
        case .aac(let sampleRate, let channels, let cookie):
            var description = AudioStreamBasicDescription(
                mSampleRate: sampleRate, mFormatID: kAudioFormatMPEG4AAC, mFormatFlags: 0,
                mBytesPerPacket: 0, mFramesPerPacket: 1024, mBytesPerFrame: 0,
                mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 0, mReserved: 0
            )
            var format: CMFormatDescription?
            try check(cookie.withUnsafeBytes {
                CMAudioFormatDescriptionCreate(
                    allocator: nil, asbd: &description, layoutSize: 0, layout: nil,
                    magicCookieSize: $0.count, magicCookie: $0.baseAddress,
                    extensions: nil, formatDescriptionOut: &format
                )
            })
            guard let format else { throw FragmentedMP4Demuxer.Failure.malformed }
            return format
        }
    }

    private static func videoFormat(
        _ type: CMVideoCodecType, _ width: Int, _ height: Int, _ atoms: [String: Data]
    ) throws -> CMFormatDescription {
        var format: CMFormatDescription?
        try check(CMVideoFormatDescriptionCreate(
            allocator: nil, codecType: type, width: Int32(width), height: Int32(height),
            extensions: [
                kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms: atoms,
            ] as CFDictionary,
            formatDescriptionOut: &format
        ))
        guard let format else { throw FragmentedMP4Demuxer.Failure.malformed }
        return format
    }

    private static func block(_ data: Data) throws -> CMBlockBuffer {
        var block: CMBlockBuffer?
        try check(CMBlockBufferCreateWithMemoryBlock(
            allocator: nil, memoryBlock: nil, blockLength: data.count, blockAllocator: nil,
            customBlockSource: nil, offsetToData: 0, dataLength: data.count,
            flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block
        ))
        guard let block, !data.isEmpty else { throw FragmentedMP4Demuxer.Failure.malformed }
        try check(data.withUnsafeBytes {
            CMBlockBufferReplaceDataBytes(
                with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0,
                dataLength: data.count
            )
        })
        return block
    }
}

private func check(_ status: OSStatus) throws {
    guard status == noErr else {
        throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
    }
}
