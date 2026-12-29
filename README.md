<div align="center">

# ⚡ Zeus v3.0.2 (Skydive Edition)

**Skydive for free — DeepSeek-first, pure Swift 6 native macOS desktop agent (GUI + CLI + 22-tool stdio MCP).**

Skydive-inspired native macOS voice & vision agent (*top-center Blossom Metal liquid-glass morphing pill with magnetic top-corner snapping, 60fps arcing companion pointer with Blossom cursor orb & click ripples, living screen-edge aura, line-by-line SSE command streaming, live on-device speech streaming + opt-in local Parakeet MLX STT with "I talk, Zeus acts" silent audio cues, live ScreenCaptureKit video feed, Guide annotations & Act mode, live Ink DSL drawing overlay with pen1–7/eraser/bg/selection, History Replay Console, live mid-task steering, double-Esc stop, mouse takeover pause*) plus **GPU + AX App-Level Privacy Blackouts**, **Self-Learning Memory (`memory.json`)**, **Set-of-Marks (`#1`, `#2`) grounding**, **Fail-Closed DeepSeek Safety**, and **Multi-Model Fallback Chains**.

> **Honest capability boundary:** Zeus does not have OpenAI's proprietary continuous live-video + raw audio-token foundation model. Its live duplex socket path uses motion-gated screenshots (`2.0 fps` max on Gemini Live, `1.0 fps` max with 3-frame retention on OpenAI Realtime) while local `LiveScreenStream` captures at up to `20 fps` on-device.

See [the v2.0 Architecture & Safety Notes](docs/KYDIVE_V2.md), [the Speed & Eval Scoreboard](docs/SPEED_SCOREBOARD.md), and [the 4-Auditor Competitive Matrix](docs/COMPETITIVE_MATRIX.md) for verified evidence and caveats. What Zeus 3.0 adds, and what is not proven yet, is in [docs/v3](docs/v3/README.md).

</div>

---

## Zeus v2.6.1 results

