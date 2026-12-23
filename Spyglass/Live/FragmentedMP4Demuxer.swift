import Foundation

/// Pulls encoded frames out of the fragmented MP4 that go2rtc sends for live view.
///
/// Every chunk must hold whole boxes, with each `moof` alongside its `mdat`, which is
/// how go2rtc frames its WebSocket messages.
struct FragmentedMP4Demuxer {
    enum Codec: Equatable {
        /// `configuration` is the `avcC` or `hvcC` payload.
        case h264(width: Int, height: Int, configuration: Data)
        case hevc(width: Int, height: Int, configuration: Data)
        /// `cookie` is the MPEG-4 elementary stream descriptor.
        case aac(sampleRate: Double, channels: Int, cookie: Data)
    }

    struct Track: Equatable {
        var codec: Codec
        var timescale: Int32
    }

    struct Sample: Equatable {
        var trackID: UInt32
        var data: Data
        var decodeTime: Int64
        var presentationTime: Int64
        var duration: Int64
        var isKeyframe: Bool
    }

    enum Failure: Error { case malformed }

    private struct Defaults {
        var duration: UInt32 = 0
        var size: UInt32 = 0
        var flags: UInt32 = 0
    }

    private struct Box {
        let type: String
        let start: Int
        let body: Range<Int>
    }

    private(set) var tracks: [UInt32: Track] = [:]
    private var defaults: [UInt32: Defaults] = [:]

    /// Reads one chunk, updating `tracks` if it holds a header, and returns its samples.
    mutating func read(_ chunk: Data) throws -> [Sample] {
        let bytes = Bytes(chunk)
        var samples: [Sample] = []
        for box in try Self.boxes(in: bytes, bytes.all) {
            switch box.type {
            case "moov": try readHeader(bytes, box.body)
            case "moof": samples += try readFragment(bytes, box)
            default: break
            }
        }
        return samples
    }

    // MARK: - Header

    private mutating func readHeader(_ bytes: Bytes, _ range: Range<Int>) throws {
        tracks = [:]
        defaults = [:]
        for box in try Self.boxes(in: bytes, range) {
            if box.type == "trak" {
                try readTrack(bytes, box.body)
            } else if box.type == "mvex" {
                for trex in try Self.boxes(in: bytes, box.body) where trex.type == "trex" {
                    let at = trex.body.lowerBound
                    defaults[try bytes.u32(at + 4)] = Defaults(
                        duration: try bytes.u32(at + 12),
                        size: try bytes.u32(at + 16),
                        flags: try bytes.u32(at + 20)
                    )
                }
            }
        }
    }

    private mutating func readTrack(_ bytes: Bytes, _ range: Range<Int>) throws {
        guard let header = try Self.find(["tkhd"], bytes, range),
              let media = try Self.find(["mdia", "mdhd"], bytes, range),
              let descriptions = try Self.find(["mdia", "minf", "stbl", "stsd"], bytes, range)
        else { throw Failure.malformed }

        let id = try bytes.u32(header.lowerBound + (bytes.u8(header.lowerBound) == 1 ? 20 : 12))
        let timescale = try bytes.u32(media.lowerBound + (bytes.u8(media.lowerBound) == 1 ? 20 : 12))
        guard timescale > 0, timescale <= UInt32(Int32.max), descriptions.count > 8 else {
            throw Failure.malformed
        }
        // Tracks in formats the app can't play are left out, so the rest still work.
        guard let entry = try Self.boxes(
            in: bytes, descriptions.lowerBound + 8 ..< descriptions.upperBound
        ).first, let codec = try Self.codec(bytes, entry) else { return }
        tracks[id] = Track(codec: codec, timescale: Int32(timescale))
    }

    private static func codec(_ bytes: Bytes, _ entry: Box) throws -> Codec? {
        let at = entry.body.lowerBound
        switch entry.type {
        case "avc1", "avc3", "hvc1", "hev1":
            guard entry.body.count > 78 else { throw Failure.malformed }
            let width = Int(try bytes.u16(at + 24)), height = Int(try bytes.u16(at + 26))
            let children = at + 78 ..< entry.body.upperBound
            if let avcC = try find(["avcC"], bytes, children) {
                return .h264(width: width, height: height, configuration: try bytes.data(avcC))
            }
            if let hvcC = try find(["hvcC"], bytes, children) {
                return .hevc(width: width, height: height, configuration: try bytes.data(hvcC))
            }
            throw Failure.malformed
        case "mp4a":
            guard entry.body.count > 28,
                  let esds = try find(["esds"], bytes, at + 28 ..< entry.body.upperBound),
                  esds.count > 4
            else { throw Failure.malformed }
            return .aac(
                sampleRate: Double(try bytes.u32(at + 24)) / 65536,
                channels: Int(try bytes.u16(at + 16)),
                cookie: try bytes.data(esds.lowerBound + 4 ..< esds.upperBound)
            )
        default:
            return nil
        }
    }

    // MARK: - Fragments

