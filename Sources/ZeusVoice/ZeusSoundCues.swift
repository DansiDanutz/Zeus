import AVFoundation

@MainActor
public final class ZeusSoundCues {
    public enum Cue: String, CaseIterable, Sendable {
        case listenStart, listenEnd, actionLanded, confirmNeeded, error
    }

    private var players: [Cue: AVAudioPlayer] = [:]

    public init() {}

    public func play(_ cue: Cue) {
        if players[cue] == nil {
            players[cue] = try? AVAudioPlayer(data: Self.synthesizeWAV(for: cue))
        }
        guard let player = players[cue] else { return }
        player.currentTime = 0
        player.play()
    }

    public nonisolated static func synthesizeWAV(for cue: Cue) -> Data {
        let frequencies: [Double]
        let milliseconds: Int
        switch cue {
        case .listenStart: (frequencies, milliseconds) = ([880, 1320], 110)
        case .listenEnd: (frequencies, milliseconds) = ([620], 42)
        case .actionLanded: (frequencies, milliseconds) = ([1046], 65)
        case .confirmNeeded: (frequencies, milliseconds) = ([523, 659], 140)
        case .error: (frequencies, milliseconds) = ([220], 120)
        }
        let rate = 44_100
        let frames = rate * milliseconds / 1000
        var data = Data(capacity: 44 + frames * 4)
        func write<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: "RIFF".utf8)
        write(UInt32(36 + frames * 4))
        data.append(contentsOf: "WAVEfmt ".utf8)
        write(UInt32(16))
        write(UInt16(1))
        write(UInt16(2))
        write(UInt32(rate))
        write(UInt32(rate * 4))
        write(UInt16(4))
        write(UInt16(16))
        data.append(contentsOf: "data".utf8)
        write(UInt32(frames * 4))

        for (index, frequency) in frequencies.enumerated() {
            let count = frames * (index + 1) / frequencies.count - frames * index / frequencies.count
            let attack = Double(rate) * 0.003
            for i in 0..<count {
                let t = Double(i)
                let phase = 2 * Double.pi * frequency * t / Double(rate)
                let progress = min(t / attack, 1) - max(0, (t - attack) / (Double(count - 1) - attack))
                let envelope = 0.5 - 0.5 * cos(.pi * progress)
                let tone = sin(phase) + 0.16 * sin(2 * phase) + 0.04 * sin(3 * phase)
                let sample = Int16(8500 * envelope * tone)
                write(sample)
                write(sample)
            }
        }
        return data
    }
}