[Download the signed and notarized release for Apple silicon](https://github.com/DansiDanutz/Zeus/releases/tag/v2.6.1) · [Results and raw data](docs/SPEED_SCOREBOARD.md#v261-release-results) · [CI on `2561bd0`](https://github.com/DansiDanutz/Zeus/actions/runs/50708521158)

**All 12 findings from the December 21 `v2.6.0` audit (`M-01`–`M-04`, `L-01`–`L-08`) are closed**, signed & notarized (`673b7cfc-5da2-440f-a7b3-bf999b0cb91e`), and verified live on Apple Silicon.

| Release check | Verified `v2.6.1` result |
| --- | --- |
| Swift tests | **612/612** across **94 suites** (incl. Codex P2 regressions; TSan **610/610**, 0 races) |
| Line coverage | **71.03%** overall · **84.25%** `ZeusCore` · **70.03%** `ZeusUI` · **48.36%** `ZeusVoice` |
| Packaged offline evaluation | **4/4 PASS** (`steering_cancel_latency` 7.16 ms, zero-VLM AX & anchor) |
| Offline fast path (5 trials) | **2.63 ms** median · **4.17 ms** p95 (total step **4.47 ms** median) |
| Live notarized probes | `3.6%` idle CPU (`0` conic hits) · OpenRouter ping `2115 ms` · Brio 500 VPIO **PASS** · Gemini Live socket **PASS** (`112.9 ms` connect, `877.0 ms` tool call) |

*Recorded WAV speech probes (`audio_hw_whisper_e2e`, `live_duplex_audio`) require `ZEUS_SPEECH_FIXTURE` / `ZEUS_DUPLEX_FIXTURE` and were not run on `v2.6.1`; no matched cross-product OSWorld 2.1 benchmark has been executed locally.*

## Four-auditor blind comparison (`Zeus v2.6.1` — Each Auditor in Part)

Fresh blind read-only audit on `v2.6.1` (`2561bd0`) — **4/4 unanimous #1 Overall** for **Zeus `v2.6.1`** (**84.43/100**, **+5.33 vs `v2.5.1`**) while **Official Skydive** retains **4/4 #1 Core Parity** (**89.35** vs Zeus **80.75**). *(Consensus means average raw unrounded auditor formula values and apply decimal half-up rounding to 2 decimal places.)* Full 10-category per-auditor tables in [`docs/COMPETITIVE_MATRIX.md`](docs/COMPETITIVE_MATRIX.md) and raw JSON in [`docs/benchmarks/v2.6.1/four_auditor_scores.json`](docs/benchmarks/v2.6.1/four_auditor_scores.json).

| Product | Fable 5.2 | Astra 6.3 | Kimi 2.8 | Neon | **4-Model Mean** | Core Parity Mean | Δ vs `v2.5.1` |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| **Zeus `v2.6.1`** | **79.98** | **86.06** | **84.89** | **86.77** | **84.43** | 80.75 | **+5.33** |
| **Official Skydive** | 77.92 | 81.78 | 77.22 | 77.60 | **78.63** | **89.35** | +2.83 |
| **Freefall** | 70.90 | 76.59 | 72.14 | 73.98 | **73.40** | 73.10 | +1.90 |
| **DeskDive** | 67.71 | 80.74 | 69.49 | 74.60 | **73.14** | 69.71 | +4.74 |
| **OsmoDive** | 59.65 | 70.38 | 62.35 | 63.59 | **63.99** | 63.31 | +2.39 |
| **Doppio** | 47.95 | 73.75 | 48.70 | 67.24 | **59.41** | 60.32 | +10.21 |

<p align="center">
  <a href="docs/COMPETITIVE_MATRIX.md">
    <img src="docs/assets/zeus-benchmark-portrait.png" alt="Zeus v2.6.1 4-Auditor Blind Benchmark — Each Auditor Individually vs Official Skydive and All Clones" width="640">
  </a>
</p>

---

## Why Zeus Exists

| Capability / Fix | OpenAI Skydive | Opensky | Open Skydive | Freefall | DeskDive | ⚡ **Zeus v2.6.0** |
|---|---|---|---|---|---|---|
| **DeepSeek `deepseek-flash` First-Class Default** | No | Yes | Yes | Partial (#759) | Partial | **Yes (Default #1 + Multi-Model Fallback)** |
| **Flat `{"x":..,"y":..}` + Nested Target Parser** | N/A | Strict | Strict | Strict | Open PR #103 | **Fixed & Tested** |
| **Image + Display Dimension Prompting** | Native | Partial | PR #52 | Yes | Partial | **0..1000 Grid + `zoom_inspect` Close-Up Crop** |
| **Hover-Safe Click Execution (Zero Self-Pause)** | Native | Bug #291 | Experimental Mac | Good | Good | **ZEUS-Tagged CGEvent + Background AX + HUD Drop** |
| **Dual Guide (Annotations) + Act + Live Steer** | Yes | Partial | Yes | Partial | No | **Yes (9 Annotation Styles + 60fps Companion Pointer)** |
| **Ink DSL Overlay + History Replay Console** | Yes (Ink DSL + replay) | Partial | Partial | Click-through ink | Task history Console | **Yes (circle/line/box/polyline/arc/platter/label styles/text1/pen1–7/eraser/bg/selection/@id + Session Replay Console + magnetic top-corner snap)** |
| **Live Video Stream + Streaming DSL + Fast Routing** | Live Video | Smart Router | No | Streaming + Router | Fast Capture | **`LiveScreenStream` + `StreamCommandParser` (SSE) + `FastCommandRouter` (0 ms)** |
| **Voice Input + Silent-Act + Optional Neural TTS** | Live Audio | Local Whisper | Bilingual ASR | Whisper + TTS | Voice Option | **Live On-Device Speech + `whisper-cli` + Native Cues (Optional Kokoro / Fish S2 Pro)** |
| **Self-Learning Playbooks & UI Anchors** | No | No | No | No | No | **Yes (`SelfLearningStore` + `zeus_memory`)** |
| **App-Level Privacy Blackout Shield** | **No** | No | No | No | No | **Yes (`SCContentFilter` + Live Incognito Shield + AX Redaction)** |
| **Fish Audio Private Agent & Voice Catalog** | No | No | No | No | No | **Yes (`public_enabled: false`, `record_audio: false`, client-tools only; live audio over Fish Realtime WS)** |
| **Gemini Decision 2 Fast Judge & Daily Budget** | No | No | No | No | No | **Yes (`/v1beta/decisions`, fail-closed safety, persistent UTC cap)** |
| **Prompt-Injection Guard & 2× Workflow Distillation** | No | No | No | No | No | **Yes (`SafetyGate.detectPromptInjection` + `WorkflowSuggestion`)** |
| **Fail-Closed DeepSeek Finish / Refusal Handling** | N/A | Yes | Partial | Yes | Yes | **Yes (`finish_reason`, refusal, no prose→done)** |
| **Pause / Steer Execution Fence** | Native | Steer | Partial | Native | Native | **Yes (`interruptionEpoch` + Post-Action Frame Barrier)** |
| **Offline Local Vision (Ollama) & ROI Grounding** | No | Yes | Yes | Yes | Yes | **Yes (`qwen3-vl` ROI Grounder + Cold-Start Guard & Warmup)** |
| **Conditional Visual Action Verification (`os_then_vlm`)** | N/A | No | No | No | DeskDive | **Yes (0 ms OS + Luma Tier-1, Local Vision Tier-2)** |
| **OpenAI Stateful `/v1/responses` Adapter** | Native | No | No | No | Yes | **Yes (`OpenAIResponsesClient` + Epoch/Steer Reset)** |
| **Remote Desktop (pair phone / browser → Mac)** | RemoteScreen v2 (pairing, H.264/265, remote input) | No | No | No | No | **Yes (loopback by default, opt-in `--lan` with forced pairing, H.264/H.265/JPEG WebSocket player, code TTL + lockout, SafetyGate-gated input, scale ≥64 px, Tailscale HTTPS hints)** |
| **Session Movie Export** | Movie writer with audio + instructions | No | No | No | No | **Yes (real captured step screenshots when recorded, replay-card fallback, optional AAC narration, embedded instructions metadata)** |
| **Voice Decision Model (“is this for me? done? risky?”)** | Audio-token decision model | No | Partial | No | No | **Yes (deterministic rules + optional Ollama first-token logprobs)** |
| **Queryable History** | SQLite history DB | Session logs | Session logs | Task history | Task history | **Yes (JSONL + optional SQLite backend, reindex, transcript replay Console)** |
| **Stdio MCP Server + Signed macOS `.app`** | No | Signed DMG | Unsigned Mac | Unsigned Mac | Binary | **22-Tool MCP + Notarized Developer ID `.app`** |
| **Warm CLI Pools, HTTP/2 Pool & Multi-Lane Arbiter** | Proprietary | No | No | No | Single-lane | **Warm Codex/Claude JSON-RPC (streaming deltas) + `WarmHTTPTransport.shared` + 3-lane `ConcurrentTaskArbiter`** |
| **Opt-in Local Parakeet MLX STT & Safety Hardening** | Native audio tokens | No | No | Local STT | Optional | **Readiness-waited `ParakeetTranscriber` (8s timeout, `19.9 ms` E2E p50 warm, off by default) + live-socket safety/cancel/audit parity + local-only socket & Decision 2 privacy guards** |

---

## Architecture

```mermaid
flowchart LR
    U[Voice / Text / Live Steer] --> B[ZeusBrain AgentSession]
    SC[ScreenCaptureKit + Privacy Blackout Shield] --> B
    AX[Accessibility Set-of-Marks + Vision OCR] --> B
    B --> P[DeepSeek Flash / Ollama / OpenAI / Anthropic / Gemini]
    P --> AP[Tolerant ActionParser + CoordinateNormalizer]
    AP --> SG[SafetyGate + Hover-Safe Pre-Flight]
    SG -->|Guide Mode| OV[Click-Through Skydive Annotations]
    SG -->|Act Mode| EX[ZEUS-Tagged CGEvent Executor]
    TG[TakeoverGuard: Esc×2 / Mouse Override] -.->|Instant Stop or Pause| B
```

---

## Quick Start

### 1. Download Release or Build & Run Tests

Install the prebuilt Developer ID signed & Apple Notarized Apple Silicon release (`spctl` Gatekeeper verified) or build from source:

```sh
swift test --enable-swift-testing --disable-xctest
./scripts/build-app.sh
~/Applications/Zeus.app/Contents/Helpers/zeus doctor --check-bundle
~/Applications/Zeus.app/Contents/Helpers/zeus eval --audio-hw
~/Applications/Zeus.app/Contents/Helpers/zeus eval --local-grounder
~/Applications/Zeus.app/Contents/MacOS/Zeus --smoke-test
~/Applications/Zeus.app/Contents/MacOS/Zeus --voice-e2e-test
~/Applications/Zeus.app/Contents/Helpers/zeus demo
~/Applications/Zeus.app/Contents/Helpers/zeus demo --mode guide
~/Applications/Zeus.app/Contents/Helpers/zeus audit --prune --keep 500
~/Applications/Zeus.app/Contents/Helpers/zeus update --check
~/Applications/Zeus.app/Contents/Helpers/zeus helper status
~/Applications/Zeus.app/Contents/Helpers/zeus voice fish-status
~/Applications/Zeus.app/Contents/Helpers/zeus voice fish-setup
~/Applications/Zeus.app/Contents/Helpers/zeus decide --decision2
~/Applications/Zeus.app/Contents/Helpers/zeus memory suggestions
make package
```

> Use `--no-install` with `./scripts/build-app.sh --no-install` (or `make app`), `--allow-adhoc` for local unsigned dev builds when no signing certificate is installed, or set `ZEUS_INSTALL_ROOT=/path/to/Applications` to target a custom external volume/directory without replacing an installation elsewhere. Running `zeus.app` also supports in-app updates (Menu Bar / **Settings → General → Updates**) verified with SHA-256, Developer ID Team ID pinning, and Gatekeeper (`spctl`).
> Live MCP calls to `zeus_annotate`, `zeus_clear_annotations`, and `zeus_ink` render directly on the running `Zeus.app` overlay canvas via a user-private local Overlay IPC mailbox (0700/0600, same-user processes only). The History Replay Console opens from the Menu Bar, Command Bar, or **Control Center → History & Audit**.

### 2. Build, Notarize & Install Signed `Zeus.app`

```sh
./scripts/build-app.sh
# Or build + Apple notarize + staple (requires ZEUS_NOTARY_PROFILE or ZEUS_NOTARY_ENV):
./scripts/build-app.sh --notarize   # or: make notarize
open ~/Applications/Zeus.app
```

> Release archives on GitHub (`Zeus-*-macos-arm64.zip`) are Developer ID Application signed, Apple Notarized, and stapled (`xcrun stapler validate Zeus.app` and `spctl -a -vvv -t exec Zeus.app` pass out of the box). `./scripts/build-app.sh` also emits a verified local Developer ID build with zero external network dependencies.

### Stability checks

Run `swift test --disable-xctest --enable-code-coverage` and `python3 scripts/check-coverage.py`. The report separates regression floors from longer-term targets and covers production files instrumented in the test bundle. The CLI, launcher and XPC executable also need packaged checks. Run `scripts/smoke-package.sh` after assembling the app.

The weekly CI run varies `ZEUS_FUZZ_SEED`, exercises 25,000 parser and policy cases, and repeats concurrency tests under ThreadSanitizer. Reproduce a run with the seed from its GitHub run ID. Offline benchmarks require complete routing samples, p95 under 500 ms and correct speculative reuse and cancellation.

Voice probes use recorded 16 kHz mono PCM WAV files. Set `ZEUS_SPEECH_FIXTURE` to a recording of “scroll down” for the speech benchmark, `ZEUS_MENU_FIXTURE` for the live menu task, `ZEUS_DUPLEX_FIXTURE` for “What is two plus two?” and `ZEUS_REMINDER_FIXTURE` for the acoustic reminder correction test. The app self-test also accepts a directory containing mode.wav and cmd.wav. Hardware tests require separate verification.

### 3. Attach Zeus via 22-Tool Stdio MCP (Claude Code, Codex, Cursor, OpenCode, T3 Code)

```sh
~/Applications/Zeus.app/Contents/Helpers/zeus setup-mcp --client claude
```

Print raw MCP JSON config directly via `~/Applications/Zeus.app/Contents/Helpers/zeus mcp --print-config`, or use in your MCP configuration (`zeus_status`, `zeus_screenshot`, `zeus_ocr`, `zeus_inspect_ui`, `zeus_click`, `zeus_type`, `zeus_hotkey`, `zeus_scroll`, `zeus_drag`, `zeus_open_app`, `zeus_annotate`, `zeus_clear_annotations`, `zeus_ink`, `zeus_list_displays`, `zeus_run_task`, `zeus_memory`, `zeus_notes`, `zeus_tasks`, `zeus_history`, `zeus_remote`, `zeus_decide`, `zeus_movie`):

```json
{
  "mcpServers": {
    "zeus": {
      "command": "/Users/<you>/Applications/Zeus.app/Contents/Helpers/zeus",
      "args": ["mcp"]
    }
  }
}
```

For local approval of `zeus_run_task` actions, change the arguments to `["mcp", "--interactive"]` and restart the server. Choose **Allow Once** on the Mac to approve a single action. The default button denies it. Unattended servers deny actions that need confirmation. Use `--dry-run` for previews.

### 4. Hotkeys & Kill Switches
- With Concurrent Multi-Task Lanes enabled, click **+** on the running command bar to start a separate task (up to three). If typing paused the current tasks, **Resume All & Start** resumes them and starts the new task. Regular command submissions still steer the active task.
- `⌥Space`: Toggle floating Zeus Command Bar (invisible in all screenshots)
- `⌃Space`: Hold/toggle Voice Command via local `whisper-cli` (falls back to Apple Speech)
- `Esc` twice (`< 600ms`): Instant emergency stop
- Click or press another key: Zeus steps aside, then continues once you have stopped for 5 seconds. Moving the mouse does not stop it; Zeus waits for a gap before using the pointer. With **Continue After I Pause** off, moving the mouse also pauses Zeus, until you resume it. `⌃Space` and `⌥Space` are reserved for voice/command bar and steer the run.
- **Global hotkeys run in the embedded `ZeusHelper` XPC agent** (`com.danslab.zeus.agent`), so they keep working while the main app is closed and can borrow conflicting Spotlight / input-source shortcuts via `com.apple.symbolichotkeys` (persisted and restorable). Check or manage it with `zeus helper status`, `zeus helper sync`, and `zeus helper restore` (add `--json` for scripts).

---

## Supported Providers
- **DeepSeek** (`deepseek-flash`, default; non-vision `deepseek-v4-pro` / `deepseek-reasoner` hidden unless explicitly enabled)
- **Ollama (100% Local)** (auto-discovers installed vision models such as `qwen3-vl:8b-instruct`; never falls back to cloud)
- **OpenAI** (`OpenAIResponsesClient` stateful `/v1/responses` chaining + Chat Completions fallback), **Anthropic**, **Gemini**, **OpenRouter**, **Custom OpenAI-Compatible**, and **Demo (Offline)**
- **Audio & Vision Hardening**: Whisper Metal/CoreML first-utterance priming (`makeSilentWarmupWAV`), Apple VPIO hardware echo cancellation, Apple Silicon `LocalROIGrounder` (`qwen3-vl:8b-instruct` with cold-start guard & Ollama warmup), and conditional `VisualActionVerifier` (`os_then_vlm`)

---

## License
MIT — see [LICENSE](LICENSE).
