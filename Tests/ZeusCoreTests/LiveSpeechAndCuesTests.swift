import Foundation
import Testing
import ZeusVoice

struct LiveSpeechAndCuesTests {
    @Test func perceptualLevel() {
        #expect(LiveSpeechMath.perceptualLoudness(samples: []) == 0)
        #expect(LiveSpeechMath.perceptualLoudness(samples: [0, 0]) == 0)
        for db: Float in [-80, -52, -43, -34, -25, -16, 0] {
            let amplitude = pow(10, db / 20)
            let level = LiveSpeechMath.perceptualLoudness(samples: [amplitude, -amplitude])
            #expect(abs(level - min(1, max(0, (db + 52) / 36))) < 0.0001)
        }
    }

    @Test func completeCommand() {
        var tracker = LiveSpeechEndpointTracker()
        #expect(!tracker.shouldFinalize(at: 100))
        tracker.update(partial: "Open Safari", at: 0)
        let changed = tracker.update(partial: "Open Safari ", at: 0.8)
        #expect(!changed)
        #expect(!tracker.shouldFinalize(at: 0.949))
        #expect(tracker.shouldFinalize(at: 0.95))
    }

    @Test func incompleteCommandAndGrowth() {
        var tracker = LiveSpeechEndpointTracker()
        tracker.update(partial: "Can you write me", at: 0)
        #expect(!tracker.shouldFinalize(at: 1.649))
        #expect(tracker.shouldFinalize(at: 1.65))
        tracker.update(partial: "Can you write me a", at: 1)
        #expect(!tracker.shouldFinalize(at: 2.64))
        tracker.update(partial: "Can you write me a letter", at: 2)
        #expect(!tracker.shouldFinalize(at: 2.949))
        #expect(tracker.shouldFinalize(at: 2.95))
        tracker.noteSpeech(at: 3)
        #expect(!tracker.shouldFinalize(at: 3.9))
        #expect(tracker.shouldFinalize(at: 3.95))
    }

    @Test func vocabulary() {
        let expected = ["Zeus", "Skydive", "T3 Code", "DeepSeek", "Claude", "OpenAI", "Kimi",
                        "Safari", "Chrome", "Terminal", "Finder", "TextEdit", "GitHub", "ETHUSDT",
                        "Fish Audio", "Kokoro"]
        #expect(Set(expected).isSubset(of: LiveSpeechRecognizer.contextualStrings))
    }

    @Test(arguments: ZeusSoundCues.Cue.allCases)
    func cueWAV(_ cue: ZeusSoundCues.Cue) throws {
        let data = ZeusSoundCues.synthesizeWAV(for: cue)
        try #require(data.count > 44)
        func word(_ offset: Int) -> Int { Int(data[offset]) + 256 * Int(data[offset + 1]) }
        func dword(_ offset: Int) -> Int { word(offset) + 65536 * word(offset + 2) }
        #expect(data.prefix(4) == Data("RIFF".utf8))
        #expect(dword(4) == data.count - 8)
        #expect(data[8..<16] == Data("WAVEfmt ".utf8))
        #expect(dword(16) == 16)
        #expect(word(20) == 1)
        #expect(word(22) == 2)
        #expect(dword(24) == 44_100)
        #expect(dword(28) == 176_400)
        #expect(word(32) == 4)
        #expect(word(34) == 16)
        #expect(data[36..<40] == Data("data".utf8))
        #expect(dword(40) == data.count - 44)
        #expect((data.count - 44).isMultiple(of: 4))
        let frames = (data.count - 44) / 4
        #expect((0.035...0.140).contains(Double(frames) / 44_100))
        #expect(dword(44) == 0)
        #expect(dword(data.count - 4) == 0)
        for channel in [0, 2] {
            var energy = 0.0
            for frame in 0..<frames {
                let sample = Double(Int16(truncatingIfNeeded: word(44 + 4 * frame + channel)))
                energy += sample * sample
            }
            #expect(sqrt(energy / Double(frames)) > 0)
        }
    }
}