    private func readFragment(_ bytes: Bytes, _ moof: Box) throws -> [Sample] {
        var samples: [Sample] = []
        for traf in try Self.boxes(in: bytes, moof.body) where traf.type == "traf" {
            let children = try Self.boxes(in: bytes, traf.body)
            guard let tfhd = children.first(where: { $0.type == "tfhd" })?.body else {
                throw Failure.malformed
            }
            var at = tfhd.lowerBound
            let flags = try bytes.u32(at)
            let id = try bytes.u32(at + 4)
            at += 8
            guard tracks[id] != nil else { continue }

            func optional(_ flag: UInt32) throws -> UInt32? {
                guard flags & flag != 0 else { return nil }
                defer { at += 4 }
                return try bytes.u32(at)
            }
            if flags & 0x1 != 0 { at += 8 }
            _ = try optional(0x2)
            var fallback = defaults[id] ?? Defaults()
            if let value = try optional(0x8) { fallback.duration = value }
            if let value = try optional(0x10) { fallback.size = value }
            if let value = try optional(0x20) { fallback.flags = value }

            var time: Int64 = 0
            if let tfdt = children.first(where: { $0.type == "tfdt" })?.body {
                time = try bytes.u8(tfdt.lowerBound) == 1
                    ? bytes.i64(tfdt.lowerBound + 4)
                    : Int64(bytes.u32(tfdt.lowerBound + 4))
            }
            for run in children where run.type == "trun" {
                samples += try readRun(
                    bytes, run.body, trackID: id, moofStart: moof.start,
                    fallback: fallback, time: &time
                )
            }
        }
        return samples
    }

    private func readRun(
        _ bytes: Bytes, _ body: Range<Int>, trackID: UInt32, moofStart: Int,
        fallback: Defaults, time: inout Int64
    ) throws -> [Sample] {
        var at = body.lowerBound
        func next() throws -> UInt32 {
            defer { at += 4 }
            return try bytes.u32(at)
        }
        let flags = try next()
        let count = Int(try next())
        guard flags & 0x1 != 0, count <= bytes.count else { throw Failure.malformed }
        var offset = moofStart + Int(Int32(bitPattern: try next()))
        let firstFlags = flags & 0x4 != 0 ? try next() : nil

        var samples: [Sample] = []
        for index in 0 ..< count {
            let duration = flags & 0x100 != 0 ? try next() : fallback.duration
            let size = Int(flags & 0x200 != 0 ? try next() : fallback.size)
            let ownFlags = flags & 0x400 != 0 ? try next() : fallback.flags
            let shift = flags & 0x800 != 0 ? Int64(Int32(bitPattern: try next())) : 0
            let sampleFlags = index == 0 ? firstFlags ?? ownFlags : ownFlags
            guard offset >= 0 else { throw Failure.malformed }

            samples.append(Sample(
                trackID: trackID,
                data: try bytes.data(offset ..< offset + size),
                decodeTime: time,
                presentationTime: time &+ shift,
                duration: Int64(duration),
                isKeyframe: sampleFlags & 0x10000 == 0
            ))
            offset += size
            time = time &+ Int64(duration)
        }
        return samples
    }

    // MARK: - Boxes

    private static func boxes(in bytes: Bytes, _ range: Range<Int>) throws -> [Box] {
        var result: [Box] = []
        var at = range.lowerBound
        while at < range.upperBound {
            var size = Int(try bytes.u32(at))
            let type = String(decoding: try bytes.data(at + 4 ..< at + 8), as: UTF8.self)
            var header = 8
            if size == 1 {
                size = Int(try bytes.i64(at + 8))
                header = 16
            } else if size == 0 {
                size = range.upperBound - at
            }
            guard size >= header, size <= range.upperBound - at else { throw Failure.malformed }
            result.append(Box(type: type, start: at, body: at + header ..< at + size))
            at += size
        }
        return result
    }

    private static func find(
        _ path: [String], _ bytes: Bytes, _ range: Range<Int>
    ) throws -> Range<Int>? {
        var range = range
        for type in path {
            guard let box = try boxes(in: bytes, range).first(where: { $0.type == type }) else {
                return nil
            }
            range = box.body
        }
        return range
    }

    /// Bounds-checked big-endian reads, since this data comes from the network.
    private struct Bytes {
        private let storage: [UInt8]
        init(_ data: Data) { storage = [UInt8](data) }

        var count: Int { storage.count }
        var all: Range<Int> { 0 ..< storage.count }

        private func integer(_ at: Int, _ width: Int) throws -> UInt64 {
            guard at >= 0, at <= storage.count - width else { throw Failure.malformed }
            return storage[at ..< at + width].reduce(0) { $0 << 8 | UInt64($1) }
        }

        func u8(_ at: Int) throws -> UInt8 { UInt8(try integer(at, 1)) }
        func u16(_ at: Int) throws -> UInt16 { UInt16(try integer(at, 2)) }
        func u32(_ at: Int) throws -> UInt32 { UInt32(try integer(at, 4)) }
        func i64(_ at: Int) throws -> Int64 {
            guard let value = Int64(exactly: try integer(at, 8)) else { throw Failure.malformed }
            return value
        }

        func data(_ range: Range<Int>) throws -> Data {
            guard range.lowerBound >= 0, range.upperBound <= storage.count else {
                throw Failure.malformed
            }
            return Data(storage[range])
        }
    }
}
