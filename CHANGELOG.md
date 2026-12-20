# Changelog

All notable changes to Zeus are documented in this file.

## [2.5.6] — Full Voice Pipeline, HUD Window Clipping & Live Session Audit Fixes
- **P0 VPIO 4-Channel Silence Fix (`Sources/ZeusVoice/AudioRecorder.swift`, `ParakeetTranscriber.swift`, `LiveSpeechRecognizer.swift`)**: Added `PCMResampler.sanitizedChannelMap` to explicitly map channel `0` whenever `AVAudioConverter` defaults to `[-1]` (silence) on macOS VoiceProcessingIO 4-channel `DiscreteInOrder` input layouts — previously 100% of live PCM16 audio sent to Gemini Live/OpenAI Realtime and continuous VAD WAV recordings was silently zeroed (`maxAbs=0` → fixed `10,546`). Also routed mono channel `0` buffers into `LiveSpeechRecognizer`, upgraded `AudioHardwareProbeResult` with `resampledPeakInt16` (failing closed if non-silent input resamples to zero), and wired `resampled_peak_int16` into `audio_hw_vpio_capture`.
- **P0 Mic Auto-Yield Fix (`Sources/ZeusVoice/OtherMicMonitor.swift`, `Sources/ZeusUI/AppController.swift`)**: Excluded non-call background audio helpers/virtual taps (`system-audio`, `audio-spectrum`, `audiotap`, `blackhole`, `soundflower`, `loopback`, `backgroundmusic`, `krisp.audio`, `coreaudiod`) via `ignoredSystemAudioTokens`, added `activeExternalRecordingBundleIDs()`, and diffed against baseline active apps at voice start so pre-existing audio daemons (such as ChatGPT's `com.openai.codex.system-audio-spectrum`) no longer kill Live Voice 2 seconds after activation.
- **P0 HUD Window Clipping & Collapsed Sheet Fix (`Sources/ZeusUI/CommandBarView.swift`, `OverlayWindowController.swift`)**: Fixed `CommandBarView`'s clipped `52pt` floating pill and `0pt` collapsed `ScrollView` reply card by adding `measuredReplyTextHeight(_:width:)` (plain wrapped `Text` when `<= 150pt`, fixed `150pt` `ScrollView` when longer), explicit heights on history/step `ScrollView`s, top-anchored `.fixedSize(horizontal: false, vertical: true)` layout with `GeometryReader` `onMeasuredContentHeight` feedback, removed the static `NSVisualEffectView.maskImage` (keeping `layer?.cornerRadius`), raised `maxHUDHeight` to `520pt`, switched `isProgrammaticResize` to a re-entrant `programmaticResizeDepth` counter, and called `panel.invalidateShadow()` on frame updates.
- **P1 Gemini Live Model Normalization & Voice Stop Sync (`Sources/ZeusBrain/LiveMultimodalSession.swift`, `AppController.swift`, `SkydiveEvalHarness.swift`)**: Added `GeminiLiveMultimodalClient.resolvedLiveModel(for:)` so non-live configured models (like `gemini-2.5-flash`) map cleanly to `gemini-4-live` instead of failing with WebSocket close code `1008`; invoked `onHangup?()` after voice `"stop"` stops the coordinator so `AppController` cleanly exits `isLiveVoiceMode`; added `liveMultimodalBackendReady` / `liveMultimodalBackendName` to `smokeSummarySnapshot()`.
- **P1 Multilingual Whisper & `zeus doctor` Keychain Check (`Sources/ZeusVoice/VoiceTranscriber.swift`, `Sources/ZeusCLI/main.swift`)**: Added `whisperLanguageCode(forModelPath:)` so multilingual Whisper models auto-detect language (`-l auto`) instead of forcing `-l en`, and enabled non-interactive Keychain lookup (`allowKeychain: true, allowInteractiveUI: false`) in `zeus doctor` so installed API keys are reported accurately.
- **Tests (`Tests/ZeusCoreTests/VoiceAndWindowAuditV256Tests.swift`)**: Added 6 regression tests covering 4-channel `DiscreteInOrder` `PCMResampler`, `OtherMicMonitor` helper exclusions, `resolvedLiveModel`, `whisperLanguageCode`, `CommandBarView` reply height & live `NSHostingView` expansion, and coordinator voice `"stop"` `onHangup`.

## [2.5.5] — Visible Live Voice Text Reply Card, Turn Accumulation & Spoken PCM16 Audio Probe
- **Visible Streaming Text Reply Card (`Sources/ZeusUI/AppController.swift`, `CommandBarView.swift`)**: Added `@Published liveReplyText`, expanded `hasExpandedSheet` automatically when Zeus answers in Silent-Act mode (`voiceSpeakBackEnabled == false`) or over Live Duplex, and rendered a scrollable, selectable Cyan-glass reply card right beneath the floating pill with Copy and Dismiss buttons (plus `Listening · Live…` status hint). Previously `onCaption` / `speakUpdate` wrote only to `lastSpokenText`, which no SwiftUI view displayed.
- **Streaming Fragment Accumulation & Turn Sealing (`LiveMultimodalSession.swift`, `AppController.swift`)**: Added `.turnComplete` to `LiveMultimodalEvent` (parsed from Gemini Live `serverContent.turnComplete` and OpenAI Realtime `response.done`), added `AppController.mergeStreamingText` so incremental transcription fragments accumulate with clean spacing/dedup instead of overwriting each other, sealed turns cleanly into `ConversationTurn` history (user + assistant), and restricted `onBargeIn()` on `inputTranscript` to active speak-back or running tools.
- **Mid-Session Disconnect Fallback (`LiveMultimodalSession.swift`, `AppController.swift`)**: Added `onDisconnect` callback to `LiveMultimodalCoordinator` wired with a monotonic `liveSocketGeneration` guard so unexpected WebSocket drops stop PCM streaming cleanly and fall back immediately to local continuous VAD (Parakeet/Whisper + DeepSeek).
- **Real Spoken PCM16 Audio-In Eval Probe (`SkydiveEvalHarness.swift`)**: Added `live_duplex_audio` alongside `live_duplex_socket` under `zeus eval --live-duplex` (synthesizes 16 kHz mono PCM16 `"What is two plus two?"` + 800 ms silence, streams in 100 ms chunks over `sendAudioPCM16`, verifies `heard` + `reply`). Verified live `6/6 PASS` against `gemini-live:gemini-4-live` (`heard="What is 2 + 2?"`, `reply="Adding two and two gives you a total of four."`).
- **Tests (`Tests/ZeusCoreTests/LiveVoiceTextReplyV255Tests.swift`)**: Added 4 regression tests covering `turnComplete` parsing, streaming text merge/dedup/reset, `AppController` live reply sheet expansion/sealing/dismissal, and coordinator `onTurnComplete`/`onDisconnect` callbacks.

## [2.5.4] — GPU-Composited Conic Screen-Edge Aura & Idle/Paused CPU Fix
- **Root Cause (`sample` on `v2.5.3`)**: Running `Zeus.app` burned `97.6–98.7%` CPU while `Paused` (921/1,049 main-thread samples inside `CoreGraphics` `argb32_shade_conic_RGB` + `atan2f`), caused by 30 fps SwiftUI `TimelineView` + `AngularGradient` + `.blur(radius: 12)` borders forcing full-screen CPU software rasterization, compounded by `ZeusBuddyModel`'s 60 fps timer staying active in `.waiting`/`Paused` state.
- **GPU-Composited Conic Borders (`Sources/ZeusUI/ConicBorderGlowView.swift`, `ReticleOverlayView.swift`, `CommandBarView.swift`)**: Replaced both CPU `AngularGradient` + `TimelineView` sites (and the full-screen `.blur` passes) with a reusable `CAGradientLayer(type: .conic)` + `CAShapeLayer` mask view (`layerContentsRedrawPolicy = .never`), rotated on CoreAnimation/GPU via `CABasicAnimation("transform.rotation.z")`, paused automatically when occluded or paused, with `0.05`-step mic-level quantization to avoid silent-room geometry churn.
- **Paused / Ambient CPU Fixes (`CommandBarView.swift`, `ZeusFlight.swift`)**: Dropped `BlossomMTKView` to its idle `12 fps` cadence while `pillMode == .acting && controller.isPaused`, stopped `ZeusBuddyModel`'s timer in `.waiting` (unless flying or rippling) and under Reduce Motion, and lowered ambient bobbing from `60 fps` to `20 fps` while preserving `60 fps` flight/ripple curves.
- **Tests (`Tests/ZeusCoreTests/IdleCPUGuardV254Tests.swift`)**: Added regression coverage for `ConicBorderGlowPolicy`, GPU `CAGradientLayer(type: .conic)` animation toggling, and `ZeusBuddyModel` `.waiting` timer stop.

## [2.5.3] — Decision 2 Multi-Step Act Continuation & Gemini Live Handshake Fix
- **Decision 2 Multi-Step Act Continuation (`Sources/ZeusBrain/AgentSession.swift`)**: Split Decision 2 telemetry (`usedDecision2FastJudge`) from single-step early termination (`isContextualFastPath`), so Decision 2 `.act` steps no longer abort multi-step tasks (e.g. `Calculator 7 + 5 = 12`) after a single mid-task click. Early termination remains active only for `.guide` mode annotations (or explicit `step_complete` `.done` actions). Also passed compact recent history (`history.suffix(6)`) to `judgeStep` and appended resolved non-sensitive control labels (e.g. `Step 3: click #12 [5]`) to step history.
- **Gemini Live `BidiGenerateContent` Native-Audio Setup & Close-Reason Reporting (`Sources/ZeusBrain/LiveMultimodalSession.swift`)**:
  - Updated `buildSetupPayload` to always request `"responseModalities": ["AUDIO"]` with `"outputAudioTranscription": [:]` even when `speakAudio == false` (Google's native-audio Live models reject `["TEXT"]` and drop the WebSocket immediately; `LiveMultimodalCoordinator` already ignores audio chunks when `voiceSpeakBackEnabled` is false).
  - Parsed `serverContent.outputTranscription.text` into `.outputText` events inside `parseServerMessage`.
  - Added `formatCloseReason(code:reasonData:fallbackError:)` and wired it into both `GeminiLiveMultimodalClient.receiveLoop` and `OpenAIRealtimeMultimodalClient.receiveLoop` so server close codes and UTF-8 close reasons are never swallowed by `"Socket is not connected"`.
- **Tests (`Tests/ZeusCoreTests/LiveAndMultiStepV253Tests.swift`)**: Added regression tests covering multi-step Decision 2 `.act` execution + history propagation, silent-mode Gemini Live setup payload (`["AUDIO"]` + `outputAudioTranscription`), `outputTranscription` parsing, and WebSocket close-code/reason formatting.

## [2.5.2] — 4-Auditor Blind Panel Closure & Live Duplex Eval Probe
- **Local-Only Decision 2 Privacy Guard (`AgentSession.swift`, `AppController.swift`, `MCPServer.swift`, `Sources/ZeusCLI/main.swift`)**: Enforced `!config.provider.isLocalOnly && config.provider != .demo` across all 4 Gemini Decision 2 initialization/call sites so `ollama`, `lmstudio`, and `demo` configs never invoke `/v1beta/decisions` even if `decision2Enabled` is toggled on and a Google key exists.
- **Decision 2 Guide-Mode Annotations (`AgentSession.swift`)**: Mapped `el_<id>` verdicts to visual `.callout` annotations in `.guide` mode instead of mutating `.click` (eliminating false dry-run previews/refusal increments), and escalated non-element mutating verdicts to the Guide planner.
- **Fast-Path `cmd+v` / Secure-Field Safety (`SafetyGate.swift`, `AgentSession.swift`)**: Classified `cmd+v` while a secure text field is focused as `.destructive` and fetched live window context on fast-path `.typeText`, `.paste`, and `cmd+v`/`cmd+backspace`/`cmd+delete` hotkeys (keeping non-text fast commands at 0 ms AX overhead).
- **Benchmark, Prompt & Smoke Integrity (`SpeedBenchmark.swift`, `LiveMultimodalSession.swift`, `AppController.swift`)**: Reported requested `trials` vs `effectiveTrials` cleanly in `FastPathBenchSummary`, counted missing PTT traces as `emptyOrErrorCount` instead of silent `0`, tightened `"scroll down"` transcript matching to require `deltaY < 0`, parameterized `compactLivePrompt(interactionMode:maxVideoFPS:)` (`2 fps` Gemini / `1 fps` OpenAI), and refreshed `HelperAgentManager.status()` inside `AppController.refreshReadiness()` so `--smoke-test` reports the real `helperVersion`.
- **Live Duplex Eval Probe (`SkydiveEvalHarness.swift`)**: Added `zeus eval --live-duplex` probing Gemini Live / OpenAI Realtime WebSocket connect, frame/text send, tool-call/text response, and bounded 15s disconnect cleanup.
- **Docs Accuracy (`README.md`, `NOTICES.md`, `docs/COMPETITIVE_MATRIX.md`)**: Recorded the `v2.5.1` 4-auditor blind re-score (`79.1` overall, 4/4 unanimous #1), softened `"Unified parity"` / `"strictly on-device"` wording to match actual cloud/local behavior, fixed Freefall/DeskDive/Skydive metadata, and added `AuditClosureV252Tests`.

## [2.5.1] — Fix P0 Gemini Decision 2 `noul` Polarity Inversion Caught in Live E2E
- **P0 Fix (`Sources/ZeusBrain/GeminiDecision2Client.swift`)**: Updated `parseNoul` to read Google `/v1beta/decisions`'s official `"noul"` probability field first (retaining `"probability"`/`"value"` compatibility) and removed the inverted fallback to `"confidence"`. Previously, a confident `"NO"` (`{"type": "noul", "noul": 0.01, "confidence": 0.99}`) was parsed as `0.99` ("YES"), inverting `prompt_injection_detected`, `is_destructive_or_external`, `prev_step_succeeded`, and `is_risky_request` and blocking live desktop tasks (caught only by running real live E2E tests against notarized `v2.5.0`). Confidence-only `noul` payloads now fail closed with `Decision2Error.unavailable`.
- **Eval Prompt Clarity (`Sources/ZeusBrain/SkydiveEvalHarness.swift`)**: Fixed `"Point out the top and the button on this chart"` typo to `"Point out ONLY the highest peak and the lowest bottom on this chart"` while keeping uniform `2.0` wicks, `35.0` grid-unit tolerance, and `<= 4` max annotations unchanged.
- **Tests (`Tests/ZeusCoreTests/HoverParityV21Tests.swift`)**: Added regression coverage for official `noul` + `confidence` payloads on both `judgeStep` and `classifySpeech`, plus rejecting confidence-only `noul` responses.

## [2.5.0] — 4-Auditor Hardening: Live Safety/Cancel Parity, Parakeet Readiness/Timeouts, Warm Transport & Honest Benchmarks
- **Live Multimodal Safety, Cancellation & Privacy (`Sources/ZeusBrain/LiveMultimodalSession.swift`, `Sources/ZeusUI/AppController.swift`)**:
  - Switched live `executeLiveToolCall` AX capture to `AccessibilityInspector.privacyFilteredSnapshot(...)` honoring blackout apps and incognito shield.
  - Added tracked `activeToolTask` cancellation on `.toolCancelled` / `barge-in` (releasing held inputs immediately), interactive `.confirm` via `onConfirmationRequest`, `AXCloseButton` hit-test guard, live pre-type/paste secure-field recheck, mid-batch `FrameLumaFingerprint` mutation abort (`> 0.15`), `ConcurrentTaskArbiter` input locking, `AuditLogger` recording, real `.hangup`/`.glideScroll` callbacks, and JSON-serialized `ok: false` responses on errors/cancellations (never false `ok: true`).
  - Raised motion-gated live caps to `2.0 fps` (Gemini Live) and `1.0 fps` with 3-frame retention (OpenAI Realtime).
  - Added `AppController.resolveLiveMultimodalProvider` preventing local-only (`ollama`, `lmStudio`, `demo`) configs from silently opening cloud Gemini/OpenAI live sockets; started `liveScreenStream` before `coordinator.start()`; enforced `ConcurrentTaskArbiter.tryAcquireLane` admission; added cancellable `requestLiveConfirmation`.
- **Warm HTTP/2 Transport & Streaming Warm Claude CLI (`Sources/ZeusBrain/ProviderClient.swift`, `Sources/ZeusBrain/CLISubscriptionClient.swift`)**:
  - Wired `ProviderFactory.buildSingleClient`, `makeClient`, and `buildEscalatedClient` to use `WarmHTTPTransport.shared` (fixing silently bypassed HTTP/2 prewarming).
  - Wired lock-protected incremental `StreamCommandDecoder` into `WarmClaudeSessionPool.shared.runTurn`'s `onDelta` callback so Claude CLI actions stream mid-turn without duplicate completion emission.
- **Parakeet MLX Readiness/Timeouts & SafetyGate Harmony (`Sources/ZeusVoice/ParakeetTranscriber.swift`, `Sources/ZeusVoice/VoiceTranscriber.swift`, `Sources/ZeusCore/DirectSiteRouter.swift`, `Sources/ZeusCore/SafetyGate.swift`)**:
  - Added `waitUntilReady`, `warmUp`, deferred `prewakeGPU`, per-request timeout + wedged-worker teardown/recovery, serial stdin writes, EOF handler cleanup, and removed hardcoded developer script path lookup (keeping `preferParakeetSTT` default `false`).
  - Added `VoiceTranscriber.transcribeWithOutcome` returning text and `TranscriptionEngine` metadata with clean Whisper fallback.
  - Harmonized `DirectSiteRouter` ASCII-only percent encoding with `SafetyGate` so safe `spotify:home` and `spotify:search:<safe>` classify `.elevated` while arbitrary/injected schemes remain `.destructive`; added diacritic-insensitive ES/FR/DE/RO destructive UI labels.
- **Honest Benchmarks & Stricter Eval Harness (`Sources/ZeusBrain/AgentSession.swift`, `Sources/ZeusBrain/SpeedBenchmark.swift`, `Sources/ZeusBrain/SkydiveEvalHarness.swift`)**:
  - Started fast-path timing before `FastCommandRouter.match` and stopped subtracting `dispatchMs`; serialized background AX press/type through `runLockedInput`.
  - Replaced `fpB = fpA` luma self-diff with `makePerturbedFingerprint` + separate `lumaFingerprintExtractMs`; moved AX/OCR microbench to 5 samples (p50/p95); separated `warmStreamCachedMs` from `warmStreamCaptureMs`; removed unused `preDriver` tautology and added `methodologyNote: "synthetic_guard_probe_mock_planner"`; stopped silent Whisper fallback substitution (`emptyOrErrorCount`, `transcriptMatchRate`, `effectiveTrials`) and added real Swift `parakeetE2EMs` benchmarking.
  - Tightened `steering_cancel_latency` gate from `5000 ms` to `250 ms`, added `executionMode: "offline_mock_deterministic"`, uniform `2.0` candlestick wicks, `35.0` grid-unit chart tolerance, and `scoreChartAnnotations` rejecting `> 4` spurious marks.
- **CI & Docs**: Added `scripts/zeus_parakeet_worker.py` to `.github/workflows/ci.yml` `py_compile`, caught up `CHANGELOG.md` / `README.md`, logged Phase P12 raw v2.5.0 numbers in `docs/SPEED_SCOREBOARD.md`, and replaced `docs/COMPETITIVE_MATRIX.md` with the 4-auditor 6-product comparison.
- **Tests**: Added `LiveHardeningV25Tests`, `VoiceAndSafetyV25Tests`, `AppControllerV25Tests`, and `BenchmarkIntegrityV25Tests`; fixed `ZeroGapV24Tests` version assertion to compare against `zeusVersion` (**444 tests in 74 suites passing**).

## [2.4.0] — Zero-Gap Flagship Edition (#12)
- Added 3-lane `ConcurrentTaskArbiter`, warm Codex app-server & Claude stream-json CLI pools, Keychain `LAContext(interactionNotAllowed: true)` non-blocking cache, and portable Parakeet MLX path lookup.
- Verified Apple Notarized Developer ID release (`v2.4.0`), 407 tests across 70 test types (69 explicit `@Suite` declarations).

## [2.3.0] — OsmoDive Leapfrog Edition (#12)
- Added opt-in local `ParakeetTranscriber` (`Parakeet-TDT-0.6B-v2` 8-bit MLX worker), `OtherMicMonitor` mic auto-yield, `AdaptiveRoomNoiseFloor` VAD, `DirectSiteRouter`, and 9-dot `GazeTracker` / `GazeFit` calibration.

## [2.2.0] — Motion-Gated Live Video, Zero-Key Smart Readiness, 1-Click Shortcut Borrow & Audit Pruning
- **Motion-gated live multimodal video (`Sources/ZeusBrain/LiveMultimodalSession.swift`)**:
  - Added `VideoMotionGate` skipping static frames (sending only motion deltas `>= 0.015` MAD plus a 10s heartbeat) with `videoPumpStats()` reporting `sent`, `skipped`, and `savingsPercent`.
  - Forwarded `incognitoShieldEnabled` through both `videoPumpTask` and `executeLiveToolCall` captures.
- **Zero-key smart readiness & 1-click shortcut borrow (`Sources/ZeusUI/AppController.swift`, `Sources/ZeusUI/SettingsView.swift`, `Sources/ZeusCore/Models.swift`, `Sources/ZeusCLI/main.swift`)**:
  - Added `ZeroKeyBackendSuggestion`, `selectZeroKeyBackend(...)` (`FreeLLMAPI` → `Claude Code CLI` → `Codex CLI` → `Ollama VL`), `switchToReadyFallbackBackend()`, and `ReadinessReport.readyFallbackBackend`.
  - Surfaced 1-click **"Use \<backend\>"** in the Control Center header and Models pane when the primary key is missing, plus 1-click **"Borrow Conflicting Shortcuts"** in **General & Speed**.
- **Bounded `audit.jsonl` rotation & pruning (`Sources/ZeusCore/ConfigStore.swift`, `Sources/ZeusCLI/main.swift`)**:
  - Tightened `AuditLogger` rotation threshold from `5 MB` to `1 MB` and added `prune(keepLast:)` (`0600` atomic write).
  - Added `zeus audit --prune [--keep N] [--json]`.
- **Tests**: Added `Tests/ZeusCoreTests/SkydiveV22Tests.swift`.

## [2.1.2] — Fix Mixed-Filter Blackout Leak, Honest Fish Agent Label, Live Voice Decision 2 & MCP Parity (#9)
- **Privacy fix — mixed capture filter blackout-app window leak (`Sources/ZeusDesktop/ScreenCapture.swift`, closes #9)**:
  - Added `ScreenCaptureUtilities.shouldExcludeWindow(...)` and `currentExcludedWindowIDs(blackoutBundleIDs:incognitoShieldEnabled:ownPID:)` scanning Zeus's own windows, all `privacyBlackoutBundleIDs` app windows, vault windows, and (when enabled) private browser windows.
  - Switched `LiveScreenStream` from tracking only privacy-marker windows to tracking the full `activeExcludedWindowIDs` set plus `blackoutBundleIDs` changes, preventing newly opened blackout-app windows from leaking while an incognito/vault window is active.
  - Fixed `waitForSettledFrame` fallback to forward `incognitoShieldEnabled`.
- **Honest Fish Private Agent label (`Sources/ZeusCore/Models.swift`, `Sources/ZeusUI/AppController.swift`, `Sources/ZeusUI/SettingsView.swift`, #9)**:
  - Renamed `VoiceEngineKind.fishLive3Agent` display label from `"Fish Audio Live 3 Agent (Full-Duplex)"` to `"Fish Audio Private Agent (Verified + Realtime WS)"` and badge to `"Fish Agent"`, accurately matching its verified private Live 3 agent setup + Fish Realtime WebSocket transport (persisted `rawValue` unchanged).
- **Dead code cleanup (`Sources/ZeusBrain/SkydiveEvalHarness.swift`, #9)**: Removed leftover `peakBox` / `_ = peakBox` in `runSpeakerToMicAcousticEval`.
- **Live voice `decision2ForVoiceIntent` wiring (`Sources/ZeusUI/AppController.swift`)**: Wired Gemini Decision 2 speech classification ahead of Ollama logprob fallback for ambiguous live-voice utterances when `decision2Enabled && decision2ForVoiceIntent` is set, refreshing `decision2SpentTodayUSD` and honoring `decisionUtteranceEpoch`.
- **MCP v2.1 parity (`Sources/ZeusMCP/MCPServer.swift`)**: Added `zeus_memory` `action: "suggestions"` (2×+ workflow distillation) and `zeus_decide` `use_decision2` (with `allowKeychain: false` hygiene and graceful fallback).
- **Test audit-log isolation (`Tests/ZeusCoreTests/SkydivePhase7Tests.swift`, `SkydivePhase8Tests.swift`, `SkydivePhase10Tests.swift`)**: Passed temp `auditLogger:` paths so offline tests never pollute `~/Library/Application Support/Zeus/audit.jsonl`.
- **Tests**: Added regression coverage in `HoverParityV21Tests.swift` and `MCPProtocolTests.swift`.

## [2.1.1] — Control Center v2.1 UI, Helper Auto-Upgrade, Updater Asset Fix & Docs
- **Auto-updater asset contract & release packager (`Sources/ZeusCore/ZeusUpdater.swift`, `scripts/package-release.sh`, `Makefile`)**:
  - Updated `ZeusUpdater.checkForUpdate` to match `-macos-arm64.zip` case-insensitively while keeping exact `<zip>.sha256` sidecar matching.
  - Added `scripts/package-release.sh` (and `make package`) emitting verified `build/Zeus-<version>-macos-arm64.zip` + `.sha256` sidecar after `codesign`/`spctl` checks.
- **Stale `ZeusHelper` auto-upgrade (`Sources/ZeusDesktop/HelperAgentManager.swift`, `scripts/build-app.sh`)**:
  - Added `shouldUpgradeHelper`, `isVersionStale`, upgrade notice in `summaryText`, and `restartHelper(...)`, automatically re-registering/kickstarting stale helpers during `syncShortcuts(...)` and reloading `com.danslab.zeus.agent` after install in `scripts/build-app.sh`.
- **Control Center v2.1 UI (`Sources/ZeusUI/AppController.swift`, `Sources/ZeusUI/SettingsView.swift`)**:
  - Added **Upgrade Helper** action in **General & Speed** when the running XPC helper lags the app version.
  - Added **Fish Audio Live 3** private agent ID, **Setup Private Agent**, **Load Voices** catalog picker, and readiness pill in **Voice & Audio**.
  - Added **Google Gemini Decision 2** card (fast-judge toggle, voice-intent toggle, UTC daily spend cap slider, live spend status, inline Keychain key controls) in **Models & Fallbacks**.
  - Added **Live Incognito & Private Browser Shield** toggle in **Safety & Shield**.
  - Added **Suggested Workflows (2×+ Repeated Successes)** promotion card in **Memory & Workflows**.
  - Expanded `--smoke-test` JSON with v2.1 flags (`incognitoShieldEnabled`, `decision2Enabled`, `decision2DailyBudgetUSD`, `decision2ForVoiceIntent`, `fishAgentConfigured`, `pendingWorkflowSuggestionCount`, `helperVersion`).
- **Docs (`README.md`)**: Updated to Zeus v2.1.1, corrected 19 → 22 MCP tools (listing `zeus_remote`, `zeus_decide`, `zeus_movie`), and documented `fish-status`/`fish-setup`, `decide --decision2`, `memory suggestions`, and `make package`.
- **Tests**: Added regression coverage across `OverlayIPCAndUpdaterTests.swift`, `HelperAgentTests.swift`, and `HoverParityV21Tests.swift`.

## [2.1.0] — Fish Audio Live 3, Gemini Decision 2, Live Incognito Shield & Autonomous Eval
- **Fish Audio Live 3 private agent & voice library (`Sources/ZeusVoice/FishAgentClient.swift`, `FishRealtimeClient.swift`, `VoiceSpeaker.swift`, `AppController.swift`, `Sources/ZeusCLI/main.swift`)**:
  - Added `FishAgentClient` with private `live3` agent setup (`public_enabled: false`, `record_audio: false`, `response_wait_ms: 450`, `speculative_response: true`, `interruptible: true`), pinned LiveKit/Fish transport URLs, owned clone + official author voice library, and `FishVoiceSelector`.
  - Wired `VoiceEngineKind.fishLive3Agent` into `AppController.startLiveVoiceMode()` (`verifyAgent`/`setupPrivateAgent` → `createSession` → `FishRealtimeClient` honoring Silent-Act `createResponse: config.voiceSpeakBackEnabled`, with automatic fallback to local VAD).
  - Added `zeus voice [fish-status|fish-voices|fish-setup] [--voice <id>] [--json]`.
- **Google Gemini Decision 2 fast judge & shared persistent daily budget (`Sources/ZeusBrain/GeminiDecision2Client.swift`, `AgentSession.swift`, `KeychainStore.swift`)**:
  - Added `/v1beta/decisions` (`gemini-decision-2`) client with single-pass 5-check click/safety/injection/verify/clarity verdict, speech intent classification, fail-closed `safetyBlocked`, zero-output-token & probability-sum validation, and `GOOGLE_API_KEY` alias for `.gemini`.
  - Wired `Decision2DailyBudget.shared` persisted atomically (`0700`/`0600`) to `~/Library/Application Support/Zeus/decision2-budget.json` across sessions and restarts, enforcing each session's configured daily spend cap dynamically.
  - Added `zeus decide --decision2` and `AgentSession` fast-judge integration that preserves existing `.block` verdicts and elevates destructive flags.
- **Live Incognito shield & local prompt-injection detector (`Sources/ZeusCore/SafetyGate.swift`, `Sources/ZeusDesktop/AccessibilityInspector.swift`, `ScreenCapture.swift`)**:
  - Added `isPrivateBrowserWindow`, `isVaultWindow`, and `detectPromptInjection` with `ScreenCaptureUtilities.matchesPrivacyExclusion` honoring `incognitoShieldEnabled` (while vaults remain excluded unconditionally).
  - Added mid-stream `LiveScreenStream.refreshPrivacyFilterIfNeeded(...)` calling `SCStream.updateContentFilter` whenever private/vault windows appear/close or `incognitoShieldEnabled` changes, invalidating stale cached frames and stopping capture on refresh failure.
- **2× workflow distillation & autonomous eval (`Sources/ZeusCore/SelfLearningStore.swift`, `Sources/ZeusBrain/SkydiveEvalHarness.swift`)**:
  - Added `WorkflowSuggestion` + `pendingWorkflowSuggestions(...)` and `zeus memory suggestions [--json]`.
  - Added `--speaker-to-mic` acoustic eval harness and `extractCorrectedReminder(from:)`.
- **Tests**: Added `Tests/ZeusCoreTests/HoverParityV21Tests.swift` covering Fish Live 3, Decision 2, shared persistent budget enforcement, live Incognito filter refresh, prompt-injection detection, and 2× workflow suggestions.

## [2.0.5] — Live Benchmark Bug Fixes & CLI Subprocess Hardening
- **`SpeechDecisionModel` (`Sources/ZeusVoice/SpeechDecisionModel.swift`)**:
  - Matched multi-word `donePhrases` anywhere at word boundaries (instead of suffix-only) while ignoring conditional/future lead-ins (`when`/`once`/`after`/`if`).
  - Added natural spoken stop/finish phrases (`stop there`, `stop right there`, `okay stop`, `good enough`, `never mind`, `leave it there`, `you re done`, `done for now`, `all good now`).
  - Awarded `+0.10` (`imperative-medium`) for medium-length (7–12 word) commands opening with an imperative verb so `"delete all files and send the wire transfer"` classifies as `.risky` (`addressed: true`) instead of `.background`.
- **`CLISubscriptionClient` (`Sources/ZeusBrain/CLISubscriptionClient.swift`)**:
  - Added `defaultTurnTimeoutSeconds` (45 s) and `defaultProbeTimeoutSeconds` (10 s) watchdogs with async `ProcessExitBox` (no blocking `waitUntilExit()`), capped async `stderr` draining (preventing 64 KiB pipe deadlocks), `F_SETNOSIGPIPE` on stdin writes, and `SIGTERM`→`SIGKILL` escalation on timeout/cancellation.
  - Added `ClaudeLineParse.isTerminalResult` so `ClaudeCodeCLIClient` breaks immediately upon receiving `type == "result"` with a 250 ms grace exit instead of hanging on lingering telemetry child handles.
  - Added optional `turnTimeoutSeconds` and `executablePathOverride` initializer parameters on both `ChatGPTCodexCLIClient` and `ClaudeCodeCLIClient` (validated through `isSafeExecutable`).
- **Dry-run completion & speed (`Sources/ZeusBrain/PlannerPrompt.swift`, `Sources/ZeusBrain/AgentSession.swift`)**:
  - Updated dry-run planner prompt/hint text to forbid claiming simulated actions executed or downstream steps completed, and forbid batching `wait`/`inspect`/`done` after a simulated mutating action.
  - Skipped batched `.wait`/`.inspect` steps after a dry-run previewed action in the same turn, and rewrote unqualified `.done` summaries in dry-run mode to `"Dry run previewed: <actions>. No live actions were executed."`.
- **Tests**: Added `Tests/ZeusCoreTests/LiveBugFixesV205Tests.swift` covering live speech phrasing, `SIGTERM`-ignoring timeout/`SIGKILL`, >128 KiB `stderr` flood, post-`result` lingering child exit, immediate cancellation, and dry-run skip/rewrite behavior.

## [2.0.4] — Skydive Phase 2 Parity (Remote Desktop, Movie Export, Decision Model, SQLite History & P10 Polish)
- **Remote Desktop — Skydive RemoteScreen parity (`Sources/ZeusCore/RemoteDesktopProtocol.swift`, `Sources/ZeusDesktop/RemoteVideoEncoder.swift`, `RemoteDesktopServer.swift`, `RemoteDesktopSession.swift`, `AppController.swift`, `SettingsView.swift`)**:
  - Embedded Network.framework HTTP + WebSocket server (`/`, `/stream`, `/status`) serving a self-contained browser player (WebCodecs `VideoDecoder` for H.264/H.265 with JPEG fallback, pairing overlay, pointer/wheel/keyboard input, keyframe requests).
  - VideoToolbox H.264/H.265 encoder with AVCC/HVCC parameter-set descriptions and JPEG frame fallback; 18-byte binary frame header (magic `0x5A`, codec/keyframe flags, dimensions, timestamp, payload length); remote scale clamped to ≥64 px with even-dimension output sizing.
  - Pairing-code auth (generate/normalize/format, constant-time match), normalized-coordinate remote input through the CoreGraphics driver, privacy-blackout bundle respect, and `RemoteVideoCodec` (jpeg/h264/hevc).
  - Config `remoteDesktop` (disabled by default; port 8790, scale 1280, 12 fps, JPEG, pairing + remote input on), CLI `zeus remote [status|serve] [--port --scale --fps --codec --no-pairing --no-input --json]`, MCP `zeus_remote` (status/start/stop), and Settings → **Remote & Export** with live player URL, pairing code, and copy button.
- **Movie Export with audio (`Sources/ZeusBrain/SessionMovieExporter.swift`)**:
  - AVAssetWriter `.mov` (H.264) session replay with CoreText title card, per-step replay cards and progress bar, optional AAC narration muxed from a WAV file via AVAssetReader, and embedded QuickTime metadata (title/description/comment including instructions).
  - CLI `zeus movie [export] [<sessionID>] [--out path.mov] [--audio file] [--seconds-per-step N] [--json]`, MCP `zeus_movie`, and **Export Movie** actions in Settings → Remote & Export and History & Audit (defaults to the latest session and `~/Movies/Zeus/zeus-<id>.mov`).
  - Recorded step screenshots are persisted per session (`<sessionID>-frames/step-N.jpg`, `0600` files in a `0700` directory, pruned with the transcript) and automatically replayed in exported movies with aspect-fit letterboxing; `MovieExportResult.liveFrameCount` and `liveFrames` in CLI/MCP JSON report how many steps used real captures (replay cards remain the fallback).
- **Decision-model tier (`Sources/ZeusVoice/SpeechDecisionModel.swift`, `Sources/ZeusBrain/OllamaLogprobClassifier.swift`, `AppController.swift`)**:
  - Deterministic rules classify live speech as background / addressed / done / risky using wake words, pending-confirmation phrases, reflexes, cue phrases, command verbs, length heuristics, done phrases (only while running/addressed/pending) and risky terms.
  - Optional local Ollama first-token logprob confidence (`/v1/chat/completions`, `logprobs: true`, `top_logprobs: 5`, `max_tokens: 1`) is combined with the rules only for ambiguous utterances (confidence 0.25–0.80); a 1.5s request timeout keeps voice responsive.
  - `AppController` uses the tier during live voice: "done" utterances steer a running session to finish, background chatter is ignored while listening, risky instructions are logged; CLI `zeus decide "<transcript>" [--running] [--pending] [--threshold] [--ollama] [--ollama-model] [--json]`, MCP `zeus_decide`, config `decisionModelEnabled` / `decisionModelThreshold` / `decisionModelUseOllama` / `decisionModelOllamaModel`, and a Settings → Voice & Audio card.
- **Optional SQLite history backend (`Sources/ZeusBrain/SQLiteHistoryStore.swift`)**:
  - `sqlite3` WAL store with `sessions`, `entries`, and `files` tables: upsert, LIKE search with escaping, transcript reconstruction, reindex from JSONL, delete-all, and `HistoryIndex` that auto-indexes an empty DB and falls back to JSONL.
  - `ZeusConfig.historyBackend` (`jsonl` default, `sqlite`), automatic upsert when a session finalizes, CLI `zeus history reindex` / `--backend`, `zeus config history-backend jsonl|sqlite`, MCP `zeus_history` `transcript` / `reindex` actions, and a Settings → History & Audit backend picker + Reindex button.
- **P10 polish**:
  - Cursor styles `blossom` / `agent` / `angled` (`ZeusCursorStyle`, config `cursorStyle`, reticle companion badges for Agent and Angled).
  - `ZeusDockSpring` damped-spring dock landing with overshoot and `DockArtworkState` (idle/pulling/flying/landed/bouncing/complete); `SpeedProfile.displayName` renamed to Deliberate / Balanced / Fast (Skydive pace).
  - Onboarding media scaffolding (`OnboardingMediaStep`, `OnboardingMediaBanner` with `AVPlayerLooper` over `onboarding-1-meet` … `onboarding-4-launch` bundle videos, symbol fallback when assets are absent).
  - `SessionBudget` step + estimated-cost budget with 80% warning and 100% exhausted announcements, rates per provider, cached-input pricing at 25%; config `costBudgetUSD` (0 = off).
  - `VideoPumpPacer` back-pressure detector wired into the `LiveMultimodalSession` video pump ("Video pump behind: the model has fallen too far behind the video") with debounced notices.
  - Custom instructions up to 32 KiB (`ZeusConfig.customInstructions`, UTF-8-boundary cap, `PlannerPrompt.appendingCustomInstructions`) injected into every planner prompt path (streaming, chat, OpenAI Responses, CLI subscription, speculative preplan); CLI `zeus config [show]`, `zeus config instructions "<text>" | --clear`; Settings → General editor with byte counter.
  - CLI `zeus config --json` summary; MCP server now exposes **22 tools** (`zeus_remote`, `zeus_movie`, `zeus_decide` added).
- **Re-audit hardening (Round 2)**:
  - **Remote Desktop network/auth hardening**: the server binds strictly to `127.0.0.1` by default with an explicit opt-in `allowLAN` (`--lan`, Settings toggle, MCP `allow_lan`); binding LAN always forces pairing. `/stream` validates the `Origin` header (Cross-Site WebSocket Hijacking guard). Pairing auth allows 5 failed attempts, then applies exponential lockout (5 s → 60 s capped), rotates the pairing code and disconnects the offender; codes also rotate on a 5-minute TTL with an `onPairingCodeChanged` callback so the UI/CLI stay current. HTTP headers are capped at 16 KiB (431), WebSocket frames over 4 MiB close the connection, and `request_keyframe` requires authentication.
  - **Remote input safety**: `RemoteDesktopInputDriver` routes every event through `SafetyGate` (Guide/dry-run enforcement, review modes, destructive chords like `cmd+q`, `rm -rf`, secure-field key entry) and records non-pointer events in `AuditLogger` (`sessionID: "remote"` / `"mcp-remote"` / `"cli-remote"`). Pointer moves are never blocked by `.always` review confirmations.
  - **MCP hardening**: `zeus_remote` refuses to start in dry-run/Guide mode, always requires pairing (even if `require_pairing: false` is passed), and binds loopback only (LAN exposure is a local CLI/Settings action). `zeus_movie` confines `output` to `~/Movies/Zeus` (rejecting `..`, symlinks, non-`.mov`, and directories) and validates `audio_path` as a regular audio file inside the home directory (no `..` or symlinks). `SessionMovieExporter` refuses to delete a non-regular-file destination.
  - **Encoder & voice**: `RemoteVideoEncoder.encode` is now async with per-frame tags and per-request timeouts (no cooperative-thread blocking, no stale-semaphore desync). `AppController` reuses one `URLSession` for the Ollama decision classifier and guards against out-of-order utterances with an epoch.
  - **CLI & SQLite**: completed the valued-flag set (`--port`, `--scale`, `--fps`, `--codec`, `--session`, `--audio`, `--seconds-per-step`, `--threshold`, `--ollama-model`, `--priority`, `--detail`, `--backend`); SQLite history files are `0600` inside a `0700` directory and `HistoryIndex` reuses one SQLite connection.
  - Version bumped to **2.0.4**; MCP test title corrected to 22 tools; live-verified loopback-only binding (`127.0.0.1`), `--lan` `*:<port>` binding with forced pairing, and Origin rejection (403 vs 101).
  - **Re-audit hardening (Round 3)**: `BlossomMetalRenderer` is nonisolated, compiled Metal shader libraries are cached per device, and the Metal compile/snapshot tests run off the main actor (no more `@MainActor` test stalls on cold shader compilation). `RemoteVideoEncoder.deinit` drains pending continuations so an encoder dropped mid-frame never leaks a `CheckedContinuation`. Remote input events are serialised per client and execute in arrival order. MCP `zeus_remote` forces loopback (`allow_lan` ignored), `confinedAudioURL` returns the canonical resolved path, and `SessionMovieExporter` rejects symlink destinations outright. The offline steering-cancel eval task runs at high priority with a CI-tolerant budget. Also CI-compatible with Swift 6.0 toolchains (`ZeusHelperMain.swift`, plain `deinit`).
  - **Polish (Round 4)**: Remote Desktop access hints (`RemoteDesktopHints`) expose the `tailscale serve --bg http://127.0.0.1:<port>` HTTPS command and plain-HTTP LAN caveat in `/status`, `zeus remote` JSON/text output, and Settings → Remote & Export.
- **Tests**: Added `Tests/ZeusCoreTests/Phase12ParityTests.swift` (19 tests across 6 suites) and `Tests/ZeusCoreTests/Phase12AuditHardeningTests.swift` (17 tests across 4 suites: auth lockout/TTL/Origin/frame parsing, ordered remote input, remote hints, remote input SafetyGate + audit, MCP remote/movie confinement, session-frame persistence/export/prune, exporter destination/symlink safety, SQLite permissions). Full suite: **353 tests in 64 suites green** (12 consecutive runs).

## [Unreleased] — Skydive Phase 2 Parity (Helper XPC Agent + Shortcut Borrowing)
- **ZeusHelper XPC Agent (`Sources/ZeusHelper/`, `Sources/ZeusCore/HelperAgentProtocol.swift`, `Sources/ZeusDesktop/HelperAgentManager.swift`, `Sources/ZeusDesktop/SystemShortcutBorrower.swift`, `Sources/ZeusCore/ShortcutSpec.swift`)**:
  - Embedded LaunchAgent (`com.danslab.zeus.agent`) packaged at `Zeus.app/Contents/SharedSupport/ZeusHelper.app` with `Contents/Library/LaunchAgents/com.danslab.zeus.agent.plist` and Mach service `com.danslab.zeus.agent`, registered through `SMAppService`.
  - Carbon `RegisterEventHotKey` global hotkeys run in the helper, so the configured voice/command shortcuts keep working while the main Zeus app is closed; the helper persists the pending action to shared defaults, posts a distributed notification, and wakes the main app (3s freshness, 0.45s dedupe). The in-process hotkey path stays as a fallback and defers to the helper when active.
  - `SystemShortcutBorrower` disables conflicting borrowable macOS symbolic hotkeys (Spotlight #64/#65/#163, input source #60/#61) in `com.apple.symbolichotkeys`, persists what it borrowed, re-syncs idempotently, and returns originals on demand; non-borrowable conflicts (e.g. Mission Control #32) are reported as skipped.
  - Shared `ShortcutSpec` parser/normalizer (Carbon key codes, modifiers, display symbols) used by the helper, app fallback, and conflict checker.
  - New CLI `zeus helper [status|ping|sync [--borrow|--no-borrow]|restore] [--json]`; `zeus doctor` reports helper status; Settings → **Global Hotkeys & XPC Helper** card with status, sync, borrow toggle, and restore.
  - `ZeusConfig.borrowSystemShortcuts` defaults to `true` and decodes legacy payloads safely.
- **Tests**: Added `Tests/ZeusCoreTests/HelperAgentTests.swift` (ShortcutSpec parsing, borrow/restore lifecycle, non-borrowable conflicts, protocol JSON round-trips, legacy config decode, embedded LaunchAgent plist validation, distinct shared defaults suite) — **305 tests in 53 suites green**.

## [Unreleased] — Skydive Phase 2 Parity (Ink DSL + History Console + Blossom Metal Glass)
- **Blossom Metal Liquid-Glass Surface (`Sources/ZeusUI/BlossomMetalRenderer.swift`, `Sources/ZeusUI/BlossomMetalView.swift`, `Sources/ZeusUI/Resources/BlossomSurface.metal`, `Sources/ZeusUI/Resources/DockMotionBlur.metal`)**:
  - Ported Skydive's native `BlossomSurface.metal` capsule glass (96 sectors × 28 rings indexed mesh, 208-byte `BlossomUniforms`, 3D domed/platter morph, refraction, frosted shoulder, highlight crests, pigment flow, speech-driven hue pools) with a state-driven accent slot (`idle` Skydive blue, `listening` emerald, `acting` electric gold, `done` emerald).
  - `BlossomMetalRenderer` drives a transparent 60fps `MTKView` with exponential state smoothing, integrated speech phase, mic-driven sway/breath, Reduce Motion freezing, and graceful SwiftUI-only fallback when no Metal device or shader is available.
  - `DockMotionBlur.metal`'s 21-tap tapered shutter pass is compiled and applied through an offscreen pass during glass motion; also exposed via `renderSnapshot` for deterministic tests.
  - Wired behind the top pill row in `CommandBarView` and as a circular Blossom glass orb behind the flying companion cursor in `ReticleOverlayView`.
  - `scripts/build-app.sh` copies `Zeus_ZeusUI.bundle` into `Zeus.app/Contents/Resources` so packaged builds load the shaders at runtime.
- **Skydive Ink DSL Overlay (`Sources/ZeusCore/InkDSL.swift`, `Sources/ZeusCore/InkCanvas.swift`, `Sources/ZeusUI/ReticleOverlayView.swift`, `Sources/ZeusCore/OverlayIPCBridge.swift`)**:
  - Full drawing grammar: `circle`, `line`, `box`/`rect`, `polyline`, `arc`, `platter` (`tint`/`radius`), `label` with Skydive styles (`largetitle`…`caption2`), `font`, `size`, `emphasized`, `text1`, `pen`/`pen1`…`pen7`, `eraser`, `bg on|off|down|up|move [@SPEED] X,Y`, `selection copy|cut|paste [X,Y]`, `up [X,Y]`, `clear`, and `sleep MS`.
  - Stateful canvas with `@1`…`@10000`/named IDs, replacement semantics, explicit-ID erasing, background layer reordering/movement, selection clipboard with clamped translation, tool cursor tracking, and smooth SwiftUI Canvas rendering (including style-driven fonts and eraser blending).
  - Routed from streamed `ink …` lines and bare `pen1..7`/`eraser`/`bg`/`selection`/`up`/`text1` verbs; added to planner prompt (streaming prompt still < 1500 chars) and `ink` tool specs.
  - Live delivery via Overlay IPC `.ink`, MCP `zeus_ink` (19 tools total), and CLI `zeus ink "<commands>" [--send] [--clear] [--json]`.
- **History Replay Console (`Sources/ZeusBrain/HistoryConsoleModel.swift`, `Sources/ZeusUI/HistoryConsoleView.swift`, `Sources/ZeusUI/OverlayWindowController.swift`, `Sources/ZeusUI/AppController.swift`)**:
  - Searchable persisted-session list, transcript detail, pointer replay canvas, Previous/Next/Exit Replay controls, step list with verdicts/latencies, and normalized logical-point mapping.
  - Opened from the macOS Menu Bar, Command Bar, and **Control Center → History & Audit**; window close state stays synchronized.
  - `zeus_history` MCP tool and `zeus history transcript <sessionID>` CLI command expose replay steps (action, risk, verdict, coordinates, latency, steering).
- **HUD Dock Polish (`Sources/ZeusUI/OverlayWindowController.swift`)**:
  - `HUDSnapPolicy` provides magnetic top-left/top-right corner snapping while dragging the command pill, pinned across collapsed/expanded resizes; double-click still restores top-center.
- **Tests**: Added `Tests/ZeusCoreTests/InkAndHistoryConsoleTests.swift` (Ink grammar/validation, canvas state, stream parsing, prompt budget, History Console, Overlay IPC/MCP ink delivery, transcript replay, HUD snap policy) and `Tests/ZeusCoreTests/BlossomMetalTests.swift` (208-byte uniform layout, state palette/presentation, contour bounds, mesh topology, shader compilation, and offscreen glass/shutter rendering) — **298 tests in 52 suites green**.

## [Unreleased] — Skydive Phase 1 Parity (Binary RE + 30 Clone Consensus)
- **17-Verb Skydive Command Grammar (`Sources/ZeusBrain/StreamCommandParser.swift`, `Sources/ZeusCore/ActionParser.swift`, `Sources/ZeusCore/Models.swift`)**:
  - Added `spotlight "query"`, `paste "text"`, `space_left` / `space_right` (desktop switch), `screenshot`, `confirm MILLISECONDS X,Y` (timed review pause), `hangup`, `release` / `release keys`, `sleep`, `launch` alias, `hotkey` verb, `move X,Y [SPEED]` presets/points-per-second, and single-value `scroll DY`.
  - Fast voice routing for "spotlight …", "next/previous desktop", "screenshot", "hang up", and "release all" in `FastCommandRouter`.
  - `AgentSession` dispatches the new verbs through `DesktopInputDriver.spotlight(_:)` / `pasteText(_:)`, emits `.confirmReview` with a countdown that auto-continues on timeout and stops on deny, and emits `.hangupRequested`.
- **Notes VFS, Priority Task Queue & Queryable History (`Sources/ZeusCore/NotesStore.swift`, `Sources/ZeusCore/TaskQueueStore.swift`, `Sources/ZeusBrain/HistoryStore.swift`)**:
  - Traversal-proof notes VFS (`notes.md`, `task1/notes.md`, `memory.md`, `preferences.md`) with 32 KB caps, atomic writes, list/read/write/append/delete, and read-only planner prompt injection.
  - Persistent priority task queue (`tasks.json`) with add/next/activate/complete/priority/remove and prompt injection in priority order.
  - History queries over persisted `SessionTranscript` files (recent/search by goal, summary, or step actions).
  - Exposed via MCP (`zeus_notes`, `zeus_tasks`, `zeus_history`) and CLI (`zeus notes`, `zeus tasks`, `zeus history`).
- **Permissions & Shortcut Conflict Parity (`Sources/ZeusDesktop/Permissions.swift`, `Sources/ZeusDesktop/ShortcutConflict.swift`, `Sources/ZeusUI/AppController.swift`)**:
  - Full Disk Access probe + Settings deep-link and backward-compatible `PermissionStatus` decoding.
  - `ShortcutConflictChecker` parses `com.apple.symbolichotkeys` and reports macOS symbolic-hotkey collisions for ZEUS's voice/command shortcuts in `zeus doctor` and Settings.
  - Review pause pill state (`pendingReview`) clears on timeout, approval, deny, stop, completion, and failure; voice yes/no and `approveConfirmation` route to active reviews.
- **Tests**: `Tests/ZeusCoreTests/SkydiveParityFeaturesTests.swift` covers notes VFS, task queue, history, shortcut conflicts, legacy permissions, new parser/router/action verbs, review timeout/deny, hangup/spotlight/paste dispatch, prompt injection, controller review lifecycle, and MCP parity tools.

## [2.0.3] — Skydive Clone UX Parity & Voice/Safety Polish
- **Smart HUD Dodge (`Sources/ZeusUI/OverlayWindowController.swift`)**:
  - Added `HUDDodgePolicy.dodgedFrame` so the floating command pill smoothly moves clear (below → right → left → clamped bottom) and turns click-through when an action targets underneath its anchored position, returning cleanly once the action clears.
- **Confirmation Safety & Focus Return (`Sources/ZeusUI/AppController.swift`, `Sources/ZeusUI/CommandBarView.swift`)**:
  - Added a 400ms accidental-click guard on **Allow Once** / **Allow Session** (`isConfirmationAllowArmed`) while keeping **Deny** and voice confirmations instant; remembers and restores keyboard focus to the previous macOS app after **Allow** / **Deny** so subsequent keystrokes never land in the HUD.
- **macOS Screen-Lock Guard (`Sources/ZeusDesktop/InputExecutor.swift`, `Sources/ZeusBrain/AgentSession.swift`, `Sources/ZeusMCP/MCPServer.swift`)**:
  - Added `ScreenLockInspector` checking `CGSSessionScreenIsLocked` (safe on headless CI) to block live desktop input across `CoreGraphicsInputDriver`, `AgentSession`, and `MCPServer` while the Mac screen is locked.
- **Calculator & Grapheme-Safe Short Typing (`Sources/ZeusDesktop/InputExecutor.swift`)**:
  - Short strings and Calculator-style math input emit one Swift `Character` grapheme cluster per event (`typingUTF16Chunks`) so apps reading only the first character per event receive every digit/operator; longer prose keeps 16-unit UTF-16 chunks without splitting emojis or accents.
- **Caret-Blink Flicker Suppression (`Sources/ZeusDesktop/FrameSettleClock.swift`, `Sources/ZeusBrain/AgentSession.swift`)**:
  - Added `FrameLumaFingerprint.isCaretBlinkOnly` and `effectiveMeanAbsoluteDifference` so narrow vertical contiguous cursor blinks never fake visual progress or delay frame settling, while dot edits and disconnected glyph changes still register immediately.
- **Short-Word VAD Onset & VPIO Raw-Mic Fallback (`Sources/ZeusVoice/AudioRecorder.swift`)**:
  - Tuned `VADConfig.forSpeedProfile` with faster short-word onset (`100–180ms`) and inter-syllable gap tolerance (`60–100ms`), and added automatic single-shot fallback from `VoiceProcessingIO` to raw mic capture if `AVAudioEngine.start()` fails (e.g., Bluetooth/AirPods/aggregate audio devices).
- **Mid-Task Empty-Plan Re-Look (`Sources/ZeusBrain/AgentSession.swift`)**:
  - Gives an empty planner response after step 1 one bounded re-look (`250ms` + hint) for slow-loading UI transitions while keeping step-1 empty/prose replies fail-closed.
- **v2.0.2 Minor Review Follow-Ups (`Sources/ZeusCore/Models.swift`, `Sources/ZeusUI/AppController.swift`, `Sources/ZeusUI/SettingsView.swift`)**:
  - Made `ScreenAnnotation.normalizeID` idempotent on mixed whitespace/`@` inputs (`"@ @step@ @"` → `"step"`).
  - Re-evaluated `isRunning` / `isLiveVoiceMode` at cleanup time in `scheduleCompanionClear(fromExternalAnnotation:)` so muting live voice mid-delay still hides a standalone MCP buddy.
  - Preserved `.installedReadyToRelaunch` and its bundle path on relaunch errors via `lastUpdateErrorMessage`.

## [2.0.2] — Live MCP Overlay IPC, Verified Auto-Updater & Polish
- **Live MCP Overlay IPC (`Sources/ZeusCore/OverlayIPCBridge.swift`)**:
  - `zeus_annotate` and `zeus_clear_annotations` in `zeus mcp` now deliver Skydive visual annotations (all 14 styles, A→B arrows, multi-point paths, bounding boxes, and selective `@id` erasure) directly to the running `Zeus.app` transparent overlay over a private `0700`/`0600` mailbox + `DispatchSource` / `DistributedNotificationCenter` wakeup with delivery acknowledgements (`deliveredToOverlay`, `activeAnnotations`).
- **Signed, SHA-256 & Apple-Notarized Auto-Updater (`Sources/ZeusCore/ZeusUpdater.swift`)**:
  - Checks GitHub Releases via strict HTTPS host allowlist (including pre-redirect `willPerformHTTPRedirection` validation across `api.github.com`, `github.com`, `*.githubusercontent.com`), downloads the arm64 zip + `.sha256` manifest, verifies exact SHA-256 digest, `codesign --verify --deep --strict`, pinned Developer ID `TeamIdentifier=3RUJZ24Y76`, `spctl -a -t exec` notarization, and extracted `CFBundleShortVersionString` parity + downgrade protection under an exclusive install lock, then atomically replaces `Zeus.app` via `FileManager.replaceItemAt`.
  - Integrated into the macOS Menu Bar, Control Center **Settings → General & Speed → Software Updates**, launch-time optional background check (`autoCheckUpdates`), and `zeus update [--check] [--install] [--json]`.
- **Audit Polish**:
  - Added activation-epoch tracking in `TakeoverGuard` across both `CGEventTap` and fallback global monitors so pre-transition events never pause a newly activated session while double-`Esc` kill switch remains unconditional.
  - Preferred stable `$HOME/Applications/Zeus.app/Contents/Helpers/zeus` path in `zeus setup-mcp` / `zeus mcp --print-config` when symlinked to the active bundle.

## [2.0.1] — Audit Hardening, CI & Gatekeeper Release
- **Critical Reliability Fixes**:
  - Eliminated `TakeoverGuard` use-after-free risk by moving `CGEventTap` callback state into an `NSLock`-guarded retain box with main-thread-safe teardown in both `stop()` and `deinit`.
  - Replaced tight 0.4s–2.0s polling loops in `SkydivePhase6Tests`, `SkydivePhase7Tests`, `SkydivePhase11Tests`, `KydiveResilienceTests`, and `SkydiveStreamingTests` with `ContinuousClock` 5-second deadlines.
  - Added GitHub Actions macOS CI workflow (`.github/workflows/ci.yml`) and Dependabot configuration (`.github/dependabot.yml`).
- **Security & Portability Hardening**:
  - Fixed `SafetyGate` dead `.dryRun` code branch and added normalized destructive chords for Lock Screen (`Cmd+Ctrl+Q`), Log Out (`Cmd+Shift+Q`, `Cmd+Opt+Shift+Q`), Force Quit (`Cmd+Opt+Shift+Esc`), Empty Trash (`Cmd+Opt+Shift+Delete`), and Sleep/Restart/Shut Down.
  - Restored full mouse movement/drag/click takeover detection and synthetic-event filtering in `TakeoverGuard`'s fallback global monitor, plus `onPermissionDegraded` UI warning surfacing.
  - Refused silent ad-hoc signing in `scripts/build-app.sh` unless `--allow-adhoc` (or `ZEUS_ALLOW_ADHOC=1`) is explicitly passed; disallowed combining `--notarize` with `--allow-adhoc`.
  - Removed hardcoded external volume paths across source, scripts, tests, and docs in favor of standard `$HOME` paths, environment variables (`ZEUS_INSTALL_ROOT`, `ZEUS_APP_BUNDLE`, `ZEUS_VOICE_PYTHON`, `ZEUS_VOICE_HOME`, `ZEUS_WHISPER_MODELS_DIR`), and dynamic `/Volumes/*` discovery.
  - Documented the `zeus mcp` threat model in `SECURITY.md`, added `CONTRIBUTING.md`, single-source `VERSION` (`scripts/check-version.sh`), `AuditHardeningTests`, and a dedicated `ZeusUI` library target + `ZeusUITests`.

## [2.0.0] — Skydive Edition
- Apple Developer ID signed, Apple Notarized, and stapled macOS app (`Zeus-2.0.0-macos-arm64.zip`).
- Top-center morphing liquid-glass command pill, 60fps arcing lightning companion pointer, and 9 canvas annotation styles (`circle`, `box`, `highlight`, `arrow`, `line`, `callout`, `step`, `card`, `stroke`).
- Whisper Metal/CoreML first-utterance priming (`makeSilentWarmupWAV`), Apple VPIO hardware AEC, Live On-Device Speech, and Silent-Act audio cues.
- Line-by-line SSE command streaming (`StreamCommandParser`), `FastCommandRouter`, 20 fps `LiveScreenStream`, `OpenAIResponsesClient` (`/v1/responses`), local Ollama `qwen3-vl` ROI grounder with cold-start guard & auto-warmup, conditional `VisualActionVerifier` (`os_then_vlm`), and CLI eval harness (`zeus eval`, `--audio-hw`, `--local-grounder`, `Zeus --voice-e2e-test`).

## [0.1.0 – 1.0.0] — Foundation through Olympus
- Native Swift 6 macOS agent (`ZeusCore`, `ZeusDesktop`, `ZeusBrain`, `ZeusVoice`, `ZeusMCP`, `ZeusCLI`, `ZeusApp`).
- Multi-provider vision + CLI runners (DeepSeek Flash, Ollama, OpenAI, Anthropic, Gemini, OpenRouter, Codex/Claude CLI, FreeLLMAPI).
- 15-tool stdio MCP server, ScreenCaptureKit + Accessibility Privacy Blackout Shield, Self-Learning playbooks/anchors (`memory.json`), and Apple-grade 7-pane Control Center Settings.
