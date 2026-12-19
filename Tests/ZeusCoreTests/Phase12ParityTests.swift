import AVFoundation
import CoreGraphics
import Foundation
import Testing
import ZeusBrain
import ZeusCore
import ZeusDesktop
import ZeusMCP
import ZeusUI
import ZeusVoice

// MARK: - Helpers

private struct Phase12Timeout: Error {}

private func phase12TempDirectory(_ label: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("zeus-phase12-\(label)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func phase12SolidImage(width: Int, height: Int) -> CGImage {
    let ctx = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.setFillColor(CGColor(red: 0.12, green: 0.24, blue: 0.42, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    ctx.setFillColor(CGColor(red: 0.96, green: 0.72, blue: 0.18, alpha: 1))
    ctx.fill(CGRect(x: 10, y: 10, width: 40, height: 30))
    return ctx.makeImage()!
}

private func withPhase12Timeout<T: Sendable>(
    _ seconds: Double,
    _ operation: @escaping @Sendable () async throws -> T
) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await operation() }
        group.addTask {
            try await Task.sleep(for: .seconds(seconds))
            throw Phase12Timeout()
        }
        let result = try await group.next()!
        group.cancelAll()
        return result
    }
}

private func receivePhase12Message(
    _ ws: URLSessionWebSocketTask,
    timeout: Double = 6
) async throws -> URLSessionWebSocketTask.Message {
    try await withPhase12Timeout(timeout) {
        try await ws.receive()
    }
}

private func phase12JSON(_ message: URLSessionWebSocketTask.Message) -> [String: Any]? {
    switch message {
    case let .string(text):
        return try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
    case let .data(data):
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    @unknown default:
        return nil
    }
}

private func phase12SampleTranscript(sessionID: String = "phase12-session") -> SessionTranscript {
    SessionTranscript(
        sessionID: sessionID,
        goal: "Export the quarterly report",
        provider: .deepseek,
        model: "deepseek-flash",
        interactionMode: .act,
        reviewMode: .safe,
        startedAt: "2026-12-19T10:00:00Z",
        endedAt: "2026-12-19T10:01:00Z",
        outcome: "completed",
        finalSummary: "Report exported successfully",
        steps: [
            TranscriptStep(
                step: 1,
                timestamp: "2026-12-19T10:00:05Z",
                actionSummary: "click Export",
                risk: "low",
                verdict: "executed",
                logicalX: 420,
                logicalY: 240,
                frameChanged: true,
                latencyMs: 310
            ),
            TranscriptStep(
                step: 2,
                timestamp: "2026-12-19T10:00:12Z",
                actionSummary: "press cmd+s",
                risk: "low",
                verdict: "executed",
                latencyMs: 120
            ),
        ]
    )
}

// MARK: - Remote Desktop Protocol

@Suite("RemoteDesktopProtocol")
struct RemoteDesktopProtocolTests {
    @Test("Pairing codes normalize, format, and compare safely")
    func pairingCodeBehavior() {
        let code = RemotePairingCode(code: "123-456")
        #expect(code.code == "123456")
        #expect(code.formatted == "123 456")
        #expect(code.matches("123 456"))
        #expect(code.matches(" 123456 "))
        #expect(!code.matches("123457"))
        #expect(!code.matches(""))
        #expect(!code.matches("12345"))
        let generated = RemotePairingCode.generate()
        #expect(generated.code.count == 6)
        let allDigits = generated.code.allSatisfy { $0.isNumber }
        #expect(allDigits)
        #expect(!RemotePairingCode(code: "").matches(""))
    }

    @Test("Remote scale clamps to >= 64 px and output stays even with preserved aspect")
    func remoteScaleAndOutputSize() {
        #expect(RemoteDesktopConfiguration.clampScale(10) == 64)
        #expect(RemoteDesktopConfiguration.clampScale(10_000) == 4096)
        var config = RemoteDesktopConfiguration(remoteScale: 1, fps: 99)
        #expect(config.remoteScale == 64)
        #expect(config.fps == 30)
        config = config.effective
        #expect(config.remoteScale == 64)

        let landscape = RemoteDesktopConfiguration.outputSize(sourceWidth: 2880, sourceHeight: 1800, remoteScale: 1280)
        #expect(landscape.width == 1280)
        #expect(landscape.height == 800)
        #expect(landscape.width % 2 == 0 && landscape.height % 2 == 0)

        let portrait = RemoteDesktopConfiguration.outputSize(sourceWidth: 1170, sourceHeight: 2532, remoteScale: 640)
        #expect(portrait.height == 640)
        #expect(portrait.width < portrait.height)

        let tiny = RemoteDesktopConfiguration.outputSize(sourceWidth: 3000, sourceHeight: 1000, remoteScale: 5)
        #expect(max(tiny.width, tiny.height) >= 64)
        #expect(tiny.width % 2 == 0 && tiny.height % 2 == 0)
    }

