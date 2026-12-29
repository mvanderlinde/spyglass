import CoreMedia
import VideoToolbox

/// Decodes video and keeps only part of the picture, because iOS can't crop what it plays.
///
/// Used only from the main thread. The decoder calls back on its own, one frame at a time.
final class VideoCropper: @unchecked Sendable {
    /// From 0 to 1 each way.
    let area: CGRect
    private let onFrame: @MainActor (CMSampleBuffer) -> Void
    private var decoder: VTDecompressionSession?
    private var transfer: VTPixelTransferSession?
    private var pool: CVPixelBufferPool?

    init(area: CGRect, onFrame: @escaping @MainActor (CMSampleBuffer) -> Void) {
        self.area = area
        self.onFrame = onFrame
    }

    deinit {
        if let decoder { VTDecompressionSessionInvalidate(decoder) }
    }

    /// False if the decoder is lost, which can happen in the background. Start again at a keyframe.
    func decode(_ buffer: CMSampleBuffer) -> Bool {
        guard let format = buffer.formatDescription else { return false }
        if let decoder, !VTDecompressionSessionCanAcceptFormatDescription(decoder, formatDescription: format) {
            return false
        }
        if decoder == nil {
            VTDecompressionSessionCreate(
                allocator: nil, formatDescription: format, decoderSpecification: nil,
                imageBufferAttributes: nil, outputCallback: nil, decompressionSessionOut: &decoder
            )
        }
        guard let decoder else { return false }
        return VTDecompressionSessionDecodeFrame(
            decoder, sampleBuffer: buffer, flags: ._EnableAsynchronousDecompression, infoFlagsOut: nil
        ) { [weak self] status, _, image, time, _ in
            guard status == noErr, let image, let self, let frame = crop(image, at: time) else { return }
            // Nothing else holds the new frame, so it can move to the main thread.
            nonisolated(unsafe) let ready = frame
            let onFrame = onFrame
            DispatchQueue.main.async { onFrame(ready) }
        } == noErr
    }

    private func crop(_ image: CVImageBuffer, at time: CMTime) -> CMSampleBuffer? {
        let full = CVImageBufferGetDisplaySize(image)
        // Colour is stored for every second pixel, so sizes have to be even.
        let width = (area.width * full.width / 2).rounded() * 2
        let height = (area.height * full.height / 2).rounded() * 2
        CVBufferSetAttachment(image, kCVImageBufferCleanApertureKey, [
            kCVImageBufferCleanApertureWidthKey: width,
            kCVImageBufferCleanApertureHeightKey: height,
            // Measured between the centres.
            kCVImageBufferCleanApertureHorizontalOffsetKey: ((area.midX - 0.5) * full.width).rounded(),
            kCVImageBufferCleanApertureVerticalOffsetKey: ((area.midY - 0.5) * full.height).rounded(),
        ] as CFDictionary, .shouldPropagate)

        if transfer == nil {
            VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &transfer)
            if let transfer {
                VTSessionSetProperty(
                    transfer, key: kVTPixelTransferPropertyKey_ScalingMode,
                    value: kVTScalingMode_CropSourceToCleanAperture
                )
            }
            CVPixelBufferPoolCreate(nil, nil, [
                kCVPixelBufferPixelFormatTypeKey: CVPixelBufferGetPixelFormatType(image),
                kCVPixelBufferWidthKey: Int(width),
                kCVPixelBufferHeightKey: Int(height),
                kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
            ] as CFDictionary, &pool)
        }
        var cropped: CVPixelBuffer?
        guard let transfer, let pool,
              CVPixelBufferPoolCreatePixelBuffer(nil, pool, &cropped) == kCVReturnSuccess, let cropped,
              VTPixelTransferSessionTransferImage(transfer, from: image, to: cropped) == noErr
        else { return nil }
        CVBufferRemoveAttachment(cropped, kCVImageBufferCleanApertureKey)

        var format: CMFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: nil, imageBuffer: cropped, formatDescriptionOut: &format
        )
        var timing = CMSampleTimingInfo(
            duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid
        )
        var frame: CMSampleBuffer?
        guard let format else { return nil }
        CMSampleBufferCreateReadyWithImageBuffer(
            allocator: nil, imageBuffer: cropped, formatDescription: format,
            sampleTiming: &timing, sampleBufferOut: &frame
        )
        return frame
    }
}
