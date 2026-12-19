# Changelog

All notable changes to Zeus are documented in this file.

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
