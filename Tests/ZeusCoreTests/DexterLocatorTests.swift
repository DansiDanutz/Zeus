import CoreGraphics
import Foundation
import Network
import Synchronization
import Testing
@testable import ZeusBrain
import ZeusCore
@testable import ZeusDesktop

/// Answers like a Dexter server, on this Mac only.
private final class FakeDexter: Sendable {
    enum Behaviour: Sendable { case answers(String), silent, greetsOnly, wrongVersion }
    let listener: NWListener
    let questions = Mutex([[String: String]]())
    let connections = Mutex(0)

    init(_ behaviour: Behaviour) async throws {
        let parameters = NWParameters.tcp
        parameters.defaultProtocolStack.applicationProtocols.insert(NWProtocolWebSocket.Options(), at: 0)
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            self?.connections.withLock { $0 += 1 }
            connection.start(queue: .global())
            self?.serve(connection, behaviour)
        }
        let isReady = AsyncStream<Void>.makeStream()
        listener.stateUpdateHandler = { if case .ready = $0 { isReady.continuation.finish() } }
        listener.start(queue: .global())
        for await _ in isReady.stream {}
    }

    var url: String { "ws://127.0.0.1:\(listener.port!.rawValue)/ws" }

    private func serve(_ connection: NWConnection, _ behaviour: Behaviour) {
        connection.receiveMessage { [weak self] data, _, _, error in
            guard let self, let data, error == nil, let message = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
            questions.withLock { $0.append(message.mapValues { "\($0)" }) }
            let version = if case .wrongVersion = behaviour { 5 } else { 106 }
            let reply: String? = switch (behaviour, message["type"] as? String) {
            case (.silent, _), (.greetsOnly, "step"): nil
            case let (.answers(text), "step"): text
            default: "{\"protocol_version\":\(version),\"control_hz\":20,\"combine\":{\"name\":\"play_steps\"}}"
            }
            if let reply {
                let context = NWConnection.ContentContext(identifier: "reply", metadata: [NWProtocolWebSocket.Metadata(opcode: .text)])
                connection.send(content: Data(reply.utf8), contentContext: context, completion: .idempotent)
            }
            serve(connection, behaviour)
        }
    }

    deinit { listener.cancel() }
}

@Suite("A Dexter server only says where something is")
struct DexterLocatorTests {
    private let picture = TextPicture().frame()

    private func locate(_ behaviour: FakeDexter.Behaviour, timeout: Double = 60) async throws -> CGPoint? {
        let server = try await FakeDexter(behaviour)
        return try await DexterMotorClient.locate("Export", in: picture, rawURL: server.url, timeoutSeconds: timeout)
    }

    @Test func thePlaceIsGivenInPointsOfTheScreen() async throws {
        #expect(try await locate(.answers(#"{"x":0.5,"y":0.25,"action":"click"}"#)) == CGPoint(x: 720, y: 225))
        #expect(try await locate(.answers(#"{"x":500,"y":250}"#)) == CGPoint(x: 720, y: 225))
        #expect(try await locate(.answers(#"{"status":"impossible"}"#)) == nil)
        let topLeft = try #require(try await locate(.answers(#"{"x":1,"y":1}"#)))
        #expect(topLeft.x < 5 && topLeft.y < 5, "Expected integer (1,1) to resolve on grid1000 top-left, got \(topLeft)")
        let explicitUnit01 = try #require(try await locate(.answers(#"{"x":1,"y":1,"unit":"unit01"}"#)))
        #expect(explicitUnit01.x > 1400 && explicitUnit01.y > 850, "Expected explicit unit01 (1,1) near bottom-right, got \(explicitUnit01)")
    }

    @Test(arguments: [#"{"x":5000,"y":10}"#, #"{"x":-4,"y":10}"#, "nonsense"]) func aUselessAnswerIsRefused(answer: String) async {
        await #expect(throws: DexterClientError.self) { try await locate(.answers(answer)) }
    }

    @Test func anotherVersionGetsNoPicture() async throws {
        let server = try await FakeDexter(.wrongVersion)
        await #expect(throws: DexterClientError.self) { try await DexterMotorClient.locate("Export", in: picture, rawURL: server.url, timeoutSeconds: 60) }
        #expect(server.questions.withLock { $0.allSatisfy { $0["image_base64"] == nil } })
    }

    @Test func aSilentServerDoesNotHoldZeusUp() async throws {
        let server = try await FakeDexter(.silent), start = ContinuousClock.now
        await #expect(throws: DexterClientError.self) { try await DexterMotorClient.locate("Export", in: picture, rawURL: server.url, timeoutSeconds: 1) }
        let probe = await DexterMotorClient.probe(rawURL: server.url, timeoutSeconds: 1)
        #expect((try? probe.get()) == nil)
        #expect(start.duration(to: .now) < .seconds(20))
    }

    @Test func stoppingEndsTheQuestion() async throws {
        let server = try await FakeDexter(.greetsOnly), picture = picture, start = ContinuousClock.now
        let question = Task { try await DexterMotorClient.locate("Export", in: picture, rawURL: server.url, timeoutSeconds: 60) }
        while server.questions.withLock({ $0.count }) < 2, start.duration(to: .now) < .seconds(20) { try await Task.sleep(for: .milliseconds(20)) }
        question.cancel()
        let result = await question.result
        #expect((try? result.get()) == nil)
        #expect(start.duration(to: .now) < .seconds(30))
    }

    private func run(_ url: String?, reviewMode: ReviewMode = .never, allows: Bool = true, label: String = "Export", driver: any DesktopInputDriver) async throws -> ScriptedRun.Outcome {
        var script = ScriptedRun(goal: "Click Export")
        script.dexterURL = url
        script.reviewMode = reviewMode
        script.allows = allows
        script.hit = { _ in label }
        script.driver = driver
        return try await script.start([.find("Export"), .done("Clicked.")])
    }

    @Test func zeusClicksItselfAfterItsOwnChecks() async throws {
        let server = try await FakeDexter(.answers(#"{"x":0.5,"y":0.5,"action":"double_click"}"#)), driver = SlowDriver {}
        _ = try await run(server.url, driver: driver)
        #expect(await driver.pressed == 1)
        #expect(server.questions.withLock { $0.last?["instruction"] } == "Move to Export")
    }

    /// What is really there decides, not what the server was asked for.
    @Test func aDangerousControlThereIsStillAskedAbout() async throws {
        let server = try await FakeDexter(.answers(#"{"x":0.5,"y":0.5}"#)), driver = SlowDriver {}
        _ = try await run(server.url, reviewMode: .safe, allows: false, label: "Delete Everything", driver: driver)
        #expect(await driver.pressed == 0)
    }

    @Test func withoutTheSettingNothingIsSent() async throws {
        #expect(ZeusConfig().enableDexterLocator == false)
        let server = try await FakeDexter(.answers(#"{"x":0.5,"y":0.5}"#)), driver = SlowDriver {}
        _ = try await run(nil, driver: driver)
        #expect(await driver.pressed == 0)
        #expect(server.connections.withLock { $0 } == 0)
    }
}