    @Test("Video frame packet round-trips and rejects malformed data")
    func framePacketRoundTrip() {
        let original = RemoteVideoFramePacket(
            codec: .h264,
            width: 1280,
            height: 800,
            timestampMs: 123_456,
            isKeyframe: true,
            payload: Data([0x00, 0x00, 0x00, 0x02, 0x65, 0x88, 0x84])
        )
        let encoded = original.encoded()
        #expect(encoded.count == RemoteVideoFramePacket.headerSize + original.payload.count)
        let decoded = RemoteVideoFramePacket.decode(encoded)
        #expect(decoded == original)
        #expect(RemoteVideoFramePacket.decode(Data()) == nil)
        #expect(RemoteVideoFramePacket.decode(encoded.prefix(12)) == nil)
        var corrupt = encoded
        corrupt[0] = 0x00
        #expect(RemoteVideoFramePacket.decode(corrupt) == nil)
        var corruptCodec = encoded
        corruptCodec[1] = 0x7F
        #expect(RemoteVideoFramePacket.decode(corruptCodec) == nil)

        let jpegPacket = RemoteVideoFramePacket(codec: .jpeg, width: 64, height: 64, timestampMs: 1, isKeyframe: true, payload: Data([0xFF, 0xD8, 0xFF, 0xD9]))
        #expect(RemoteVideoFramePacket.decode(jpegPacket.encoded()) == jpegPacket)
    }

    @Test("Client and server JSON messages match the browser player wire format")
    func messageJSONWireFormat() throws {
        let authLine = #"{"type":"auth","code":"123456"}"#
        let auth = try JSONDecoder().decode(RemoteClientMessage.self, from: Data(authLine.utf8))
        #expect(auth.kind == .auth)
        #expect(auth.code == "123456")

        let inputLine = #"{"type":"input","event":{"kind":"double_click","x":0.25,"y":0.75}}"#
        let input = try JSONDecoder().decode(RemoteClientMessage.self, from: Data(inputLine.utf8))
        #expect(input.kind == .input)
        #expect(input.event?.kind == .doubleClick)
        #expect(input.event?.x == 0.25)
        #expect(input.event?.y == 0.75)

        let clamped = RemoteInputEvent(kind: .move, x: 2.5, y: -1.0)
        #expect(clamped.x == 1.0 && clamped.y == 0.0)

        let server = RemoteServerMessage(
            kind: .videoConfig,
            codec: .h264,
            width: 1280,
            height: 800,
            descriptionBase64: "AQID",
            codecString: "avc1.64001f"
        )
        let encoded = try JSONEncoder().encode(server)
        let json = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(json["type"] as? String == "video_config")
        #expect(json["codec"] as? String == "h264")
        #expect(json["description"] as? String == "AQID")
        #expect(json["codecString"] as? String == "avc1.64001f")
        let roundTrip = try JSONDecoder().decode(RemoteServerMessage.self, from: encoded)
        #expect(roundTrip == server)
    }
}

// MARK: - Remote Video Encoder & Server

@Suite("RemoteDesktopServerAndEncoder")
struct RemoteDesktopServerTests {
    @Test("VideoToolbox H.264 encoder produces keyframes with an avcC description")
    func h264EncoderProducesAVCC() async throws {
        let image = phase12SolidImage(width: 160, height: 90)
        let encoder = try #require(RemoteVideoEncoder(codec: .h264, width: 160, height: 90, fps: 10))
        let first = try #require(await encoder.encode(image: image, timestampMs: 0, forceKeyframe: true))
        #expect(first.codec == .h264)
        #expect(first.isKeyframe)
        #expect(first.width == 160 && first.height == 90)
        #expect(!first.payload.isEmpty)
        let description = try #require(first.parameterSetDescription)
        #expect(description.first == 1)
        #expect(description.count >= 7)
        let second = try #require(await encoder.encode(image: image, timestampMs: 100))
        #expect(!second.payload.isEmpty)

        if let hevc = RemoteVideoEncoder(codec: .hevc, width: 160, height: 90, fps: 10),
           let hevcFrame = await hevc.encode(image: image, timestampMs: 0, forceKeyframe: true) {
            #expect(hevcFrame.codec == .hevc)
            #expect(hevcFrame.parameterSetDescription?.first == 1)
            #expect(!hevcFrame.payload.isEmpty)
        }
    }

