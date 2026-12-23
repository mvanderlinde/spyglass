import AVFoundation

/// Makes the alarm's sounds, so no audio files are needed.
@MainActor
enum AlarmSound {
    private nonisolated static let sampleRate = 22050

    /// Three rising beeps, then a rest.
    static func tone() -> AVAudioPlayer? {
        player(seconds: 1.4) { time in
            let beep = Int(time / 0.25)
            guard beep < 3 else { return 0 }
            let local = time - Double(beep) * 0.25
            guard local < 0.18 else { return 0 }
            // Short fades avoid clicks.
            let fade = min(local / 0.01, (0.18 - local) / 0.01, 1)
            let pitch = [880.0, 1108.7, 1318.5][beep]
            let phase = 2 * Double.pi * pitch * local
            return 0.9 * fade * (0.75 * sin(phase) + 0.25 * sin(3 * phase))
        }
    }

    static func silence() -> AVAudioPlayer? { player(seconds: 1) { _ in 0 } }

    private static func player(seconds: Double, _ wave: (Double) -> Double) -> AVAudioPlayer? {
        let player = try? AVAudioPlayer(data: wav(seconds: seconds, wave))
        player?.numberOfLoops = -1
        player?.prepareToPlay()
        return player
    }

    nonisolated static func wav(seconds: Double, _ wave: (Double) -> Double) -> Data {
        let count = Int(seconds * Double(sampleRate))
        var data = Data()
        func add(_ value: some FixedWidthInteger) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: "RIFF".utf8)
        add(UInt32(36 + count * 2))
        data.append(contentsOf: "WAVEfmt ".utf8)
        add(UInt32(16)); add(UInt16(1)); add(UInt16(1))
        add(UInt32(sampleRate)); add(UInt32(sampleRate * 2)); add(UInt16(2)); add(UInt16(16))
        data.append(contentsOf: "data".utf8)
        add(UInt32(count * 2))
        for index in 0 ..< count {
            let level = min(max(wave(Double(index) / Double(sampleRate)), -1), 1)
            add(Int16(level * 32767))
        }
        return data
    }
}
