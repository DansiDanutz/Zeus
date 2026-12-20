import Foundation
import simd
import Testing
@testable import ZeusBrain
@testable import ZeusCore
@testable import ZeusDesktop
@testable import ZeusVoice

@Suite("OsmoLeapfrogV23")
struct OsmoLeapfrogV23Tests {
    // MARK: - 1. DirectSiteRouter

    @Test("DirectSiteRouter matches known sites, searches, Spotify URIs, dot-domains, and rejects unsafe input")
    func directSiteRouter() {
        #expect(DirectSiteRouter.match("open GitHub") == .openURL(url: "https://github.com/"))
        #expect(DirectSiteRouter.match("open tradingview") == .openURL(url: "https://www.tradingview.com/"))
        #expect(DirectSiteRouter.match("open spotify") == .openURL(url: "spotify:home"))
        #expect(DirectSiteRouter.match("search YouTube for lofi") == .openURL(url: "https://www.youtube.com/results?search_query=lofi"))
        #expect(DirectSiteRouter.match("google swift concurrency") == .openURL(url: "https://www.google.com/search?q=swift%20concurrency"))
        #expect(DirectSiteRouter.match("open docs.swift.org") == .openURL(url: "https://docs.swift.org/"))

        // Rejects paths, credentials, schemes/colons, local files, and arbitrary sentences.
        #expect(DirectSiteRouter.resolveSiteName("/etc/passwd") == nil)
        #expect(DirectSiteRouter.resolveSiteName("user@example.com") == nil)
        #expect(DirectSiteRouter.resolveSiteName("file:///tmp/a.html") == nil)
        #expect(DirectSiteRouter.resolveSiteName("report.pdf") == nil)
        #expect(DirectSiteRouter.match("open the quarterly report pdf") == nil)
        #expect(DirectSiteRouter.match("open Calculator") == nil)
    }

    // MARK: - 2. glideScroll & openNotificationCenter parsing + SafetyGate