    @Test("Server serves the player, pairs clients, streams frames, and accepts input over WebSocket")
    func serverEndToEnd() async throws {
        let pairing = RemotePairingCode(code: "424242")
        let config = RemoteDesktopConfiguration(
            enabled: true,
            port: 0,
            remoteScale: 64,
            fps: 5,
            codec: .jpeg,
            requirePairing: true,
            allowRemoteInput: true
        )
        let server = RemoteDesktopServer(configuration: config, pairingCode: pairing, sessionName: "Test Mac")
        let eventBox = Phase12EventBox()
        server.onInput = { event in
            await eventBox.record(event)
            return true
        }
        let endpoint = try await server.start()
        defer { server.stop() }
        #expect(endpoint.port > 0)
        #expect(endpoint.pairingCode == "424242")
        #expect(endpoint.playerURLString.hasPrefix("http://127.0.0.1:"))

        // HTTP player page
        let (htmlData, response) = try await URLSession.shared.data(from: URL(string: endpoint.playerURLString)!)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        let html = String(decoding: htmlData, as: UTF8.self)
        #expect(html.contains("Zeus Remote Desktop"))
        #expect(html.contains("pairBtn"))

        // Status endpoint
        let statusURL = URL(string: "http://127.0.0.1:\(endpoint.port)/status")!
        let (statusData, _) = try await URLSession.shared.data(from: statusURL)
        let statusJSON = try #require(JSONSerialization.jsonObject(with: statusData) as? [String: Any])
        #expect(statusJSON["running"] as? Bool == true)
        #expect(statusJSON["tailscaleHint"] as? String == RemoteDesktopHints.tailscaleServeCommand(port: endpoint.port))

        let session = URLSession(configuration: .ephemeral)
        let ws = session.webSocketTask(with: URL(string: endpoint.streamURLString)!)
        ws.resume()
        defer { ws.cancel(with: .normalClosure, reason: nil) }

        let hello = try await receivePhase12Message(ws)
        #expect(phase12JSON(hello)?["type"] as? String == "auth_required")

        // Wrong code first: rejected
        try await ws.send(.string(#"{"type":"auth","code":"000000"}"#))
        let failed = try await receivePhase12Message(ws)
        #expect(phase12JSON(failed)?["type"] as? String == "auth_failed")

        // Correct code pairs and announces video config
        try await ws.send(.string(#"{"type":"auth","code":"424242"}"#))
        let paired = try await receivePhase12Message(ws)
        #expect(phase12JSON(paired)?["type"] as? String == "paired")
        #expect(phase12JSON(paired)?["sessionName"] as? String == "Test Mac")

        server.updateVideoConfig(RemoteServerMessage(
            kind: .videoConfig,
            codec: .jpeg,
            width: 64,
            height: 64,
            descriptionBase64: nil,
            codecString: nil
        ))
        let configMessage = try await receivePhase12Message(ws)
        let configJSON = phase12JSON(configMessage)
        #expect(configJSON?["type"] as? String == "video_config")
        #expect(configJSON?["width"] as? Int == 64)

        // Broadcast a frame and verify the exact binary packet arrives
        let packet = RemoteVideoFramePacket(
            codec: .jpeg,
            width: 64,
            height: 64,
            timestampMs: 42,
            isKeyframe: true,
            payload: Data([0xFF, 0xD8, 0xFF, 0xD9, 0x01])
        )
        server.broadcast(frame: packet)
        let binaryMessage = try await receivePhase12Message(ws)
        guard case let .data(frameData) = binaryMessage else {
            Issue.record("Expected binary frame message")
            return
        }
        #expect(RemoteVideoFramePacket.decode(frameData) == packet)

        // Remote input round-trip
        try await ws.send(.string(#"{"type":"input","event":{"kind":"click","x":0.25,"y":0.75}}"#))
        var received: RemoteInputEvent?
        for _ in 0..<60 {
            received = await eventBox.first()
            if received != nil { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let event = try #require(received)
        #expect(event.kind == .click)
        #expect(event.x == 0.25)
        #expect(event.y == 0.75)
        let ack = try await receivePhase12Message(ws)
        let ackJSON = phase12JSON(ack)
        #expect(ackJSON?["type"] as? String == "input_ack")
        #expect(ackJSON?["ok"] as? Bool == true)

        // Ping/pong
        try await ws.send(.string(#"{"type":"ping"}"#))
        let pong = try await receivePhase12Message(ws)
        #expect(phase12JSON(pong)?["type"] as? String == "pong")

        #expect(server.status().pairedClients >= 1)
    }

    @Test("RemoteDesktopSession streams JPEG frames from a capture source after pairing")
    func sessionStreamsFrames() async throws {
        let config = RemoteDesktopConfiguration(
            enabled: true,
            port: 0,
            remoteScale: 64,
            fps: 8,
            codec: .jpeg,
            requirePairing: true,
            allowRemoteInput: false
        )
        let pairing = RemotePairingCode(code: "654321")
        let session = RemoteDesktopSession(
            configuration: config,
            capturer: SyntheticScreenCapture(),
            pairingCode: pairing
        )
        let info = try await session.start()
        defer { session.stop() }
        #expect(info.port > 0)
        #expect(info.playerURLString.contains(":\(info.port)/"))

        let urlSession = URLSession(configuration: .ephemeral)
        let ws = urlSession.webSocketTask(with: URL(string: info.streamURLString)!)
        ws.resume()
        defer { ws.cancel(with: .normalClosure, reason: nil) }

        let hello = try await receivePhase12Message(ws)
        #expect(phase12JSON(hello)?["type"] as? String == "auth_required")
        try await ws.send(.string(#"{"type":"auth","code":"654321"}"#))

        var paired = false
        var frame: RemoteVideoFramePacket?
        for _ in 0..<12 {
            let message = try await receivePhase12Message(ws, timeout: 8)
            switch message {
            case let .string(text):
                if let json = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
                   json["type"] as? String == "paired" {
                    paired = true
                }
            case let .data(data):
                if let packet = RemoteVideoFramePacket.decode(data) {
                    frame = packet
                }
            @unknown default:
                break
            }
            if frame != nil { break }
        }
        #expect(paired)
        let packet = try #require(frame)
        #expect(packet.codec == .jpeg)
        #expect(packet.width >= 64 && packet.height >= 64)
        #expect(packet.isKeyframe)
        #expect(packet.payload.starts(with: [0xFF, 0xD8]))
        #expect(!packet.payload.isEmpty)
    }
}

private actor Phase12EventBox {
    private var events: [RemoteInputEvent] = []
    func record(_ event: RemoteInputEvent) { events.append(event) }
    func first() -> RemoteInputEvent? { events.first }
}

// MARK: - Movie Export

@Suite("SessionMovieExporter")
struct SessionMovieExporterTests {
    @Test("Instructions and replay cards include the goal and steps")
    func instructionsAndCards() throws {
        let transcript = phase12SampleTranscript()
        let instructions = SessionMovieExporter.instructionsText(for: transcript)
        #expect(instructions.contains("Export the quarterly report"))
        #expect(instructions.contains("click Export"))
        #expect(instructions.contains("press cmd+s"))
        #expect(instructions.contains("Report exported successfully"))

        let card = try #require(SessionMovieExporter.renderFrame(
            transcript: transcript,
            stepIndex: 0,
            progress: 0.5,
            size: CGSize(width: 320, height: 180)
        ))
        #expect(card.width == 320 && card.height == 180)
        let title = try #require(SessionMovieExporter.renderFrame(
            transcript: transcript,
            stepIndex: nil,
            progress: 0,
            size: CGSize(width: 320, height: 180)
        ))
        #expect(title.width == 320)
    }

    @Test("Exports a video-only .mov with embedded instructions metadata")
    func exportsVideoOnlyMovie() async throws {
        let directory = try phase12TempDirectory("movie-video")
        defer { try? FileManager.default.removeItem(at: directory) }
        let output = directory.appendingPathComponent("session.mov")
        let transcript = phase12SampleTranscript()
        let result = try await SessionMovieExporter.export(MovieExportRequest(
            transcript: transcript,
            outputURL: output,
            secondsPerStep: 0.4,
            titleDurationSeconds: 0.4,
            fps: 10,
            width: 320,
            height: 180
        ))
        #expect(FileManager.default.fileExists(atPath: output.path))
        #expect(result.videoFrameCount > 0)
        #expect(result.width == 320 && result.height == 180)
        #expect(result.durationSeconds >= 1.0 && result.durationSeconds <= 1.8)
        #expect(!result.hasAudioTrack)
        let fileSize = (try? FileManager.default.attributesOfItem(atPath: output.path)[.size] as? NSNumber)?.intValue ?? 0
        #expect(fileSize > 1_000)

        let asset = AVURLAsset(url: output)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        #expect(videoTracks.count == 1)
        let duration = try await asset.load(.duration).seconds
        #expect(duration >= 0.8)

        let metadata = try await asset.load(.metadata)
        var embeddedText = ""
        for item in metadata {
            if let value = try? await item.load(.stringValue) {
                embeddedText += value
            }
        }
        #expect(embeddedText.contains("Export the quarterly report"))
    }

    @Test("Exports a movie with an audio track muxed from a WAV narration")
    func exportsMovieWithAudio() async throws {
        let directory = try phase12TempDirectory("movie-audio")
        defer { try? FileManager.default.removeItem(at: directory) }
        let audioURL = directory.appendingPathComponent("narration.wav")
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 44_100,
            AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
        ]
        let audioFile = try AVAudioFile(forWriting: audioURL, settings: settings)
        let format = audioFile.processingFormat
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100)!
        buffer.frameLength = 44_100
        if let channels = buffer.floatChannelData {
            for channel in 0..<Int(format.channelCount) {
                for frame in 0..<Int(buffer.frameLength) {
                    channels[channel][frame] = Float(sin(Double(frame) * 0.05) * 0.1)
                }
            }
        }
        try audioFile.write(from: buffer)
        audioFile.close()

        let output = directory.appendingPathComponent("session-audio.mov")
        let result = try await SessionMovieExporter.export(MovieExportRequest(
            transcript: phase12SampleTranscript(sessionID: "phase12-audio"),
            outputURL: output,
            audioURL: audioURL,
            secondsPerStep: 0.4,
            titleDurationSeconds: 0.4,
            fps: 10,
            width: 320,
            height: 180
        ))
        #expect(result.hasAudioTrack)
        let asset = AVURLAsset(url: output)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        #expect(videoTracks.count == 1)
        #expect(audioTracks.count == 1)
    }
}

// MARK: - Speech Decision Model & Ollama Logprobs

private final class Phase12MockURLProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: ((URLRequest, Data) -> (Int, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let read = stream.read(&buffer, maxLength: buffer.count)
                if read > 0 { body.append(buffer, count: read) } else { break }
            }
        }
        let (status, payload) = Self.handler?(request, body) ?? (500, Data())
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: status,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: payload)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite("SpeechDecisionModel")
struct SpeechDecisionModelTests {
    @Test("Rules separate addressed commands from background chatter")
    func addressedVsBackground() {
        let wake = SpeechDecisionModel.evaluate("Zeus, open Safari")
        #expect(wake.isAddressedToMe)
        #expect(wake.kind == .addressed)
        #expect(wake.addressedConfidence >= 0.9)

        let imperative = SpeechDecisionModel.evaluate("click the save button")
        #expect(imperative.kind == .addressed)
        #expect(imperative.addressedConfidence >= 0.55)

        let chatter = SpeechDecisionModel.evaluate("I'll grab coffee after the meeting")
        #expect(!chatter.isAddressedToMe)
        #expect(chatter.kind == .background)
        #expect(chatter.addressedConfidence < 0.55)

        let question = SpeechDecisionModel.evaluate("What is the weather tomorrow")
        #expect(question.kind == .background)

        let pending = SpeechDecisionModel.evaluate("yes", hasPendingConfirmation: true)
        #expect(pending.kind == .addressed)
        #expect(pending.addressedConfidence >= 0.9)
    }

    @Test("Done and risky utterances are detected")
    func doneAndRisky() {
        let done = SpeechDecisionModel.evaluate("That's all, thanks.", isRunning: true)
        #expect(done.isDone)
        #expect(done.kind == .done)

        let notRunning = SpeechDecisionModel.evaluate("That's all, thanks.", isRunning: false)
        #expect(!notRunning.isDone)

        let explicitDone = SpeechDecisionModel.evaluate("Zeus, we are done", isRunning: false)
        #expect(explicitDone.isDone)

        let risky = SpeechDecisionModel.evaluate("Can you delete the old file?", isRunning: true)
        #expect(risky.isRisky)
        #expect(risky.matchedRiskTerms.contains("delete"))
        #expect(risky.kind == .risky)

        let plain = SpeechDecisionModel.evaluate("Zeus, scroll down")
        #expect(!plain.isRisky)
    }

    @Test("Combining with an Ollama probability flips uncertain background speech to addressed")
    func combiningWithProbability() {
        let rules = SpeechDecisionModel.evaluate("open the file")
        #expect(rules.addressedConfidence >= 0.3 && rules.addressedConfidence < 0.8)
        let combined = SpeechDecisionModel.combining(rules: rules, pAddressed: 0.92)
        #expect(combined.isAddressedToMe)
        #expect(combined.kind == .addressed)
        #expect(combined.source == "rules+ollama")
        let rejected = SpeechDecisionModel.combining(
            rules: SpeechDecisionModel.evaluate("I'll grab coffee after the meeting"),
            pAddressed: 0.1
        )
        #expect(!rejected.isAddressedToMe)
        #expect(rejected.kind == .background)
    }

    @Test("Ollama first-token logprobs parse into P(addressed)")
    func parseLogprobs() throws {
        let payload: [String: Any] = [
            "choices": [
                [
                    "message": ["role": "assistant", "content": "YES"],
                    "logprobs": [
                        "content": [
                            [
                                "token": "YES",
                                "logprob": log(0.8),
                                "top_logprobs": [
                                    ["token": "YES", "logprob": log(0.8)],
                                    ["token": "NO", "logprob": log(0.2)],
                                ],
                            ],
                        ],
                    ],
                ],
            ],
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)
        let probability = try #require(OllamaLogprobClassifier.parseYesProbability(from: data))
        #expect(abs(probability - 0.8) < 0.001)
        #expect(OllamaLogprobClassifier.parseYesProbability(from: Data("{}".utf8)) == nil)
    }

    @Test("Ollama classifier calls /chat/completions with logprobs and adjusts ambiguous decisions")
    func ollamaClassifierRoundTrip() async throws {
        let payload: [String: Any] = [
            "choices": [
                [
                    "message": ["role": "assistant", "content": "YES"],
                    "logprobs": [
                        "content": [
                            [
                                "token": "YES",
                                "logprob": log(0.9),
                                "top_logprobs": [
                                    ["token": "YES", "logprob": log(0.9)],
                                    ["token": "NO", "logprob": log(0.1)],
                                ],
                            ],
                        ],
                    ],
                ],
            ],
        ]
        let responseData = try JSONSerialization.data(withJSONObject: payload)
        Phase12MockURLProtocol.handler = { request, body in
            let requested = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
            if let json = requested {
                #expect(json["logprobs"] as? Bool == true)
                #expect(json["max_tokens"] as? Int == 1)
            }
            #expect(request.url?.path.hasSuffix("/chat/completions") == true)
            return (200, responseData)
        }
        defer { Phase12MockURLProtocol.handler = nil }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Phase12MockURLProtocol.self]
        let classifier = OllamaLogprobClassifier(
            baseURL: "http://127.0.0.1:11434/v1",
            model: "qwen3:4b-instruct",
            session: URLSession(configuration: config)
        )
        let decision = await classifier.classify("open the file", isRunning: false)
        #expect(decision.source == "rules+ollama")
        #expect(decision.isAddressedToMe)
        #expect(decision.kind == .addressed)
    }
}

// MARK: - SQLite History Backend

@Suite("SQLiteHistoryStore")
struct SQLiteHistoryStoreTests {
    @Test("SQLite mirrors transcripts, searches steps, and reindexes JSONL")
    func sqliteBackendEndToEnd() throws {
        let transcriptsDir = try phase12TempDirectory("sqlite-transcripts")
        let dbDir = try phase12TempDirectory("sqlite-db")
        defer {
            try? FileManager.default.removeItem(at: transcriptsDir)
            try? FileManager.default.removeItem(at: dbDir)
        }
        let transcript = phase12SampleTranscript(sessionID: "phase12-sqlite")
        try transcript.save(to: transcriptsDir, maxRetainedFiles: 30)
        let dbURL = dbDir.appendingPathComponent("history.sqlite3")

        let store = try SQLiteHistoryStore(url: dbURL)
        try store.upsert(transcript)
        #expect(store.count() == 1)
        #expect(store.recent(limit: 5).first?.goal == transcript.goal)
        #expect(store.search("export", limit: 5).count == 1)
        #expect(store.search("CMD+S", limit: 5).count == 1)
        #expect(store.search("nothing-matches-this", limit: 5).isEmpty)

        let restored = try store.transcript(sessionID: transcript.sessionID)
        #expect(restored.goal == transcript.goal)
        #expect(restored.provider == transcript.provider)
        #expect(restored.interactionMode == transcript.interactionMode)
        #expect(restored.reviewMode == transcript.reviewMode)
        #expect(restored.steps.count == 2)
        #expect(restored.steps[0].actionSummary == "click Export")
        #expect(restored.steps[0].logicalX == 420)
        #expect(restored.steps[1].actionSummary == "press cmd+s")

        #expect(throws: Error.self) {
            _ = try store.transcript(sessionID: "missing")
        }

        try store.deleteAll()
        #expect(store.count() == 0)
        let indexed = try store.reindex(from: transcriptsDir)
        #expect(indexed == 1)
        #expect(store.count() == 1)
        // Second reindex without force skips unchanged files
        let skipped = try store.reindex(from: transcriptsDir)
        #expect(skipped == 0)
        let forced = try store.reindex(from: transcriptsDir, force: true)
        #expect(forced == 1)
        store.close()

        let index = HistoryIndex(transcriptDirectory: transcriptsDir, backend: .sqlite, sqliteURL: dbURL)
        #expect(index.recent(limit: 5).count == 1)
        #expect(index.search("quarterly", limit: 5).count == 1)
        let indexedTranscript = try index.transcript(sessionID: "phase12-sqlite")
        #expect(indexedTranscript.steps.count == 2)

        let jsonlIndex = HistoryIndex(transcriptDirectory: transcriptsDir, backend: .jsonl)
        #expect(jsonlIndex.recent(limit: 5).count == 1)
    }
}

// MARK: - Custom Instructions, Budget, Back-pressure, Polish

@Suite("SessionBudgetAndPolish")
struct SessionBudgetAndPolishTests {
    @Test("Custom instructions are capped at 32 KiB on a UTF-8 boundary")
    func customInstructionsCap() throws {
        var config = ZeusConfig()
        #expect(config.resolvedCustomInstructions.isEmpty)
        config.customInstructions = "  Always answer in Romanian.  "
        #expect(config.resolvedCustomInstructions == "Always answer in Romanian.")

        config.customInstructions = String(repeating: "a", count: 40_000)
        #expect(config.resolvedCustomInstructions.utf8.count == 32_768)

        config.customInstructions = String(repeating: "é", count: 20_000)
        let resolved = config.resolvedCustomInstructions
        #expect(resolved.utf8.count <= 32_768)
        #expect(resolved.utf8.count == 32_768)
        let allAccented = resolved.allSatisfy { $0 == "é" }
        #expect(allAccented)

        // Legacy decode defaults and round-trip
        let legacy = try JSONDecoder().decode(ZeusConfig.self, from: Data("{}".utf8))
        #expect(legacy.customInstructions.isEmpty)
        #expect(legacy.historyBackend == .jsonl)
        #expect(legacy.remoteDesktop.enabled == false)
        #expect(legacy.remoteDesktop.remoteScale == 1280)
        #expect(legacy.cursorStyle == .blossom)
        #expect(legacy.decisionModelEnabled == false)
        #expect(legacy.costBudgetUSD == 0)
        #expect(legacy.decisionModelThreshold == 0.55)

        var custom = ZeusConfig()
        custom.customInstructions = "Prefer keyboard shortcuts"
        custom.historyBackend = .sqlite
        custom.remoteDesktop.enabled = true
        custom.remoteDesktop.remoteScale = 32
        custom.cursorStyle = .angled
        custom.decisionModelEnabled = true
        custom.decisionModelUseOllama = true
        custom.decisionModelOllamaModel = "qwen3:8b"
        custom.costBudgetUSD = 2.5
        let data = try JSONEncoder().encode(custom)
        let decoded = try JSONDecoder().decode(ZeusConfig.self, from: data)
        #expect(decoded.customInstructions == "Prefer keyboard shortcuts")
        #expect(decoded.historyBackend == .sqlite)
        #expect(decoded.remoteDesktop.enabled == true)
        #expect(decoded.remoteDesktop.remoteScale == 64)
        #expect(decoded.cursorStyle == .angled)
        #expect(decoded.decisionModelEnabled == true)
        #expect(decoded.decisionModelUseOllama == true)
        #expect(decoded.decisionModelOllamaModel == "qwen3:8b")
        #expect(decoded.costBudgetUSD == 2.5)
    }

    @Test("Custom instructions append to prompts and are capped")
    func promptInjection() {
        let plain = PlannerPrompt.systemPrompt(interactionMode: .act)
        #expect(PlannerPrompt.appendingCustomInstructions(plain, instructions: nil) == plain)
        #expect(PlannerPrompt.appendingCustomInstructions(plain, instructions: "   ") == plain)
        let withInstructions = PlannerPrompt.appendingCustomInstructions(plain, instructions: "Always use metric units")
        #expect(withInstructions.contains(plain))
        #expect(withInstructions.contains("Always use metric units"))
        let huge = PlannerPrompt.appendingCustomInstructions(plain, instructions: String(repeating: "x", count: 50_000))
        #expect(huge.contains(String(repeating: "x", count: 32_768)))
        #expect(!huge.contains(String(repeating: "x", count: 32_769)))
    }

    @Test("Step and cost budget warnings trigger at 80% and exhaust at 100%")
    func budgetSnapshots() {
        let stepBudget = SessionBudget(maxSteps: 10)
        #expect(stepBudget.snapshot(step: 5, inputTokens: 0, cachedTokens: 0, outputTokens: 0, provider: .ollama).level == .ok)
        let warning = stepBudget.snapshot(step: 8, inputTokens: 0, cachedTokens: 0, outputTokens: 0, provider: .ollama)
        #expect(warning.level == .warning)
        #expect(warning.message?.contains("8 of 10") == true)
        let exhausted = stepBudget.snapshot(step: 10, inputTokens: 0, cachedTokens: 0, outputTokens: 0, provider: .ollama)
        #expect(exhausted.level == .exhausted)
        #expect(exhausted.message?.contains("10 of 10") == true)

        let cost = SessionBudget.estimateCostUSD(provider: .openai, inputTokens: 1_000_000, cachedTokens: 0, outputTokens: 100_000)
        #expect(abs(cost - 3.5) < 0.0001)
        let cachedCost = SessionBudget.estimateCostUSD(provider: .openai, inputTokens: 1_000_000, cachedTokens: 1_000_000, outputTokens: 0)
        #expect(abs(cachedCost - 0.625) < 0.0001)
        #expect(SessionBudget.estimateCostUSD(provider: .ollama, inputTokens: 5_000_000, cachedTokens: 0, outputTokens: 5_000_000) == 0)

        let costBudget = SessionBudget(maxSteps: 50, maxCostUSD: 4.0)
        let costWarning = costBudget.snapshot(step: 1, inputTokens: 1_000_000, cachedTokens: 0, outputTokens: 100_000, provider: .openai)
        #expect(costWarning.level == .warning)
        #expect(costWarning.message?.contains("cost budget") == true)
        let costExhausted = SessionBudget(maxSteps: 50, maxCostUSD: 3.0).snapshot(
            step: 1, inputTokens: 1_000_000, cachedTokens: 0, outputTokens: 100_000, provider: .openai
        )
        #expect(costExhausted.level == .exhausted)
    }

    @Test("Video pump pacer detects falling behind and debounces notices")
    func videoPumpPacer() {
        var pacer = VideoPumpPacer(targetIntervalMs: 100, behindThreshold: 3, noticeCooldownFrames: 5)
        let onTime = pacer.record(elapsedMs: 50)
        #expect(!onTime)
        #expect(!pacer.isBehind)
        #expect(pacer.remainingDelayMs(elapsedMs: 30) == 70)
        #expect(pacer.remainingDelayMs(elapsedMs: 250) == 1)

        let behind1 = pacer.record(elapsedMs: 250)
        let behind2 = pacer.record(elapsedMs: 250)
        #expect(!behind1 && !behind2)
        let notice1 = pacer.record(elapsedMs: 250)
        #expect(pacer.isBehind)
        #expect(notice1)
        #expect(pacer.noticesEmitted == 1)
        // Still behind: debounced until cooldown elapses
        let d1 = pacer.record(elapsedMs: 250)
        let d2 = pacer.record(elapsedMs: 250)
        let d3 = pacer.record(elapsedMs: 250)
        let d4 = pacer.record(elapsedMs: 250)
        #expect(!d1 && !d2 && !d3 && !d4)
        let notice2 = pacer.record(elapsedMs: 250)
        #expect(notice2)
        #expect(pacer.noticesEmitted == 2)
        // Recover resets consecutive behind count
        let recovered = pacer.record(elapsedMs: 40)
        #expect(!recovered)
        #expect(!pacer.isBehind)
        #expect(pacer.behindFrames == 8)
    }

    @Test("Dock spring, cursor styles, onboarding media, and speed names are present")
    func polishEnums() {
        let start: CFTimeInterval = 100
        let spring = ZeusDockSpring(startTime: start, stiffness: 180, damping: 14)
        let initial = spring.sample(at: start)
        #expect(abs(initial.progress) < 0.001)
        #expect(abs(initial.offsetY - 26) < 0.01)
        #expect(abs(initial.scale - 0.72) < 0.01)
        #expect(!initial.isSettled)
        let overshoot = spring.sample(at: start + 0.275)
        #expect(overshoot.progress > 1.0)
        let settled = spring.sample(at: start + 3.0)
        #expect(abs(settled.progress - 1.0) < 0.02)
        #expect(settled.isSettled)
        #expect(DockArtworkState.allCases.count == 6)
        let allSymbols = DockArtworkState.allCases.allSatisfy { !$0.symbolName.isEmpty }
        #expect(allSymbols)
        #expect(DockArtworkState.flying.artworkScale > 1.0)
        #expect(DockArtworkState.landed.artworkScale < 1.0)

        #expect(ZeusCursorStyle.allCases.count == 3)
        #expect(Set(ZeusCursorStyle.allCases.map(\.displayName)).count == 3)

        #expect(OnboardingMediaStep.all.count == 4)
        #expect(OnboardingMediaStep.all.map(\.id) == [1, 2, 3, 4])
        #expect(Set(OnboardingMediaStep.all.map(\.videoResourceName)).count == 4)

        #expect(SpeedProfile.careful.displayName.hasPrefix("Deliberate"))
        #expect(SpeedProfile.balanced.displayName.hasPrefix("Balanced"))
        #expect(SpeedProfile.fastest.displayName.hasPrefix("Fast "))
    }

    @Test("MCP exposes zeus_remote, zeus_decide, and zeus_movie and evaluates decisions")
    func mcpToolsExposed() async throws {
        #expect(MCPServer.toolDefinitions.count == 22)
        let names = Set(MCPServer.toolDefinitions.compactMap { $0["name"] as? String })
        #expect(names.contains("zeus_remote"))
        #expect(names.contains("zeus_decide"))
        #expect(names.contains("zeus_movie"))

        let tempConfigDir = try phase12TempDirectory("mcp-config")
        defer { try? FileManager.default.removeItem(at: tempConfigDir) }
        let server = MCPServer(configStore: ConfigStore(configURL: tempConfigDir.appendingPathComponent("config.json")), historyStore: HistoryStore(directory: tempConfigDir))
        let call: [String: Any] = [
            "jsonrpc": "2.0",
            "id": 9,
            "method": "tools/call",
            "params": [
                "name": "zeus_decide",
                "arguments": ["transcript": "Zeus, delete the old export", "is_running": true],
            ],
        ]
        let line = String(data: try JSONSerialization.data(withJSONObject: call), encoding: .utf8)!
        let response = try #require(await server.handleLine(line))
        let rpc = try #require(JSONSerialization.jsonObject(with: Data(response.utf8)) as? [String: Any])
        let result = try #require(rpc["result"] as? [String: Any])
        let content = try #require(result["content"] as? [[String: Any]])
        let text = try #require(content.first?["text"] as? String)
        let payload: [String: Any] = try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        #expect(payload["kind"] as? String == "risky")
        #expect(payload["risky"] as? Bool == true)
        #expect(payload["addressed"] as? Bool == true)
    }
}
