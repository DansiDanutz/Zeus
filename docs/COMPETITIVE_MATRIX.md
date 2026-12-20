# Competitive Matrix & 4-Auditor Independent Baseline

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

---

## 2. Capability Comparison (Honest Tradeoffs)

| Capability | Official Skydive (macOS & Windows) | ⚡ **Zeus v2.5.0** (macOS) | Freefall (macOS) | DeskDive (Cross-OS) | OsmoDive (macOS) | Doppio (macOS) |
|---|---|---|---|---|---|---|
| **Live Continuous Video + Audio Model** | **Native continuous video + audio tokens (leader)** | Motion-gated 2.0 fps Gemini / 1.0 fps OpenAI WS + local 20 fps SCK | Preview live mode (~1 fps WS) | On-demand captures | No live video | 20 fps capture prototype |
| **Published OSWorld / Task-Success Benchmark** | **Yes (vendor-published)** | **No (offline mock + microbench only)** | Community live demos | Partial | No | Roadmap |
| **Local / Offline Voice & Latency** | Native cloud audio tokens | Whisper warm (`143 ms`) + opt-in Parakeet MLX (`20.4 ms` E2E warm on clean clip) + adaptive VAD | Local STT + Live preview | Optional voice | Strong local STT + mic handoff | Duplex prototype |
| **Zero-AI Reflexes & Local Speed** | Native fast loop | `FastCommandRouter`, `DirectSiteRouter`, semantic AX, verified anchors (`2.0 ms` DryRun p50) | Good deterministic commands | Fast Rust capture | Deterministic commands | Prototype |
| **Model Freedom & Uncensored** | **OpenAI-only, plan-gated** | **15 providers** (DeepSeek, OpenAI, Anthropic, Gemini, Venice, OpenRouter, FreeLLMAPI, Ollama/LM Studio, warm Codex/Claude CLIs) | Multi-provider | 5-role routing | Multi-provider | Multi-key API |
| **Privacy & Telemetry** | Cloud audio/video (no retention policy) | **0 telemetry**, `SCContentFilter` + AX blackouts, incognito/vault shield, local-only socket guard | Strong privacy + Background mode | Local confirmation | Default-on anonymous PostHog telemetry | Local prototype |
| **Concurrency & Warm CLIs** | Single primary loop | 3-lane `ConcurrentTaskArbiter` (enforced admission + locked AX/CGEvent) + warm Codex/Claude pools (streaming Claude deltas) | Single lane | Single lane | Pioneered warm CLIs & 3-lane arbiter | Single lane |
| **Guide Mode, Ink Overlay & Ecosystem** | Native Ink & spatial UI | Metal Blossom pill, InkDSL, 22-tool MCP, CLI, RemoteDesktop, `.mov` export, SQLite/JSONL replay | Click-through ink, Background mode | MCP/ACP cross-OS | Minimal overlay | Prototype |
| **Distribution & Testing** | Signed/notarized first-party app | Notarized Developer ID `.app`, **444/444 tests in 74 suites**, CI guards | Unsigned macOS app | Cross-OS binary | Source/dev build | Early repo |

---

## 3. What `v2.5.0` Fixed From the 4-Auditor Review
- **Live multimodal safety & privacy parity**: privacy-filtered AX snapshots in `check`, tracked `.toolCancelled` / `barge-in` preemption, interactive `.confirm`, `AXCloseButton` guard, live secure-field recheck before type/paste, mid-batch luma abort, `ConcurrentTaskArbiter` input lock, audit logging, real `.hangup`/`.glideScroll` hooks, and JSON-safe `ok: false` error reporting.
- **Local-only privacy guarantee**: `ollama`, `lmStudio`, and `demo` configs never silently open cloud Gemini/OpenAI live sockets.
- **Real transport & streaming fixes**: `WarmHTTPTransport.shared` wired into `ProviderFactory`, incremental `StreamCommandDecoder` wired into `WarmClaudeSessionPool.onDelta`, and `liveScreenStream` warmed before live socket start.
- **Parakeet reliability**: bounded readiness wait (`waitUntilReady` / `warmUp`), deferred `prewakeGPU`, per-request timeout + wedged-worker recovery, and `VoiceTranscriber.transcribeWithOutcome`.
- **Benchmark honesty**: removed `fpB = fpA` self-diff, `fastDispatchMs` subtraction, `preDriver` tautology, silent Whisper `"scroll down"` fallback, and chart `2.8`-pt wick giveaway; tightened cancel gate to `250 ms` and chart tolerance to `35.0` grid units (max `4` marks).

## 4. Remaining Honest Gaps vs Official Skydive
1. **No proprietary continuous live-video + raw audio-token foundation model** — third-party Live WebSockets remain gated at `1–2 fps` motion-gated JPEGs rather than native continuous video tokens.
2. **No matched cross-product OSWorld-macOS / multi-step live task-success benchmark** — current `zeus eval` (`4/4`) is explicitly labeled `offline_mock_deterministic`, and PTT STT timings still use clean synthesized `/usr/bin/say` clips rather than noisy-room human speech / WER.
3. **Single cursor/focus across concurrent lanes** — input mutations are serialized safely, and UI state shares one primary session window.
4. **OpenRouter fallback key** on the operator's machine requires rotation or disabling (`HTTP 401`).
