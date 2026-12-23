import CoreGraphics
import Foundation
import Testing
@testable import Spyglass

private func be(_ value: Int, _ width: Int) -> Data {
    Data((0 ..< width).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) })
}

private func box(_ type: String, _ parts: Data...) -> Data {
    let body = parts.reduce(Data(), +)
    return be(body.count + 8, 4) + Data(type.utf8) + body
}

struct FragmentedMP4DemuxerTests {
    private let avcC = Data([1, 0x64, 0, 0x33])
    private let descriptor = Data([3, 2, 0, 0])

    private func track(id: Int, timescale: Int, entry: Data) -> Data {
        box("trak",
            box("tkhd", Data(count: 12), be(id, 4), Data(count: 68)),
            box("mdia",
                box("mdhd", Data(count: 12), be(timescale, 4), Data(count: 8)),
                box("minf", box("stbl", box("stsd", be(0, 4), be(1, 4), entry)))))
    }

    private var header: Data {
        box("ftyp", Data("iso5".utf8)) + box("moov",
            track(id: 1, timescale: 90000, entry: box(
                "avc1", Data(count: 24), be(2560, 2), be(1440, 2), Data(count: 50),
                box("avcC", avcC))),
            track(id: 2, timescale: 16000, entry: box(
                "mp4a", Data(count: 16), be(1, 2), Data(count: 6), be(16000 << 16, 4),
                box("esds", be(0, 4), descriptor))),
            box("mvex",
                box("trex", be(0, 4), be(1, 4), be(1, 4), be(3600, 4), be(0, 4), be(0x1010000, 4))))
    }

    /// Same layout go2rtc sends: one sample per fragment, described in `tfhd`.
    private func fragment(id: Int, time: Int, flags: Int, payload: Data) -> Data {
        box("moof",
            box("mfhd", be(0, 4), be(1, 4)),
            box("traf",
                box("tfhd", be(0x20038, 4), be(id, 4), be(3600, 4), be(payload.count, 4), be(flags, 4)),
                box("tfdt", be(1 << 24, 4), be(time, 8)),
                box("trun", be(1, 4), be(1, 4), be(108, 4))))
            + box("mdat", payload)
    }

    @Test func readsHeaderAndSamples() throws {
        var demuxer = FragmentedMP4Demuxer()
        #expect(try demuxer.read(header).isEmpty)
        #expect(demuxer.tracks[1] == .init(
            codec: .h264(width: 2560, height: 1440, configuration: avcC), timescale: 90000))
        #expect(demuxer.tracks[2] == .init(
            codec: .aac(sampleRate: 16000, channels: 1, cookie: descriptor), timescale: 16000))

        let key = try demuxer.read(fragment(id: 1, time: 0, flags: 0x2000000, payload: Data([1, 2, 3])))
        #expect(key == [.init(trackID: 1, data: Data([1, 2, 3]), decodeTime: 0,
                              presentationTime: 0, duration: 3600, isKeyframe: true)])
        let delta = try demuxer.read(
            fragment(id: 1, time: 5_000_000_000, flags: 0x1010000, payload: Data([4])))
        #expect(delta.first?.decodeTime == 5_000_000_000)
        #expect(delta.first?.isKeyframe == false)
    }

    @Test func readsRunsWithSeveralSamples() throws {
        var demuxer = FragmentedMP4Demuxer()
        _ = try demuxer.read(header)
        // Per-sample size and composition offset, a keyframe first, durations from trex.
        let run = box("trun", be(0xA05, 4), be(2, 4), be(0, 4), be(0x2000000, 4),
                      be(2, 4), be(100, 4), be(1, 4), be(-50, 4))
        let traf = box("traf", box("tfhd", be(0x20000, 4), be(1, 4)),
                       box("tfdt", be(0, 4), be(900, 4)), run)
        var chunk = box("moof", traf)
        let offset = chunk.count + 8
        let field = chunk.count - 20 - 4
        chunk.replaceSubrange(field ..< field + 4, with: be(offset, 4))
        let samples = try demuxer.read(chunk + box("mdat", Data([7, 8, 9])))
        #expect(samples.map(\.data) == [Data([7, 8]), Data([9])])
        #expect(samples.map(\.decodeTime) == [900, 4500])
        #expect(samples.map(\.presentationTime) == [1000, 4450])
        #expect(samples.map(\.isKeyframe) == [true, false])
    }

    @Test func survivesDamagedData() throws {
        let good = header + fragment(id: 1, time: 0, flags: 0, payload: Data([1, 2, 3]))
        for length in 0 ..< good.count {
            var demuxer = FragmentedMP4Demuxer()
            _ = try? demuxer.read(good.prefix(length))
        }
        for index in good.indices {
            var damaged = good
            damaged[index] = 0xFF
            var demuxer = FragmentedMP4Demuxer()
            _ = try? demuxer.read(damaged)
        }
    }
}

struct LiveClockTests {
    @Test func startsBehindTheNewestFrameAndHolds() {
        var clock = LiveClock()
        #expect(clock.advance(newest: 10, now: 0, rate: 0) == .jump(to: 10 - 0.35))
        #expect(clock.advance(newest: 10.04, now: 9.7, rate: 1) == .keep)
    }

    @Test func addsSlackAfterRunningDry() {
        var clock = LiveClock()
        _ = clock.advance(newest: 10, now: 0, rate: 0)
        #expect(clock.advance(newest: 11, now: 11.5, rate: 1) == .jump(to: 11 - 0.5))
        for _ in 0 ..< 20 { _ = clock.advance(newest: 11, now: 12, rate: 1) }
        #expect(clock.target == 1)
    }

    @Test func catchesUpGentlyOrJumpsWhenFarBehind() {
        var clock = LiveClock()
        _ = clock.advance(newest: 10, now: 0, rate: 0)
        #expect(clock.advance(newest: 12, now: 10.5, rate: 1) == .setRate(1.1))
        #expect(clock.advance(newest: 12, now: 11.3, rate: 1.1) == .keep)
        #expect(clock.advance(newest: 12, now: 11.7, rate: 1.1) == .setRate(1))
        #expect(clock.advance(newest: 20, now: 12, rate: 1) == .jump(to: 20 - 0.35))
    }
}

struct ZoomTests {
    private let size = CGSize(width: 400, height: 800)

    @Test func staysWithinLimits() {
        #expect(Zoom().scaled(to: 0.2, around: .zero, in: size) == Zoom())
        #expect(Zoom().scaled(to: 50, around: .zero, in: size).scale == 6)
        let moved = Zoom(scale: 2).moved(by: CGSize(width: 9999, height: -9999), in: size)
        #expect(moved.offset == CGSize(width: 200, height: -400))
    }

    @Test func keepsTheTouchedPointStill() {
        let zoomed = Zoom().scaled(to: 2, around: CGPoint(x: 300, y: 400), in: size)
        #expect(zoomed.offset == CGSize(width: -100, height: 0))
    }
}
