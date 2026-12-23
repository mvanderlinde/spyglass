import Foundation

/// A sound format cameras accept, and how to turn samples into it.
struct VoiceFormat: Equatable, Sendable {
    enum Coding: String, Sendable {
        case pcmu = "PCMU", pcma = "PCMA", l16 = "L16"
    }

    let coding: Coding
    let sampleRate: Int
    let payloadType: UInt8

    /// A 50th of a second, the usual size for speech.
    var samplesPerPacket: Int { sampleRate / 50 }

    func encode(_ samples: some Sequence<Int16>) -> Data {
        switch coding {
        case .pcmu: Data(samples.map(Self.muLaw))
        case .pcma: Data(samples.map(Self.aLaw))
        case .l16: Data(samples.flatMap { [UInt8(truncatingIfNeeded: $0 >> 8), UInt8(truncatingIfNeeded: $0)] })
        }
    }

    /// G.711 keeps a sign, the position of the highest bit, and the four bits after it.
    static func muLaw(_ sample: Int16) -> UInt8 {
        let level = min(Int(sample.magnitude), 32635) + 132
        let exponent = max(0, Int.bitWidth - 1 - level.leadingZeroBitCount - 7)
        let mantissa = (level >> (exponent + 3)) & 0x0F
        return ~UInt8((sample < 0 ? 0x80 : 0) | exponent << 4 | mantissa)
    }

    static func aLaw(_ sample: Int16) -> UInt8 {
        let level = sample < 0 ? -(Int(sample) + 1) : Int(sample)
        let exponent = level < 256 ? 0 : Int.bitWidth - 1 - level.leadingZeroBitCount - 7
        let mantissa = (level >> (exponent == 0 ? 4 : exponent + 3)) & 0x0F
        return UInt8((sample < 0 ? 0 : 0x80) | exponent << 4 | mantissa) ^ 0x55
    }
}

/// Cuts speech into numbered RTP packets, framed for sending inside an RTSP connection.
struct VoicePacketizer {
    let format: VoiceFormat
    let channel: UInt8
    private var sequence = UInt16.random(in: 0 ... .max)
    private var timestamp = UInt32.random(in: 0 ... .max)
    private let source = UInt32.random(in: 0 ... .max)
    private var isFirst = true
    private var waiting: [Int16] = []

    init(format: VoiceFormat, channel: UInt8) {
        self.format = format
        self.channel = channel
    }

    /// Returns whole packets, keeping any leftover samples for next time.
    mutating func add(_ samples: [Int16]) -> [Data] {
        waiting += samples
        let size = format.samplesPerPacket
        var packets: [Data] = []
        var start = 0
        while waiting.count - start >= size {
            packets.append(packet(waiting[start ..< start + size]))
            start += size
        }
        waiting.removeFirst(start)
        return packets
    }

    private mutating func packet(_ samples: ArraySlice<Int16>) -> Data {
        let payload = format.encode(samples)
        var data = Data([0x24, channel])
        data.append(bigEndian: UInt16(12 + payload.count))
        data.append(contentsOf: [0x80, (isFirst ? 0x80 : 0) | format.payloadType])
        data.append(bigEndian: sequence)
        data.append(bigEndian: timestamp)
        data.append(bigEndian: source)
        data.append(payload)
        isFirst = false
        sequence &+= 1
        timestamp &+= UInt32(samples.count)
        return data
    }
}

private extension Data {
    mutating func append(bigEndian value: some FixedWidthInteger) {
        Swift.withUnsafeBytes(of: value.bigEndian) { append(contentsOf: $0) }
    }
}
