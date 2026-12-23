import SwiftUI

/// A strip of time that slides under a fixed playhead. Drag to scrub, tap to jump,
/// and pinch to see more or less of the day.
struct RecordingTimeline: View {
    let playback: Playback

    /// Seconds from one edge to the other.
    @State private var span = 3600.0
    @State private var pinchStart: Double?
    @State private var dragStart: Double?

    @ScaledMetric(relativeTo: .caption2) private var labelHeight = 18.0
    /// The least room between labels.
    @ScaledMetric(relativeTo: .caption2) private var labelSpacing = 70.0
    private static let spans = 600.0 ... 86400.0

    var body: some View {
        GeometryReader { geometry in
            let scale = TimelineScale(
                center: playback.position, span: span, width: geometry.size.width
            )
            let hours = playback.store.hours
            Canvas { context, size in
                draw(hours, scale, in: &context, size: size)
            }
            .overlay {
                Capsule().fill(.white).frame(width: 3).shadow(radius: 2)
                    .padding(.top, labelHeight)
            }
            .contentShape(.rect)
            .gesture(drag(width: geometry.size.width))
            .simultaneousGesture(pinch)
            .simultaneousGesture(SpatialTapGesture().onEnded {
                playback.seek(to: scale.time(at: $0.location.x))
            })
            .task(id: scale.hours) { await playback.store.load(scale.hours) }
        }
        .frame(height: labelHeight + 46)
        .accessibilityElement()
        .accessibilityLabel("Timeline")
        .accessibilityValue(
            Date(timeIntervalSince1970: playback.position)
                .formatted(date: .abbreviated, time: .standard)
        )
        .accessibilityAdjustableAction { direction in
            playback.skip(direction == .increment ? 60 : -60)
        }
        .accessibilityIdentifier("playback.timeline")
    }

    // MARK: - Gestures

    private func drag(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged {
                guard pinchStart == nil else { return }
                let start = dragStart ?? playback.position
                dragStart = start
                playback.scrub(to: start - $0.translation.width / width * span)
            }
            .onEnded { _ in
                dragStart = nil
                if playback.isScrubbing { playback.seek(to: playback.position) }
            }
    }

    private var pinch: some Gesture {
        MagnifyGesture()
            .onChanged {
                let start = pinchStart ?? span
                pinchStart = start
                span = min(max(start / $0.magnification, Self.spans.lowerBound), Self.spans.upperBound)
            }
            .onEnded { _ in pinchStart = nil }
    }

    // MARK: - Drawing

    private func draw(
        _ hours: [Int: RecordedHour], _ scale: TimelineScale,
        in context: inout GraphicsContext, size: CGSize
    ) {
        let track = CGRect(x: 0, y: labelHeight, width: size.width, height: size.height - labelHeight)
        let step = 3.0

        // Bars stay at fixed times rather than fixed places, or they'd shimmer when dragged.
        let barLength = step * scale.span / scale.width
        var bar = (scale.time(at: 0) / barLength).rounded(.down) * barLength
        while bar < min(scale.time(at: size.width), Playback.now) {
            if let level = Self.activity(from: bar, to: bar + barLength, in: hours) {
                let height = 4 + (track.height - 4) * CGFloat(level)
                let rect = CGRect(
                    x: scale.x(of: bar), y: track.maxY - height, width: step - 1, height: height
                )
                context.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(.accentColor))
            }
            bar += barLength
        }

        for index in scale.hours {
            for review in hours[index]?.reviews ?? [] {
                let from = scale.x(of: review.start)
                let to = scale.x(of: review.end ?? Playback.now)
                let rect = CGRect(
                    x: from, y: track.minY, width: max(to - from, 3),
                    // Alerts are taller too, for anyone who can't tell the colors apart.
                    height: review.isAlert ? 7 : 4
                )
                context.fill(
                    Path(roundedRect: rect, cornerRadius: 2),
                    with: .color(review.isAlert ? .red : .orange)
                )
            }
        }

        for tick in scale.ticks(offsetFromGMT: TimeZone.current.secondsFromGMT(
            for: Date(timeIntervalSince1970: scale.center)
        ), spacing: labelSpacing) {
            let x = scale.x(of: tick)
            context.fill(
                Path(CGRect(x: x, y: track.minY, width: 0.5, height: track.height)),
                with: .color(.white.opacity(0.25))
            )
            context.draw(
                Text(Date(timeIntervalSince1970: tick), format: .dateTime.hour().minute())
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary),
                at: CGPoint(x: x, y: labelHeight / 2)
            )
        }
    }

    /// The most that moved between two times, or nil if nothing was recorded.
    static func activity(
        from start: Double, to end: Double, in hours: [Int: RecordedHour]
    ) -> Float? {
        var result: Float?
        let first = Int((start / RecordedHour.bucketLength).rounded(.down))
        let last = max(Int((end / RecordedHour.bucketLength).rounded(.up)), first + 1)
        let perHour = Int(RecordedHour.length / RecordedHour.bucketLength)
        for bucket in first ..< last {
            if let level = hours[bucket / perHour]?.activity[bucket % perHour] {
                result = max(result ?? 0, level)
            }
        }
        return result
    }
}

/// Places times on screen.
struct TimelineScale: Equatable {
    let center: Double
    let span: Double
    let width: Double

    func x(of time: Double) -> Double { ((time - center) / span + 0.5) * width }
    func time(at x: Double) -> Double { (x / width - 0.5) * span + center }

    var hours: ClosedRange<Int> {
        let first = RecordedHour.index(of: center - span / 2)
        let last = RecordedHour.index(of: min(center + span / 2, Playback.now))
        return first ... max(first, last)
    }

    /// Round local times, far enough apart for their labels to fit.
    func ticks(offsetFromGMT: Int, spacing: Double = 70) -> [Double] {
        guard width > 0 else { return [] }
        let steps = [60.0, 300, 600, 900, 1800, 3600, 7200, 10800, 21600, 43200]
        let step = steps.first { $0 / span * width >= spacing } ?? 86400
        let offset = Double(offsetFromGMT)
        let first = ((time(at: 0) + offset) / step).rounded(.up) * step - offset
        return Array(stride(from: first, through: time(at: width), by: step))
    }
}
