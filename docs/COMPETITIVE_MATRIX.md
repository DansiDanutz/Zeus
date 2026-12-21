# Competitive Matrix & 4-Auditor Independent Baseline

## Zeus v2.6.1 audit closure

**Zeus v2.6.1** closes the four medium findings (M-01–M-04) and eight low findings (L-01–L-08) from the December 21, 2026 v2.6.0 audit. Release verification and fresh blind four-auditor scores will be recorded below once shipped.

## Zeus v2.6.0 release evidence

[Zeus v2.6.0](https://github.com/DansiDanutz/Zeus/releases/tag/v2.6.0) passed 591/591 tests and 4/4 packaged offline evaluations. [The scoreboard](SPEED_SCOREBOARD.md#v260-release-results) includes coverage, timing, methodology and raw JSON.

The most recent independent comparison below evaluated **v2.5.1**. Its 79.1/100 overall and 74.3/100 core parity scores apply to that version only. The v2.6.0 release checks do not establish a new competitive ranking.

## v2.6.0 audit scorecard

The December 21, 2026 full audit rated the release **Pass with medium findings**. It examined the same source tree as tag `v2.6.0` (`4c217e4`). The audit reported no critical or high findings. Its seven ratings are qualitative and do not supply a new score out of 100.

| Area | Audit rating |
| --- | --- |
| Security and privacy | Good |
| Safety controls | Good |
| Correctness and reliability | Good–Adequate |
| Architecture and maintainability | Good |
| Testing | Strong |
| Build, CI, and packaging | Good–Adequate |
| Documentation and claims | Adequate |

### Open findings in the December 21 audit

| ID | Medium finding | User impact |
| --- | --- | --- |
| M-01 | MCP task mode reporting | Saved Guide and Dry Run restrictions can take precedence silently. A successful response can mean zero actions ran. |
| M-02 | Packaged startup check | A Keychain lookup can stall. The app can report failure in JSON while exiting successfully. Check the JSON result as well as the exit status. |
| M-03 | Shell classification | Some changes to files escape review, while ordinary prose can trigger a prompt. |
| M-04 | Editor prompts | Broad terminal and window-title checks can interrupt routine editing. |

The eight low findings cover Remote Desktop resource limits and feedback (L-01–02), incomplete audio recovery (L-03), voice preview consistency (L-04), remote endpoint disclosures (L-05), credential documentation (L-06), unused OCR configuration (L-07), and maintainability and test concentration (L-08). The audit did not independently reproduce the historical live or competitive claims (I-01).

The audit confirmed improvements to secure-field redaction, remote dry runs, local MCP approval and physical takeover. Shell classification remains partially fixed. See the [two measurement runs](SPEED_SCOREBOARD.md#v260-release-results) for the differences in coverage, latency and packaging.

### Historical comparison graphic

<p align="center">
  <img src="assets/zeus-benchmark-portrait.png" alt="Zeus 4-Auditor Blind Benchmark vs Official Skydive and All Clones" width="720">
</p>

This document replaces the earlier one-sided defect checklist with an evidence-backed comparison across **Official Skydive** and the five primary open-source macOS/desktop alternatives.

> **Methodology caveat:** Zeus was audited directly from source code and local test/benchmark execution in this repository. Competitor scores are derived from published documentation, READMEs, and architectural disclosures — **not** matched local execution on identical hardware and tasks (no cross-product OSWorld 2.1 benchmark has been executed locally).

---

## 1. 4-Auditor Blind Independent Baseline Scores (`v2.4.0`, pre-`v2.5.0` hardening)

Four independent auditors (**Claude Fable 5.2**, **Codex Astra 6.3**, **Kimi K2.8 CLI**, and **Antigravity Neon**) scored all 6 products blindly without access to prior self-scores across 10 weighted categories (`[15, 12, 10, 10, 10, 12, 10, 8, 7, 6]` = 100%; Core Skydive Parity = Categories 1–4 + 8 = 55%):

| Product | Fable 5.2 | Astra 6.3 | Kimi 2.8 | Neon | **4-Model Mean** | Core Parity Mean | Spread (Overall / Core) |
|---|---:|---:|---:|---:|---:|---:|---:|
| **Zeus `v2.4.0`** | 70.6 | 74.3 | 83.3 | 82.1 | **77.6** | 75.1 | 12.8 / 12.6 |
| **Official Skydive** | **71.8** | 65.2 | 74.6 | 75.9 | **71.9** | **87.0** | 10.6 / 8.2 |
| **Freefall** | 58.8 | **75.8** | 77.1 | 65.3 | **69.2** | 69.7 | 18.3 / 19.6 |
| **DeskDive** | 54.8 | 72.8 | 72.8 | 59.3 | **64.9** | 62.8 | 18.1 / 15.4 |
| **OsmoDive** | 58.3 | 59.8 | 67.6 | 72.6 | **64.5** | 62.8 | 14.3 / 16.8 |
| **Doppio** | 43.1 | 57.4 | 66.9 | 55.8 | **55.8** | 58.6 | 23.8 / 28.3 |

*All 4 auditors flagged synthetic benchmark inflation in Zeus's earlier self-score (`92.0` overall / `89.1` core), placing **Official Skydive** unanimously **#1 on Core live multimodal parity (`87.0` vs Zeus `75.1`)**, while ranking **Zeus #1 overall consensus** on model freedom, local privacy tooling, and ecosystem breadth.*

### 1b. 4-Auditor Blind Re-Score (`v2.5.1`, post-hardening @ `f4f0528`)

A second strictly blind round (no prior `v2.4.0` scores or expected lift shared) audited notarized `v2.5.1` using identical weights (`[15, 12, 10, 10, 10, 12, 10, 8, 7, 6]` = 100%; Core Skydive Parity = Categories 1–4 + 8 = 55%, refined to place Safety in Core Cat 3 and Packaging in Cat 10):

| Product | Fable 5.2 | Astra 6.3 | Kimi 2.8 | Neon | **4-Model Mean** | Core Parity Mean | Δ Mean vs `v2.4.0` |
|---|---:|---:|---:|---:|---:|---:|---:|
| **Zeus `v2.5.1`** | **74.0** | **77.9** | **84.0** | **80.7** | **79.1** | 74.3 | +1.6 |
| **Official Skydive** | 73.3 | 74.9 | 77.6 | 77.5 | **75.8** | **86.6** | +4.0 |
| **Freefall** | 70.9 | 75.4 | 70.7 | 69.3 | **71.5** | 70.4 | +2.3 |
| **DeskDive** | 68.5 | 71.8 | 66.1 | 67.1 | **68.4** | 62.7 | +3.4 |
| **OsmoDive** | 55.6 | 64.0 | 64.9 | 62.0 | **61.6** | 59.6 | -3.0 |
| **Doppio** | 41.3 | 58.9 | 45.9 | 50.7 | **49.2** | 49.5 | -6.6 |

*Zeus ranked **4/4 unanimous #1 overall** (`79.1` vs Official Skydive `75.8`, tighter `10.0`-pt spread vs `12.8`-pt in `v2.4.0`), while **Official Skydive** remained **4/4 #1 on Core Parity (`86.6` vs Zeus `74.3`)**.*

### 1c. Complete 10-Category Breakdown — All 6 Products (`v2.5.1` 4-Auditor Means, `0–10`)

*Core Skydive Parity categories (55% total weight) are marked with `*`.*

| Category | Wt | Zeus | Official Skydive | Freefall | DeskDive | OsmoDive | Doppio | Zeus − Sky |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| 1. Live Voice & Real-Time Streaming UX* | 15% | 7.25 | **9.38** | 7.00 | 5.38 | 6.25 | 5.25 | -2.12 |
| 2. Visual Grounding & Precision* | 12% | 6.75 | **8.75** | 6.62 | 6.25 | 6.00 | 5.00 | -2.00 |
| 3. Safety, Privacy & Fail-Closed Guards* | 10% | **8.12** | 7.38 | 7.38 | 7.25 | 6.00 | 4.75 | **+0.75** |
| 4. Speed, Latency & Benchmark Honesty* | 10% | 7.25 | **8.50** | 6.88 | 6.75 | 6.12 | 4.62 | -1.25 |
| 5. Model Ecosystem & Zero-Key / Local | 10% | **9.25** | 2.88 | 8.25 | 8.12 | 7.75 | 5.75 | **+6.38** |
| 6. Action Execution & OS Reliability | 12% | 7.62 | **8.62** | 7.50 | 7.50 | 6.88 | 5.00 | -1.00 |
| 7. Extensibility, MCP, Remote & History | 10% | **9.12** | 4.38 | 7.25 | 7.88 | 5.25 | 4.25 | **+4.75** |
| 8. Overlay / Guide UX & Visual Feedback* | 8% | 8.12 | **9.00** | 7.50 | 6.12 | 5.12 | 5.00 | -0.88 |
| 9. Code Quality, Tests & Rigor | 7% | **7.88** | 7.38 | 6.88 | 7.12 | 6.38 | 5.12 | **+0.50** |
| 10. Packaging, Notarization & Polish | 6% | 8.75 | **9.00** | 5.88 | 6.50 | 5.12 | 3.88 | -0.25 |

### 1d. Per-Auditor 10-Category Raw Scores (`v2.5.1`, Zeus / Official Skydive)

| Category (Wt) | Fable 5.2 | Astra 6.3 | Kimi 2.8 | Neon |
|---|---:|---:|---:|---:|
| 1. Live Voice & Real-Time Streaming UX* (15%) | 6.5 / 9.5 | 7.5 / 9.5 | 7.5 / 9.0 | 7.5 / 9.5 |
| 2. Visual Grounding & Precision* (12%) | 6.0 / 9.0 | 6.5 / 8.5 | 7.5 / 8.5 | 7.0 / 9.0 |
| 3. Safety, Privacy & Fail-Closed Guards* (10%) | 7.5 / 7.0 | 7.5 / 8.0 | 9.0 / 7.0 | 8.5 / 7.5 |
| 4. Speed, Latency & Benchmark Honesty* (10%) | 7.5 / 8.5 | 6.5 / 8.5 | 8.0 / 8.5 | 7.0 / 8.5 |
| 5. Model Ecosystem & Zero-Key / Local (10%) | 9.0 / 2.0 | 9.0 / 2.0 | 9.5 / 4.5 | 9.5 / 3.0 |
| 6. Action Execution & OS Reliability (12%) | 7.0 / 8.5 | 7.5 / 9.0 | 8.0 / 8.5 | 8.0 / 8.5 |
| 7. Extensibility, MCP, Remote & History (10%) | 9.0 / 3.0 | 9.0 / 4.0 | 9.5 / 5.5 | 9.0 / 5.0 |
| 8. Overlay / Guide UX & Visual Feedback* (8%) | 7.5 / 9.0 | 8.5 / 9.0 | 8.5 / 9.0 | 8.0 / 9.0 |
| 9. Code Quality, Tests & Rigor (7%) | 6.5 / 7.0 | 8.0 / 6.5 | 8.5 / 8.0 | 8.5 / 8.0 |
| 10. Packaging, Notarization & Polish (6%) | 8.5 / 9.0 | 9.0 / 9.0 | 9.0 / 9.0 | 8.5 / 9.0 |

### 1e. Latest Verified Notarized Live Metrics (`v2.5.3` / `v2.5.4`)

Raw JSON evidence under [`docs/benchmarks/v2.5.3/`](benchmarks/v2.5.3/) and full history in [`docs/SPEED_SCOREBOARD.md`](SPEED_SCOREBOARD.md) (`Phase P15`):
- **Gemini Live Duplex (`v2.5.3`)**: **`5/5 PASS`** (`gemini-live:gemini-4-live`, `connected=true`, `connect_ms=171.62 ms`, `tool_calls=1` at `888.50 ms`).
- **Live Desktop E2E (`v2.5.3`)**: **`10/10 PASS`** (Calculator `7+5=12` AX-verified `0 → 12`, Guide AC circle, 22-tool MCP, `helperVersion="2.5.3"`, voice E2E `ok=true`).
- **Speed & Idle CPU (`v2.5.3` / `v2.5.4`)**: `liveWarmSummary ttftMs p50=680.56 ms` (`71%` KV-cache hit), `parakeetE2EMs p50=22.76 ms` (`matchRate=1.0`), `whisperWarmMs p50=149.07 ms`, pre-PR `v2.5.4` idle CPU **`1.2%`** (down from **`97.6%`** on `v2.5.3`, `0` `argb32_shade_conic_RGB`/`atan2f` samples).
- **Still Open**: strict chart trough grounding on `deepseek-flash` (`4/5`, `err=255.2 grid / 184.0 px`), `OpenRouter` key rotation / live verification on default `deepseek/deepseek-chat`, and `AppleSpeech` permission (`notDetermined`).

---

## 2. Capability Comparison (Honest Tradeoffs)

| Capability | Official Skydive (macOS; Windows planned) | ⚡ **Zeus v2.6.0** (macOS) | Freefall (macOS) | DeskDive (Cross-OS) | OsmoDive (macOS) | Doppio (macOS) |
|---|---|---|---|---|---|---|
| **Live Continuous Video + Audio Model** | **Native continuous video + audio tokens (leader)** | Motion-gated 2.0 fps Gemini / 1.0 fps OpenAI WS + local 15 fps live / 20 fps default SCK | Preview live mode (~1 fps WS) | Periodic realtime frames / Gemini Live voice+screen | No live video | 20 fps capture prototype |
| **Published OSWorld / Task-Success Benchmark** | **Yes (vendor-published)** | **No (offline mock + microbench + single-chart/single-app probes)** | Published fixture benchmarks (`BENCHMARKS.md`) | Partial | No | Roadmap |
| **Local / Offline Voice & Latency** | Native cloud audio tokens | Whisper warm (`140.6 ms`) + opt-in Parakeet MLX (`19.9 ms` E2E warm on clean clip) + adaptive VAD | Local STT + Live preview | Optional voice | Strong local STT + mic handoff | Duplex prototype |
| **Zero-AI Reflexes & Local Speed** | Native fast loop | `FastCommandRouter`, `DirectSiteRouter`, semantic AX, verified anchors (`0.98 ms` DryRun p50) | Good deterministic commands | Fast Rust capture | Deterministic commands | Prototype |
| **Model Freedom & Uncensored** | **OpenAI-only, plan-gated** | **15 providers** (DeepSeek, OpenAI, Anthropic, Gemini, Venice, OpenRouter, FreeLLMAPI, Ollama/LM Studio, warm Codex/Claude CLIs) | Multi-provider | 5-role routing | Multi-provider | Multi-key API |
| **Privacy & Telemetry** | Cloud audio/video (vendor states no audio/screen retention) | **0 telemetry**, `SCContentFilter` + AX blackouts, incognito/vault shield, local-only socket & Decision 2 guards | Strong privacy + Background mode | Local confirmation | Default-on anonymous PostHog telemetry | Local prototype |
| **Concurrency & Warm CLIs** | Single primary loop | 3-lane `ConcurrentTaskArbiter` (enforced admission + locked AX/CGEvent) + warm Codex/Claude pools (streaming Claude deltas) | Single lane | Single lane | Pioneered warm CLIs & 3-lane arbiter | Single lane |
| **Guide Mode, Ink Overlay & Ecosystem** | Native Ink & spatial UI | Metal Blossom pill, InkDSL, 22-tool MCP, CLI, RemoteDesktop, `.mov` export, SQLite/JSONL replay | Click-through ink, Background mode | MCP/ACP cross-OS | Minimal overlay | Prototype |
| **Distribution & Testing** | Signed/notarized first-party app | Notarized Developer ID `.app`, [current CI results](https://github.com/DansiDanutz/Zeus/actions), CI guards | Unsigned macOS app | Cross-OS binary | Source/dev build | Early repo |

---

## 3. What `v2.5.0` Fixed From the 4-Auditor Review
- **Live multimodal safety & privacy parity**: privacy-filtered AX snapshots in `check`, tracked `.toolCancelled` / `barge-in` preemption, interactive `.confirm`, `AXCloseButton` guard, live secure-field recheck before type/paste, mid-batch luma abort, `ConcurrentTaskArbiter` input lock, audit logging, real `.hangup`/`.glideScroll` hooks, and JSON-safe `ok: false` error reporting.
- **Local-only privacy guarantee**: `ollama`, `lmStudio`, and `demo` configs never silently open cloud Gemini/OpenAI live sockets.
- **Real transport & streaming fixes**: `WarmHTTPTransport.shared` wired into `ProviderFactory`, incremental `StreamCommandDecoder` wired into `WarmClaudeSessionPool.onDelta`, and `liveScreenStream` warmed before live socket start.
- **Parakeet reliability**: bounded readiness wait (`waitUntilReady` / `warmUp`), deferred `prewakeGPU`, per-request timeout + wedged-worker recovery, and `VoiceTranscriber.transcribeWithOutcome`.
- **Benchmark honesty**: removed `fpB = fpA` self-diff, `fastDispatchMs` subtraction, `preDriver` tautology, silent Whisper `"scroll down"` fallback, and chart `2.8`-pt wick giveaway; tightened cancel gate to `250 ms` and chart tolerance to `35.0` grid units (max `4` marks).

## 4. What `v2.5.1–v2.5.8` Closed From Audits & Live E2E Testing
- **Gemini Decision 2 polarity & veto (`v2.5.1`)**: read official `/v1beta/decisions` `"noul"` probability first, dropped inverted `"confidence"` fallback, and preserved `>= 0.70` `prompt_injection_detected` vetoes on malformed responses.
- **Local-only Decision 2 privacy guard (`v2.5.2`)**: enforced `!config.provider.isLocalOnly && config.provider != .demo` across `AgentSession`, `AppController` speech routing, `MCPServer`, and `zeus decide`.
- **Guide-mode Decision 2 annotations (`v2.5.2`)**: mapped `el_<id>` to visual `.callout` annotations in `.guide` mode instead of mutating `.click` dry-run previews, and escalated non-element mutating actions to the Guide planner.
- **Fast-path secure-field safety (`v2.5.2`)**: classified `cmd+v` into `AXSecureTextField` as `.destructive` and fetched live window context for fast-path text/paste/destructive chords without slowing non-text fast commands.
- **Benchmark, prompt & smoke integrity (`v2.5.2`)**: reported requested vs effective fast-path trials separately, dropped silent `0` fallback in PTT timing, tightened `"scroll down"` match verification, aligned `compactLivePrompt` FPS (`2 fps` Gemini / `1 fps` OpenAI), populated `helperVersion` in `refreshReadiness()`, and added opt-in `zeus eval --live-duplex`.
- **Decision 2 multi-step Act & Gemini Live handshake (`v2.5.3`)**: stopped Decision 2 `.act` steps from aborting multi-step goals early, propagated compact history + non-sensitive target labels to subsequent steps, switched Gemini Live setup to `["AUDIO"]` + `outputAudioTranscription` with `outputTranscription` parsing, and surfaced WebSocket close codes/reasons.
- **GPU-composited conic aura & idle/paused CPU fix (`v2.5.4`)**: eliminated `97.6–98.7%` CPU software rasterization (`argb32_shade_conic_RGB` / `atan2f`) by replacing SwiftUI `AngularGradient` + `TimelineView` + `.blur` with `ConicBorderGlowView` (`CAGradientLayer(type: .conic)`), pausing aura/Blossom while paused/occluded, and stopping `ZeusBuddyModel`'s timer in `.waiting` (20 fps ambient / 60 fps flight).
- **Visible live voice text reply card & spoken PCM16 audio probe (`v2.5.5`)**: surfaced Silent-Act and Gemini Live text replies in a scrollable/copyable card under the floating pill, accumulated streaming transcription fragments cleanly with `turnComplete` sealing, added mid-session `onDisconnect` local VAD fallback, and added `live_duplex_audio` (`6/6 PASS` live).
- **Voice pipeline, HUD clipping & live session audit fixes (`v2.5.6`)**: fixed macOS VPIO 4-channel `DiscreteInOrder` `channelMap = [-1]` silence bug in `PCMResampler`/`ParakeetTranscriber` + mono speech forwarding in `LiveSpeechRecognizer`, added `OtherMicMonitor` background audio helper exclusions + baseline diffing, fixed clipped `52pt` HUD / `0pt` `ScrollView` collapse in `CommandBarView`/`OverlayWindowController`, normalized Gemini Live model IDs (`gemini-4-live`), wired `onHangup` on voice `"stop"`, enabled multilingual Whisper `-l auto`, and fixed `zeus doctor` Keychain lookup.
- **Live multimodal full-control parity (`v2.5.7`)**: forwarded `allowDestructiveInNeverMode` into both `SafetyGate.evaluate` sites in `LiveMultimodalCoordinator` and exposed the Control Center toggle under `Review Gate → Never`.
- **Audit high-severity safety fixes, PR #19 hardening & OpenRouter default fix (`v2.5.8`)**: fixed `AXSecureTextField` subrole detection, tokenised destructive shell text checks, out-of-range numeric summary/parser safety, local-only stuck-loop escalation plus fallback restoration on failed escalation, emergency-stop duplex session teardown, coordinated atomic mouse/key release on cancel or `releaseAllHeld()`, innermost-control live batch safety checks, cancellation-aware arbiter waits, loopback/no-proxy pairing enforcement, push-to-talk reservation race, and OpenRouter default model (`deepseek/deepseek-chat`).

## 5. Remaining Honest Gaps vs Official Skydive
1. **No proprietary continuous live-video + raw audio-token foundation model** — third-party Live WebSockets remain gated at `1–2 fps` motion-gated JPEGs rather than native continuous video tokens.
2. **No matched cross-product OSWorld-macOS / multi-step live task-success benchmark** — current `zeus eval` (`4/4`) is explicitly labeled `offline_mock_deterministic`, and PTT STT timings still use clean synthesized `/usr/bin/say` clips rather than noisy-room human speech / WER.
3. **Single cursor/focus across concurrent lanes** — input mutations are serialized safely, and UI state shares one primary session window.
4. **OpenRouter fallback key** on the operator's machine requires rotation or disabling (`HTTP 401`).