    @Test("glideScroll and openNotificationCenter parse in ActionParser and StreamCommandParser with low risk")
    func glideScrollAndNotificationCenter() throws {
        let glideParsed = try ActionParser.parse(
            toolCalls: [ToolCallPayload(name: "glide_scroll", argumentsJSON: #"{"direction":"up","speed":"fast"}"#)],
            assistantText: nil
        )
        #expect(glideParsed.actions == [.glideScroll(direction: "up", speed: "fast")])

        let ncParsed = try ActionParser.parse(
            toolCalls: [ToolCallPayload(name: "open_notification_center", argumentsJSON: "{}")],
            assistantText: nil
        )
        #expect(ncParsed.actions == [.openNotificationCenter])

        #expect(StreamCommandParser.parse(line: "glide down medium") == .glideScroll(direction: "down", speed: "medium"))
        #expect(StreamCommandParser.parse(line: "glide_scroll stop") == .glideScroll(direction: "down", speed: "stop"))
        #expect(StreamCommandParser.parse(line: "notifications") == .openNotificationCenter)
        #expect(StreamCommandParser.parse(line: "open_notification_center") == .openNotificationCenter)

        let ctx = WindowContextSnapshot()
        #expect(SafetyGate.classifyRisk(action: .glideScroll(direction: "down", speed: "slow"), context: ctx) == .low)
        #expect(SafetyGate.classifyRisk(action: .openNotificationCenter, context: ctx) == .low)
    }

    // MARK: - 3. OtherMicMonitor

    @Test("OtherMicMonitor excludes self and non-call Apple daemons while flagging active voice apps")
    func otherMicMonitorClassification() {
        #expect(OtherMicMonitor.isExternalRecordingApp(bundleID: "", ownBundleID: "dev.danslab.zeus") == false)
        #expect(OtherMicMonitor.isExternalRecordingApp(bundleID: "dev.danslab.zeus", ownBundleID: "dev.danslab.zeus") == false)
        #expect(OtherMicMonitor.isExternalRecordingApp(bundleID: "com.example.custom", ownBundleID: "com.example.custom") == false)
        #expect(OtherMicMonitor.isExternalRecordingApp(bundleID: "com.apple.siri.helper", ownBundleID: "dev.danslab.zeus") == false)
        #expect(OtherMicMonitor.isExternalRecordingApp(bundleID: "com.apple.WindowServer", ownBundleID: "dev.danslab.zeus") == false)

        #expect(OtherMicMonitor.isExternalRecordingApp(bundleID: "com.apple.FaceTime", ownBundleID: "dev.danslab.zeus") == true)
        #expect(OtherMicMonitor.isExternalRecordingApp(bundleID: "com.apple.VoiceMemos", ownBundleID: "dev.danslab.zeus") == true)
        #expect(OtherMicMonitor.isExternalRecordingApp(bundleID: "us.zoom.xos", ownBundleID: "dev.danslab.zeus") == true)
    }

    // MARK: - 4. AdaptiveRoomNoiseFloor

    @Test("AdaptiveRoomNoiseFloor learns ambient noise and scales start/continue thresholds")
    func adaptiveRoomNoiseFloor() {
        var tracker = AdaptiveRoomNoiseFloor()
        #expect(tracker.isLearned == false)
        #expect(tracker.effectiveStartThreshold(base: 0.01) == 0.01)

        // Feed 5 buckets of 50ms at RMS 0.02 (ambient fan hum).
        for _ in 0..<5 {
            tracker.observe(rms: 0.02, durationMs: 50)
        }
        #expect(tracker.isLearned == true)
        #expect(abs(tracker.floorRMS - 0.02) < 0.001)
        // Start threshold should be max(0.01, 3.0 * 0.02 = 0.06).
        #expect(abs(tracker.effectiveStartThreshold(base: 0.01) - 0.06) < 0.001)

        // Observe a loud speech peak of 0.50 over 50ms so peak * 0.10 = 0.05 > 1.8 * 0.02 = 0.036.
        tracker.observe(rms: 0.50, durationMs: 50)
        let cont = tracker.effectiveContinueThreshold(base: 0.01)
        #expect(cont > 0.049)
        #expect(cont <= 0.051)
        // Quiet floor still remembers 0.02.
        #expect(abs(tracker.floorRMS - 0.02) < 0.001)

        tracker.reset()
        #expect(tracker.isLearned == false)
        #expect(tracker.loudestPeak == 0)
    }

    // MARK: - 5. VoiceTurnAssembler dangling connector words

    @Test("VoiceTurnAssembler holds trailing hesitation and connector words as incomplete")
    func voiceTurnAssemblerDanglingWords() {
        for tail in ["then", "um", "uh", "so", "also", "called", "because"] {
            #expect(VoiceTurnAssembler.looksIncomplete("open safari \(tail)"), "Expected incomplete for tail '\(tail)'")
        }
        #expect(VoiceTurnAssembler.looksIncomplete("open Safari and go to GitHub") == false)
    }

    // MARK: - 6. ParakeetTranscriber framing & parsing

    @Test("ParakeetTranscriber packs little-endian binary frames and parses JSON response lines")
    func parakeetFramingAndParsing() {
        let samples: [Float] = [0.25, -0.5, 1.0]
        let packet = ParakeetTranscriber.packFrame(id: 42, samples: samples)
        #expect(packet.count == 8 + samples.count * 4)

        let idBytes = Array(packet[0..<4])
        let countBytes = Array(packet[4..<8])
        #expect(idBytes == [42, 0, 0, 0])
        #expect(countBytes == [3, 0, 0, 0])

        #expect(ParakeetTranscriber.parseResponseLine(#"{"ready":true}"#) == .ready)
        #expect(ParakeetTranscriber.parseResponseLine(#"{"id":42,"text":"open terminal"}"#) == .result(id: 42, text: "open terminal"))
        #expect(ParakeetTranscriber.parseResponseLine(#"{"id":42,"error":"oom"}"#) == .result(id: 42, text: nil))
        #expect(ParakeetTranscriber.parseResponseLine("not json") == .ignored)
    }

    // MARK: - 7. WindowGeometryContext

    @Test("WindowGeometryContext gates injection to spatial goals and formats bounds compactly")
    func windowGeometryContext() {
        #expect(WindowGeometryContext.shouldInjectWindowList(forGoal: "move the window on the left") == true)
        #expect(WindowGeometryContext.shouldInjectWindowList(forGoal: "what apps are open") == true)
        #expect(WindowGeometryContext.shouldInjectWindowList(forGoal: "click send") == false)

        let entries = [
            WindowGeometryEntry(
                appName: "Safari",
                bundleID: "com.apple.Safari",
                windowTitle: "Docs",
                bounds: CGRect(x: 10, y: 20, width: 1200, height: 800),
                pid: 101,
                windowID: 500
            ),
        ]
        let formatted = WindowGeometryContext.formatPromptLines(
            entries,
            screenBounds: CGRect(x: 0, y: 0, width: 1920, height: 1080)
        )
        #expect(formatted.contains("screen x:0 y:0 w:1920 h:1080"))
        #expect(formatted.contains("1. Safari [x:10 y:20 w:1200 h:800]"))
    }

    // MARK: - 8. GazeFit & GazeTracker

    @Test("GazeFit learns linear synthetic mapping, clusters fixations, and GazeTracker detects deictic goals")
    func gazeFitAndDeicticDetection() throws {
        // 3×3 grid of synthetic dots where feature[0] = x - 0.5, feature[1] = y - 0.5.
        var samples: [GazeFit.Sample] = []
        var dot = 0
        for row in [0.15, 0.5, 0.85] {
            for col in [0.15, 0.5, 0.85] {
                var feats = [Double](repeating: 0.0, count: GazeFit.minimumScales.count)
                feats[0] = (col - 0.5) * 0.2
                feats[1] = (row - 0.5) * 0.2
                samples.append(GazeFit.Sample(dot: dot, normalizedPoint: SIMD2<Double>(col, row), features: feats))
                dot += 1
            }
        }
        let fit = try #require(GazeFit.learn(samples: samples, aspectRatio: 16.0 / 9.0, displayID: 1))
        var query = [Double](repeating: 0.0, count: GazeFit.minimumScales.count)
        query[0] = (0.8 - 0.5) * 0.2
        query[1] = (0.2 - 0.5) * 0.2
        let pred = fit.predictNormalized(query)
        #expect(abs(pred.x - 0.8) < 0.08)
        #expect(abs(pred.y - 0.2) < 0.08)

        let points = [
            SIMD2<Double>(0.20, 0.30),
            SIMD2<Double>(0.21, 0.31),
            SIMD2<Double>(0.19, 0.29),
            SIMD2<Double>(0.90, 0.90), // outlier saccade
        ]
        let rest = try #require(GazeFit.fixationRest(points, radius: 0.08))
        #expect(abs(rest.x - 0.20) < 0.02)
        #expect(abs(rest.y - 0.30) < 0.02)

        #expect(GazeTracker.isDeicticGoal("click this") == true)
        #expect(GazeTracker.isDeicticGoal("what is that button") == true)
        #expect(GazeTracker.isDeicticGoal("open Finder") == false)
    }

    // MARK: - 9. WarmCodexAppServerPool

    @Test("WarmCodexAppServerPool builds locked-down args and text-only allowlist")
    func warmCodexAppServerPool() {
        let args = WarmCodexAppServerPool.appServerArguments()
        #expect(args.first == "app-server")
        #expect(args.contains("shell_tool"))
        #expect(args.contains("browser_use"))
        #expect(args.contains("web_search=\"disabled\""))

        #expect(WarmCodexAppServerPool.isAllowedItemType("agentMessage") == true)
        #expect(WarmCodexAppServerPool.isAllowedItemType("reasoning") == true)
        #expect(WarmCodexAppServerPool.isAllowedItemType("commandExecution") == false)
        #expect(WarmCodexAppServerPool.isAllowedItemType("mcpToolCall") == false)
    }

    // MARK: - 10. OpenAICompatibleClient.shouldOmitTemperature

    @Test("OpenAICompatibleClient omits temperature for Kimi and K3 models only")
    func shouldOmitTemperature() {
        #expect(OpenAICompatibleClient.shouldOmitTemperature(provider: .kimi, model: "moonshot-v1-8k") == true)
        #expect(OpenAICompatibleClient.shouldOmitTemperature(provider: .freellmapi, model: "kimi-subscription-k3-256k") == true)
        #expect(OpenAICompatibleClient.shouldOmitTemperature(provider: .openai, model: "custom-k3-preview") == true)
        #expect(OpenAICompatibleClient.shouldOmitTemperature(provider: .deepseek, model: "deepseek-flash") == false)
        #expect(OpenAICompatibleClient.shouldOmitTemperature(provider: .openai, model: "gpt-6-luna") == false)
    }

    // MARK: - 11. Early app launch & RelativeScrollMemory

    @Test("FastCommandRouter extracts early app launches and RelativeScrollMemory handles follow-ups with expiry")
    func earlyLaunchAndRelativeScroll() {
        let fakeExists: (String) -> Bool = { name in
            ["Safari", "Terminal"].contains(name)
        }
        #expect(FastCommandRouter.extractEarlyAppLaunch(fromPartialTranscript: "open Safari and search", appExists: fakeExists) == "Safari")
        #expect(FastCommandRouter.extractEarlyAppLaunch(fromPartialTranscript: "switch to Terminal then", appExists: fakeExists) == "Terminal")
        #expect(FastCommandRouter.extractEarlyAppLaunch(fromPartialTranscript: "open NonExistentApp", appExists: fakeExists) == nil)

        var memory = RelativeScrollMemory(windowSeconds: 15.0)
        memory.record(deltaX: 0, deltaY: -400, now: 100.0)
        #expect(memory.matchFollowUp("a little more", now: 105.0) == .scroll(target: nil, deltaX: 0, deltaY: -200))
        #expect(memory.matchFollowUp("again", now: 112.0) == .scroll(target: nil, deltaX: 0, deltaY: -400))
        #expect(memory.matchFollowUp("again", now: 130.0) == nil)
    }

    // MARK: - 12. ConcurrentTaskArbiter

    @Test("ConcurrentTaskArbiter caps lanes at 3, releases slots, and serializes input locks")
    func concurrentTaskArbiter() async throws {
        let arbiter = ConcurrentTaskArbiter(maxConcurrentLanes: 3)
        #expect(await arbiter.tryAcquireLane(id: "lane-1", targetApp: "Safari") == true)
        #expect(await arbiter.tryAcquireLane(id: "lane-2", targetApp: "Finder") == true)
        #expect(await arbiter.tryAcquireLane(id: "lane-3", targetApp: "Notes") == true)
        #expect(await arbiter.tryAcquireLane(id: "lane-4", targetApp: "Mail") == false)
        #expect(await arbiter.activeLaneCount == 3)

        await arbiter.releaseLane(id: "lane-2")
        #expect(await arbiter.activeLaneCount == 2)
        #expect(await arbiter.tryAcquireLane(id: "lane-4", targetApp: "Mail") == true)

        actor Counter {
            var active = 0
            var maxActive = 0
            func enter() {
                active += 1
                if active > maxActive { maxActive = active }
            }
            func leave() {
                active -= 1
            }
        }
        let counter = Counter()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for idx in 1...3 {
                let lane = "lane-\(idx == 2 ? 4 : idx)"
                group.addTask {
                    try await arbiter.withInputLock(laneID: lane) {
                        await counter.enter()
                        try? await Task.sleep(for: .milliseconds(15))
                        await counter.leave()
                    }
                }
            }
            try await group.waitForAll()
        }
        #expect(await counter.maxActive == 1)
    }

    // MARK: - 13. Backward-compatible JSON decoding

    @Test("Legacy ZeusConfig and WhisperStatus JSON decode cleanly with v2.3.0 defaults")
    func backwardCompatibleDecoding() throws {
        let legacyConfigJSON = """
        {
          "provider": "demo",
          "model": "demo-scripted"
        }
        """
        let cfg = try JSONDecoder().decode(ZeusConfig.self, from: Data(legacyConfigJSON.utf8))
        #expect(cfg.autoYieldMicToOtherApps == true)
        #expect(cfg.adaptiveNoiseFloorVAD == true)
        #expect(cfg.preferParakeetSTT == false)
        #expect(cfg.useWarmCLISessions == true)
        #expect(cfg.preferAXFirstOnDemandVision == false)
        #expect(cfg.escalateModelOnStuck == true)
        #expect(cfg.gazeTrackingEnabled == false)
        #expect(cfg.allowConcurrentLanes == true)

        let legacyWhisperJSON = """
        {
          "cliPath": null,
          "modelPaths": [],
          "appleSpeechAvailable": true
        }
        """
        let whisper = try JSONDecoder().decode(WhisperStatus.self, from: Data(legacyWhisperJSON.utf8))
        #expect(whisper.appleSpeechAvailable == true)
        #expect(whisper.parakeetAvailable == false)
        #expect(whisper.isReady == true)
    }
}
