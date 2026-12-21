import Foundation
import Testing
import ZeusCore

/// Repeat an exact failing stream by setting ZEUS_FUZZ_SEED to the logged run ID.
private struct SeededBytes: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state
    }
}

struct StabilityFuzzTests {
    @Test func mutatedPacketsAndActionsRespectSafetyInvariants() throws {
        let env = ProcessInfo.processInfo.environment
        let seed = UInt64(env["ZEUS_FUZZ_SEED"] ?? "") ?? 260
        let rounds = min(100_000, max(1, Int(env["ZEUS_FUZZ_ROUNDS"] ?? "") ?? 512))
        var bytes = SeededBytes(state: seed)
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        let secure = WindowContextSnapshot(focusedRole: "AXSecureTextField")
        for i in 0..<rounds {
            let payload = Data((0..<Int.random(in: 1...96, using: &bytes)).map { _ in UInt8(truncatingIfNeeded: bytes.next()) })
            let packet = RemoteVideoFramePacket(codec: .jpeg, width: 640, height: 480,
                                                timestampMs: UInt32(i), isKeyframe: true, payload: payload)
            var wire = packet.encoded()
            #expect(RemoteVideoFramePacket.decode(wire)?.payload == payload)
            wire.removeLast(Int.random(in: 1...wire.count, using: &bytes))
            #expect(RemoteVideoFramePacket.decode(wire) == nil)
            _ = RemoteVideoFramePacket.decode(payload)
            _ = try? decoder.decode(RemoteClientMessage.self, from: payload)

            let x = Double.random(in: -100...100, using: &bytes)
            let json = try encoder.encode(["x": x, "y": -x])
            var object = try #require(JSONSerialization.jsonObject(with: json) as? [String: Any])
            object["kind"] = "move"
            let event = try decoder.decode(RemoteInputEvent.self, from: JSONSerialization.data(withJSONObject: object))
            #expect(event.x == min(1, max(0, x)) && event.y == min(1, max(0, -x)))

            let raw = String(decoding: payload, as: UTF8.self)
            _ = InkDSLParser.parse(line: raw)
            _ = try? ActionParser.parse(toolCalls: [], assistantText: raw)
            let input: DesktopAction = i.isMultiple(of: 2) ? .paste(text: raw) : .typeText(text: raw, submit: true)
            #expect(SafetyGate.classifyRisk(action: input, context: secure) == .destructive)
            #expect(SafetyGate.reportingAction(input, context: secure).summary.contains("[REDACTED_SECRET]"))
            for mode in ReviewMode.allCases {
                let verdict = SafetyGate.evaluate(action: input, context: secure, interactionMode: .guide, reviewMode: mode)
                guard case .dryRunPreview = verdict else {
                    Issue.record("Guide allowed input at seed \(seed), round \(i)")
                    return
                }
            }
        }
    }
}
