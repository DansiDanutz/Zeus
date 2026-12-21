# Zeus Speed Scoreboard (Skydive Architecture Benchmark Log)

## v2.6.1 release results

[Release v2.6.1](https://github.com/DansiDanutz/Zeus/releases/tag/v2.6.1) · [Source at `2561bd0`](https://github.com/DansiDanutz/Zeus/tree/2561bd029ceae24ae1c267a1f7a9b7c249c50d38) · [CI on the tagged commit](https://github.com/DansiDanutz/Zeus/actions/runs/50708521158)

All **4 Medium (`M-01`–`M-04`)** and **8 Low (`L-01`–`L-08`)** findings from the December 21 `v2.6.0` full audit plus both Codex P2 review findings are closed, signed, Apple-notarized (`673b7cfc-5da2-440f-a7b3-bf999b0cb91e`), stapled, Gatekeeper-accepted, and live-verified.

| Check | Result | Evidence |
| --- | --- | --- |
| Swift tests | **612/612** across **94 suites** (incl. Codex P2 regressions) | ThreadSanitizer **610/610** (0 races) prior to final 2-test follow-up |
| Line coverage (all SwiftPM modules) | **71.03% overall** (`61.70%` region) | `ZeusCore` **84.25%** · `ZeusMCP` **77.98%** · `ZeusBrain` **75.16%** · `ZeusDesktop` **70.19%** · `ZeusUI` **70.03%** · `ZeusVoice` **48.36%** |
| [Packaged offline eval](benchmarks/v2.6.1/offline_eval.json) | **4/4 PASS** (`offline_mock_deterministic`) | `steering_cancel_latency=7.16 ms` · `semantic_ax_zero_vlm` `planner_calls=0` · `verified_anchor_zero_vlm` `planner_calls=0` |
| [Packaged fast-path bench (5 trials)](benchmarks/v2.6.1/offline_bench.json) | **2.63 ms p50 / 4.17 ms p95** | Total step **4.47 ms p50 / 5.02 ms p95** · speculative voice guard `7/7` reuse, `3/3` discard |
| Installed notarized bundle (`--smoke-test`) | **`ok: true`**, `ver: 2.6.1`, `helperVer: 2.6.1`, `liveReady: true` | Ad-hoc re-signed copy also passed in `6.14 s` (exit `0`), fixing M-02 |
| Idle CPU / GPU conic check | **3.6% CPU** (`PID 51284`, 94 MB RSS) | **0** `argb32_shade_conic_RGB` / `atan2f` samples in 3s `sample` |
| Live doctor (`--provider openrouter --ping`) | **READY** (`2115 ms`) | Fallback `deepseek/deepseek-chat` preserved · Ollama 8 models · FreeLLMAPI 399 models |
| Live hardware audio (`audio_hw_vpio_capture`) | **PASS** (`Brio 500`, 48 kHz 4ch VPIO) | `audio_hw_whisper_e2e` requires recorded `ZEUS_SPEECH_FIXTURE` WAV (unverified) |
| Live Gemini duplex socket (`live_duplex_socket`) | **PASS** (`gemini-live:gemini-4-live`) | Connect **`112.9 ms`**, first event **`348.9 ms`**, tool call **`877.0 ms`**; `live_duplex_audio` requires `ZEUS_DUPLEX_FIXTURE` WAV |

### 4-Auditor Blind Re-Score Summary (`v2.6.1` — Each Auditor in Part)

Full 10-category per-auditor tables in [`COMPETITIVE_MATRIX.md`](COMPETITIVE_MATRIX.md#0-current-4-auditor-blind-consensus--per-auditor-breakdown-v261--2561bd0) and raw JSON in [`benchmarks/v2.6.1/four_auditor_scores.json`](benchmarks/v2.6.1/four_auditor_scores.json).

| Product | Fable 5.2 (Ov / Core) | Astra 6.3 (Ov / Core) | Kimi 2.8 (Ov / Core) | Neon (Ov / Core) | **4-Model Mean (Ov / Core)** |
| --- | ---: | ---: | ---: | ---: | ---: |
| **Zeus `v2.6.1`** | **79.98** / 75.16 | **86.06** / 83.18 | **84.89** / 81.02 | **86.77** / 83.65 | **84.42 / 80.75** |
| **Official Skydive** | 77.92 / **88.20** | 81.78 / **93.56** | 77.22 / **88.56** | 77.60 / **87.09** | **78.63 / 89.35** |
| **Freefall** | 70.90 / 71.71 | 76.59 / 75.62 | 72.14 / 71.35 | 73.98 / 73.75 | 73.40 / 73.11 |
| **DeskDive** | 67.71 / 65.11 | 80.74 / 78.64 | 69.49 / 64.09 | 74.60 / 71.02 | 73.13 / 69.72 |
| **OsmoDive** | 59.65 / 57.18 | 70.38 / 73.16 | 62.35 / 59.64 | 63.59 / 63.25 | 63.99 / 63.31 |
| **Doppio** | 47.95 / 47.91 | 73.75 / 73.69 | 48.70 / 49.27 | 67.24 / 70.40 | 59.41 / 60.32 |

---

## v2.6.0 release results

[Release v2.6.0](https://github.com/DansiDanutz/Zeus/releases/tag/v2.6.0) · [Source at 4c217e4](https://github.com/DansiDanutz/Zeus/tree/4c217e4c3d90d2369096073c4891527e93f3a2a3) · [CI on the tagged commit](https://github.com/DansiDanutz/Zeus/actions/runs/50701321991)

### December 21 audit and release measurements

The [audit scorecard](COMPETITIVE_MATRIX.md#v260-audit-scorecard) covers the same source tree. These are separate runs with different binaries and trial counts. The timing difference does not establish a performance change.

| Measure | Full audit | Release verification |
| --- | ---: | ---: |
| Swift tests | 591/591 | 591/591 |
| ThreadSanitizer warnings | 0 | 0 |
| Offline evaluation | 4/4 | 4/4 |
| Overall line / region coverage | 69.93% / 60.28% | 70.90% / 61.01% |
| ZeusUI line coverage | 70.07% | 70.56% |
| ZeusCore line coverage | 83.91% | 83.93% |
| First action p50 / p95 | 4.58 / 7.04 ms | 4.47 / 9.93 ms |
| Timing sample | Debug CLI, 3 trials | Signed CLI, 5 trials |
| Packaged smoke | Failed on ad-hoc build | Passed on notarized ZIP |

**Packaging caveat (M-02).** The audit's ad-hoc build succeeded on retry. Its startup check then timed out during a Keychain read and returned a false JSON result with exit code zero. The package script detected the failure. The release run passed on its host. The audit did not repeat notarization or live hardware and cloud tests. ZeusVoice had the lowest audited line coverage at 46.48%.

### Release run and raw evidence

The linked CI job used three debug CLI benchmark trials. The five-trial measurements below and the extended stress tests came from separate local runs.

The signed Apple silicon app’s bundled CLI ran these checks locally on December 21, 2026 UTC. The evaluator uses deterministic mocks. The fast path uses a dry-run driver and the speculative voice probe uses a mock planner. Five trials give a small sample. These timings exclude live providers, microphone input and speech latency.

| Packaged check | Result |
| --- | --- |
| [Offline evaluation](benchmarks/v2.6.0/offline_eval.json) | 4/4 passed, covering steering cancellation, semantic accessibility, verified anchors and safety guards |
| [Fast path](benchmarks/v2.6.0/offline_bench.json) | First action 4.47 ms p50 / 9.93 ms p95 · total step 5.67 ms p50 / 11.32 ms p95 |
| Speculative voice probe | 7/7 compatible results reused · 3/3 negated results discarded · 0 early input calls |

Run from the directory containing the extracted app bundle.

```sh
Zeus.app/Contents/Helpers/zeus eval --json
Zeus.app/Contents/Helpers/zeus bench --trials 5 --json
```

All **591 tests in 93 suites** passed with coverage and again under ThreadSanitizer with zero warnings. A separate local seeded run completed 25,000 iterations. All ten repeats of 31 desktop, task and live-session tests passed.

| SwiftPM production sources | Line coverage | Region coverage | Line target |
| --- | ---: | ---: | ---: |
| Overall (95 files) | 70.90% | 61.01% | 80% |
| ZeusCore (22 files) | 83.93% | 74.16% | 80% |
| ZeusUI (14 files) | 70.56% | 53.02% | 70% |

Coverage includes production files in the SwiftPM test export. The overall target remains open. See the [competitive matrix](COMPETITIVE_MATRIX.md) for the historical v2.5.1 scores.

## Historical live measurements

Measured on macOS Sequoia/Darwin (`2560x1440` logical / Retina 2x ultrawide, Apple Silicon) using `~/Applications/Zeus.app/Contents/MacOS/Zeus --benchmark-speed --live --trials 10` with `DryRunInputDriver` and isolated temp audit/session storage against live `deepseek/deepseek-flash`.

---

## Phase Summary Table

| Phase | Config / Highlight | Fast-Path p50 / p95 | Warm `cap` p50 | Warm `TTFT` p50 / p95 | Warm `first_action` p50 / p95 | Warm `step` p50 / p95 | Mean In Tokens | Multi-Turn Turn-4 Cache Hit |
| :--- | :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| **P0** *(baseline on `4a13123`)* | `1920px`, `grid=true`, `URLSession.shared`, `detail="high"`, stateless | 0.7 ms / 1.3 ms | 222.5 ms | 1208 ms / 2811 ms | 1554 ms / 3127 ms | 1630 ms / 3205 ms | 2092 in (39% cached) | **12%** (256 / 2189) |
| **P1** *(Fast Actor + Warm H2)* | `1280px q=0.72`, `grid=false`, `WarmHTTPTransport`, `detail="auto"`, `max_tokens=512`, compact prompt | 0.7 ms / 1.0 ms | **2.4 ms** | **877 ms / 1240 ms** | **991 ms / 1354 ms** | **1070 ms / 1432 ms** | **1330 in** (79% single-turn cached) | **9%** (128 / 1427) |
| **P2** *(Append-Only KV-Cache)* | Append-only multimodal prefix (`≤3` prior + `1` current), single-encode reuse, Anthropic `ephemeral` | 0.7 ms / 0.9 ms | **2.2 ms** | **838 ms / 1587 ms** | **953 ms / 1687 ms** | **1029 ms / 1764 ms** | **1330 in** (84% single-turn cached) | **75%** (3456 / 4610) |
| **P3** *(20fps Ring + Event Clock)* | `160x100` vDSP luma diff (`0.0041ms`), lazy JPEG (`2.2ms`), reactive settle & `prefetchedNextFrame` | 0.7 ms / 0.9 ms | **2.3 ms** (`0ms` prefetch) | **747 ms / 2643 ms** | **869 ms / 2762 ms** (multi step2: **867ms**) | **896 ms / 2787 ms** (multi step2: **982ms**) | **1448 in** (81% single-turn cached) | **76%** (3840 / 5082) |
| **P4** *(Speculative Voice + Parallel PTT)* | Stable 2-decode clause pre-fetch (`100%` hit, `45.9ms` parked→act), late-negation discard, parallel PTT capture | 0.7 ms / 1.2 ms | **2.4 ms** | **843 ms / 1154 ms** | **952 ms / 1272 ms** *(parked: **45.9ms**)* | **981 ms / 1297 ms** | **1448 in** (82% single-turn cached) | **76%** (3840 / 5082) |
| **P5** *(Warm Whisper + 960px + OCR + Drawing)* | Warm `whisper-server` (`149ms` p50), `960px q=0.65` non-grid, bounded AX (`25`), delta turns, OCR fast-path, `draw_circle`/`draw_arc`/`draw_path` | 0.8 ms / 1.0 ms *(PTT: **152ms**)* | **4.7 ms** (`0ms` prefetch) | **756 ms / 1011 ms** | **876 ms / 1119 ms** *(real PTT: **1147ms / 1393ms**)* | **897 ms / 1142 ms** *(multi step2: **1003ms**)* | **1305 in** (81% single-turn cached) | **76%** (3200 / 4204) |
| **P6** *(Semantic AX/OCR + Duplex Socket + CLI Runners + 5 trials)* | `@"target"` Semantic AX/OCR (`33.7ms`/`44.9ms`), `codex`/`claude` CLI runners, Gemini/OpenAI live WebSocket + Dexter-1 `/ws` client, AX background typing | 1.0 ms / 2.0 ms *(PTT: **119ms**)* | **4.8 ms** (`0ms` prefetch) | **768 ms / 881 ms** | **876 ms / 973 ms** *(real PTT: **951ms / 1128ms**)* | **902 ms / 995 ms** *(multi step2: **876ms**)* | **1350 in** (72% single-turn cached) | **76%** (3328 / 4372) |
| **P7** *(VPIO AEC + HUD Ghost + Mid-Batch Guard + Mouse Speed + Close Guard + 5 trials)* | Apple VPIO AEC (`enableHardwareAEC`), HUD ghost passthrough, 4x4 mid-batch guard (`0.004ms`), `MouseSpeed` glide, `AXCloseButton` hit-test (`2.92ms` safety), 3-turn refused stop, Live PCM player | 0.8 ms / 2.7 ms *(PTT: **125ms**)* | **3.2 ms** (`0ms` prefetch) | **778 ms / 1029 ms** | **869 ms / 1106 ms** *(real PTT: **1077ms / 2008ms**)* | **886 ms / 1130 ms** *(multi step2: **913ms**)* | **1309 in** (76% single-turn cached) | **76%** (3200 / 4208) |
| **P8** *(In-Flight Cancel + Tri-Regime VAD + 0-VLM AX/Anchor + 4-Edge Chart Grid & Eval Harness + 5 trials)* | True HTTP/CLI stream cancel (`17.6–25.6ms` steer), `520/720/1200ms` VAD + `.skydiveFast()`, 0-VLM Semantic AX (`7.0ms`) & Verified Anchor (`51.6ms`), 4-edge grid + `zeus eval` (`claudecode` **3.6–7.2px**, `deepseek` **10.8–16.7px**), Codex CUA lockdown | **0.7 ms / 1.4 ms** *(PTT: **121ms**)* | **4.5 ms** (`0ms` prefetch) | **681 ms / 1350 ms** | **777 ms / 1468 ms** *(real PTT: **991ms / 1066ms**)* | **805 ms / 1493 ms** *(multi step2: **900ms**)* | **1309 in** (**84%** single-turn cached) | **76%** (3200 / 4208) |
| **P9** *(Codex Isolation + Wick Prompt + LiveSpeech Fixes + Notch Safe-Area + `--audio-hw` + 5 trials)* | Codex config/rules isolation (`4.86s`, **1.3–1.4px**), wick-tip prompt (`sonnet` **0.0px**, `deepseek` **14.4–14.7px**), `.skydiveFast()` reset + VPIO fix, notch `safeAreaInsets.top`, `Brio 500` VPIO HW check | **0.6 ms / 1.4 ms** *(PTT: **124ms**)* | **3.7 ms** (`0ms` prefetch) | 948 ms / 1321 ms *(min 716ms)* | 1095 ms / 1427 ms *(real PTT: **1027ms / 1214ms**)* | 1117 ms / 1453 ms *(min 867ms)* | **1002 in** (59% single-turn cached) | **76%** (2176 / 2870) |
| **P10** *(Whisper Metal Prime + OpenAI `/v1/responses` + Ollama ROI Grounder + `os_then_vlm` Verifier + 5 trials)* | Whisper 1st-utterance **`132.8ms`** (`6/6` audio-hw), `OpenAIResponsesClient`, warm Ollama `qwen3-vl:8b` grounder (**475ms**, **28.3px**), `VisualActionVerifier`, **0.0px** DeepSeek/Sonnet Peak | **1.0 ms / 1.4 ms** *(first STT: **132.8ms**)* | **6.9 ms** (`0ms` prefetch) | **670 ms / 971 ms** | **824 ms / 1097 ms** *(real PTT: **1059ms / 1258ms**)* | **850 ms / 1121 ms** *(multi step2: **1076ms**)* | **1257 in** (65% single-turn cached) | **75%** (2944 / 3921) |
| **P11** *(Cold-Start Guard + Live Verifier/Responses Evals + In-App `--voice-e2e-test`)* | `LocalROIGrounder.isModelWarm`/`warmup`/`skipIfCold`, `response.failed` guard, **`6/6` `--audio-hw` (`122.2ms` STT)**, **`7/7` `--local-grounder`**, **`ok:true` `--voice-e2e-test`**, **`198/198` tests** | — *(voice E2E: **122.5ms** STT)* | — | — *(Ollama `/v1/responses` step2: **330ms**)* | — | — | — | — |

---

## Phase P0 — Unmodified Stateless v2 Baseline

- **Base Commit**: `4a13123` + P0 `LatencyTrace` instrumentation (`2026-12-18`)
- **Command**: `~/Applications/Zeus.app/Contents/MacOS/Zeus --benchmark-speed --live --trials 10 --grid`
- **Model / Capture**: `deepseek/deepseek-flash`, `streamCmds=true`, `grid=true`, `LiveScreenStream (1920px)`
- **Local Micro-Benchmarks**:
  - `CoordinateNormalizer` (10,000 resolves): `0.05 ms` (`0.0000 ms/resolve`)
  - `ActionParser` flat-point (2,000 parses): `6.14 ms` (`0.0031 ms/parse`)
  - `ScreenCaptureKit` cold (`1920x810`, `296.4 KB`): `193.85 ms`
  - `LiveScreenStream` warm (`5` samples): `p50=214.3 ms | p95=223.5 ms`
  - `Apple Vision OCR` (`46` tokens): `144.53 ms`
- **Live Cold Turn**:
  - `capture=9.4ms | reqBuild=0.0ms | ttft=1256ms | first_action=1393ms | safety=0.1ms | dispatch=0.0ms | settle=53.4ms | total=1478.5ms`
  - `tokens`: `in=2096 cached=128 (6%) out=5`
- **Live Warm Trials (`10/10 ok`)**:
  - `ttft`: `p50=1208 ms | p95=2811 ms | min=982 | max=3824`
  - `first_action`: `p50=1554 ms | p95=3127 ms | min=1289 | max=4138`
  - `total_step`: `p50=1630 ms | p95=3205 ms | min=1366 | max=4215`
  - `stages p50`: `cap=222.5ms | diff=0.00ms | enc=0.0ms | build=0.0ms | safety=0.20ms | disp=0.0ms | settle=52.1ms`
  - `tokens mean`: `in=2092 cached=819 (39%) out=5`
- **Multi-Turn KV-Cache Probe (`4` sequential turns)**:
  - `step 1`: `ttft=1366ms | first=1663ms | settle=51ms | total=1737ms | in=2144 cached=128 (6%) out=5`
  - `step 2`: `ttft=1732ms | first=2057ms | settle=51ms | total=2132ms | in=2163 cached=256 (12%) out=5`
  - `step 3`: `ttft=1116ms | first=1516ms | settle=53ms | total=1595ms | in=2176 cached=256 (12%) out=5`
  - `step 4`: `ttft=1234ms | first=1600ms | settle=0ms | total=1600ms | in=2189 cached=256 (12%) out=28`
- **Key Bottlenecks Observed**:
  1. `cap p50 = 222.5 ms` (`LiveScreenStream` re-capturing/encoding `1920px` + synchronous `CoordinateGridOverlay` grid drawing inside `chatPayload` on every step).
  2. `first_action p50 = 1554 ms` (`> 2x` slower than Skydive's ~500-700 ms Fast range), with ~2092 input tokens per request (`detail: "high"`, `1920px`, verbose prompt).
  3. Multi-turn KV-cache hit plateaus at **12%** (`256` tokens) because requests are stateless single-turn messages with changing prompt prefixes.

---

## Phase P1 — Compact Fast Actor + Warm HTTP/2 + Non-UI Bugfix Ports

- **Command**: `~/Applications/Zeus.app/Contents/MacOS/Zeus --benchmark-speed --live --trials 10`
- **Model / Capture**: `deepseek/deepseek-flash`, `streamCmds=true`, `grid=false`, `LiveScreenStream (1280px q=0.72)`, `detail="auto"`, `max_tokens=512`, `WarmHTTPTransport`
- **Local Micro-Benchmarks**:
  - `CoordinateNormalizer` (10,000 resolves): `0.04 ms`
  - `ActionParser` flat-point (2,000 parses): `5.97 ms`
  - `ScreenCaptureKit` cold (`1280x540`, `147.2 KB`): `209.53 ms` (`-50%` bytes vs P0)
  - `LiveScreenStream` warm post-barrier (`5` samples): `p50=201.5 ms | p95=214.4 ms`
  - `Apple Vision OCR` (`5` tokens): `96.58 ms`
- **Fast-Path Router (`10` trials)**: `first_action p50=0.7 ms | p95=1.0 ms`
- **Live Cold Turn**:
  - `capture=5.6ms | reqBuild=0.0ms | ttft=926ms | first_action=1082ms | safety=0.1ms | dispatch=0.0ms | settle=51.7ms | total=1172.9ms`
  - `tokens`: `in=1334 cached=0 (0%) out=5`
- **Live Warm Trials (`10/10 ok`)**:
  - `ttft`: `p50=877 ms | p95=1240 ms | min=711 | max=1317` (`-27%` p50, `-56%` p95 vs P0)
  - `first_action`: `p50=991 ms | p95=1354 ms | min=791 | max=1401` (`-36%` p50, `-57%` p95 vs P0)
  - `total_step`: `p50=1070 ms | p95=1432 ms | min=869 | max=1478` (`-34%` p50, `-55%` p95 vs P0)
  - `stages p50`: `cap=2.4ms | diff=0.00ms | enc=0.0ms | build=0.0ms | safety=0.21ms | disp=0.0ms | settle=52.4ms`
  - `tokens mean`: `in=1330 cached=1050 (79%) out=5` (`-36%` prompt tokens vs P0)
- **Multi-Turn KV-Cache Probe (`4` sequential turns)**:
  - `step 1`: `ttft=706ms | first=792ms | settle=53ms | total=872ms | in=1382 cached=128 (9%) out=5`
  - `step 2`: `ttft=1087ms | first=1383ms | settle=53ms | total=1461ms | in=1401 cached=128 (9%) out=5`
  - `step 3`: `ttft=1002ms | first=1334ms | settle=53ms | total=1416ms | in=1414 cached=128 (9%) out=5`
  - `step 4`: `ttft=806ms | first=1201ms | settle=0ms | total=1201ms | in=1427 cached=128 (9%) out=32`
- **Next Target Bottlenecks (for P2 & P3)**:
  1. Multi-turn KV-cache is still stateless (`9%` hit on steps 2–4) → addressed in **P2** (`AppendOnlyTurn`).
  2. Multi-step `invalidateCachedFrame()` barrier adds ~`201.5 ms` fallback capture penalty between steps → addressed in **P3** (20 fps raw ring + lazy JPEG + `waitForSettledFrame`).

---

## Phase P2 — Append-Only Multimodal History for DeepSeek KV-Cache Reuse

- **Command**: `~/Applications/Zeus.app/Contents/MacOS/Zeus --benchmark-speed --live --trials 10`
- **Model / Config**: `deepseek/deepseek-flash`, `AppendOnlyTurn` (max `3` prior + `1` current = `4` hot images), byte-identical system + prior messages, single-encode JPEG reuse
- **Live Cold Turn**:
  - `capture=4.6ms | reqBuild=0.1ms | ttft=878ms | first_action=1057ms | safety=0.2ms | dispatch=0.0ms | settle=53.2ms | total=1148.8ms`
  - `tokens`: `in=1334 cached=768 (58%) out=5`
- **Live Warm Trials (`10/10 ok`)**:
  - `ttft`: `p50=838 ms | p95=1587 ms | min=614 | max=2010`
  - `first_action`: `p50=953 ms | p95=1687 ms | min=758 | max=2113`
  - `total_step`: `p50=1029 ms | p95=1764 ms | min=836 | max=2191`
  - `stages p50`: `cap=2.2ms | diff=0.00ms | enc=0.0ms | build=0.0ms | safety=0.18ms | disp=0.0ms | settle=52.4ms`
  - `tokens mean`: `in=1330 cached=1114 (84%) out=5`
- **Multi-Turn KV-Cache Probe (`4` sequential turns)**:
  - `step 1`: `ttft=870ms | first=958ms | settle=53ms | total=1034ms | in=1382 cached=768 (56%) out=5`
  - `step 2`: `ttft=1153ms | first=1465ms | settle=53ms | total=1544ms | in=2458 cached=1280 (52%) out=5`
  - `step 3`: `ttft=1086ms | first=1387ms | settle=52ms | total=1469ms | in=3534 cached=2432 (69%) out=5`
  - `step 4`: `ttft=1318ms | first=1634ms | settle=0ms | total=1634ms | in=4610 cached=3456 (75%) out=23`
- **Observed Result**: Turn-4 KV-cache hit jumped from **9% → 75%** (`+66 pp`), hitting the P2 stretch gate cleanly. Steps 2–4 still carry `~300ms` capture/barrier gap (`LiveScreenStream.invalidateCachedFrame` sleeps 120ms + 100ms cold SCK fallback = `212.9ms` p50), targeted directly in **P3**.

---

## Phase P3 — Local Event Clock, 20 fps Raw Ring & Lazy JPEG Encoding

- **Command**: `~/Applications/Zeus.app/Contents/MacOS/Zeus --benchmark-speed --live --trials 10`
- **Model / Config**: `deepseek/deepseek-flash`, `LiveScreenStream (ring=16, 20fps RawFrameSample)`, Accelerate/vDSP `160x100` luma diff, reactive continuation waiters, `FrameSettleEvaluator`, lazy JPEG (`q=0.72`)
- **Local Micro-Benchmarks**:
  - `CoordinateNormalizer` (10,000 resolves): `0.04 ms`
  - `ActionParser` flat-point (2,000 parses): `6.82 ms`
  - `ScreenCaptureKit` cold (`1280x540`, `145.5 KB`): `184.31 ms`
  - `LiveScreenStream` warm post-barrier (`5` samples): **`p50=89.6 ms | p95=90.3 ms`** (`-58%` vs P2's `212.9 ms`)
  - `FrameLumaFingerprint 160x100 diff` (Accelerate/vDSP): **`0.0041 ms/diff`** (gate `< 0.5 ms`)
  - `Lazy JPEG encode (q=0.72)`: **`2.36 ms`**
  - `Apple Vision OCR` (`5` tokens): `57.20 ms`
- **Fast-Path Router (`10` trials)**: `first_action p50=0.7 ms | p95=0.9 ms`
- **Live Cold Turn**:
  - `capture=2.4ms | reqBuild=0.1ms | ttft=1140ms | first_action=1359ms | safety=0.2ms | dispatch=0.0ms | settle=0.0ms | total=1394.3ms`
  - `tokens`: `in=1452 cached=256 (18%) out=5`
- **Live Warm Trials (`10/10 ok`)**:
  - `ttft`: `p50=747 ms | p95=2643 ms | min=658 | max=3864` (`-38%` p50 vs P0)
  - `first_action`: `p50=869 ms | p95=2762 ms | min=786 | max=3936` (`-44%` p50 vs P0)
  - `total_step`: **`p50=896 ms | p95=2787 ms | min=811 | max=3962`** (`-45%` p50 vs P0; `< 900 ms` total step!)
  - `stages p50`: `cap=2.3ms | diff=2.16ms | enc=2.2ms | build=0.0ms | safety=0.15ms | disp=0.0ms | settle=0.0ms`
  - `tokens mean`: `in=1448 cached=1178 (81%) out=5`
- **Multi-Turn KV-Cache Probe (`4` sequential turns)**:
  - `step 1`: `ttft=1942ms | first=1995ms | settle=87ms | total=2109ms | in=1500 cached=256 (17%) out=5`
  - `step 2`: `ttft=791ms | first=867ms | settle=90ms | total=982ms | in=2694 cached=1408 (52%) out=5`
  - `step 3`: `ttft=864ms | first=976ms | settle=87ms | total=1087ms | in=3888 cached=2688 (69%) out=5`
  - `step 4`: `ttft=1333ms | first=1601ms | settle=0ms | total=1601ms | in=5082 cached=3840 (76%) out=29`
- **Observed Result**: Multi-turn post-action step 2 dropped from **`1465ms → 867ms` first action** and **`1544ms → 982ms` total step** (`settle=87-90ms`), with **76%** Turn-4 cache reuse.

---

## Phase P4 — Speculative Partial-Transcript Pre-Fetch & Parallel PTT Capture

- **Command**: `~/Applications/Zeus.app/Contents/MacOS/Zeus --benchmark-speed --live --trials 10`
- **Architecture**: `StablePartialClauseDetector` (2 consecutive partials `≥ 3` words / `≥ 12` chars, zero trailing hesitation/negation), `SpeculativeTranscriptGuard.isFinalCompatible`, `AgentSession.prepareSpeculativePlan` (structurally isolated from `DesktopInputDriver`), frame-epoch + `2500ms` TTL validation, and parallel `async let` capture underneath `VoiceTranscriber.transcribe`.
- **Local Micro-Benchmarks**:
  - `CoordinateNormalizer` (10,000 resolves): `0.04 ms`
  - `ActionParser` flat-point (2,000 parses): `6.52 ms`
  - `ScreenCaptureKit` cold (`1280x540`, `160.1 KB`): `179.52 ms`
  - `LiveScreenStream` warm post-barrier (`5` samples): `p50=90.0 ms | p95=91.6 ms`
  - `FrameLumaFingerprint 160x100 diff`: `0.0040 ms/diff`
  - `Lazy JPEG encode (q=0.72)`: `2.33 ms`
  - `Apple Vision OCR` (`14` tokens): `54.94 ms`
- **Fast-Path Router (`10` trials)**: `first_action p50=0.7 ms | p95=1.2 ms | max=1.3 ms`
- **Speculative Partial Pre-Fetch (`10` cases + live probe)**:
  - `pre_final_dispatches`: **`0`** (zero input before final utterance)
  - `reuse_hits`: **`7/7 (100%)`** on compatible finals (mean `21.1 ms` offline, **`45.9 ms` `live_parked_to_action`** against real DeepSeek parked plan)
  - `negated_discards`: **`3/3 (100%)`** late-negation / pivot rejection (`"actually cancel"`, `"no wait don't"`, `"never mind stop"`)
- **Live Cold Turn**:
  - `capture=3.3ms | reqBuild=0.1ms | ttft=1621ms | first_action=1760ms | safety=0.2ms | dispatch=0.0ms | settle=0.0ms | total=1794.2ms` (`in=1452 cached=384 [26%] out=5`)
- **Live Warm Trials (`10/10 ok`)**:
  - `ttft`: `p50=843 ms | p95=1154 ms | min=673 | max=1269` (`-59%` p95 vs P0's `2811 ms`)
  - `first_action`: `p50=952 ms | p95=1272 ms | min=744 | max=1355` (`-39%` p50, **`-59%` p95** vs P0's `1554 ms / 3127 ms`)
  - `total_step`: `p50=981 ms | p95=1297 ms | min=773 | max=1379` (`-40%` p50, **`-60%` p95** vs P0's `1630 ms / 3205 ms`)
  - `stages p50`: `cap=2.4ms | diff=1.97ms | enc=2.4ms | build=0.0ms | safety=0.17ms | disp=0.0ms | settle=0.0ms`
  - `tokens mean`: `in=1448 cached=1190 (82%) out=5`
- **Multi-Turn KV-Cache Probe (`4` sequential turns)**:
  - `step 1`: `ttft=928ms | first=1021ms | settle=87ms | total=1132ms | in=1500 cached=512 (34%) out=5`
  - `step 2`: `ttft=923ms | first=1025ms | settle=90ms | total=1138ms | in=2694 cached=1408 (52%) out=5`
  - `step 3`: `ttft=939ms | first=1032ms | settle=89ms | total=1145ms | in=3888 cached=2688 (69%) out=5`
  - `step 4`: `ttft=1015ms | first=1213ms | settle=0ms | total=1213ms | in=5082 cached=3840 (76%) out=29`

---

## Phase P5 — Warm Resident Whisper Server, 960px Fast Actor, Unchanged Delta Turns, OCR Fast-Path & Smooth Skydive Drawing

- **Command**: `~/Applications/Zeus.app/Contents/MacOS/Zeus --benchmark-speed --live --trials 10`
- **Model / Config**: `deepseek/deepseek-flash`, warm loopback `whisper-server` (`ggml-large-v3-turbo-q5_0.bin`, `-t 6 -l en -bs 1 -bo 1 -ac 512`), `960px q=0.65` lazy non-grid Fast Actor (`1280px` preserved for grid/chart/drawing), bounded AX (`25` elements / `240` visits / `20 ms`), unchanged-screen delta turns (`omitImageBecauseUnchanged`), local exact `VisionOCREngine` fast-path (`fast-path-ocr`), and smooth `draw_path`/`draw_circle`/`draw_arc`/`stroke` input actions.
- **Local Micro-Benchmarks**:
  - `CoordinateNormalizer` (10,000 resolves): `0.04 ms` (`0.0000 ms/resolve`)
  - `ActionParser` flat-point (2,000 parses): `6.03 ms` (`0.0030 ms/parse`)
  - `ScreenCaptureKit` cold (`1280x540`, `154.2 KB`): `159.85 ms`
  - `LiveScreenStream` warm (`5` samples): `p50=91.1 ms | p95=92.0 ms`
  - `FrameLumaFingerprint 160x100 diff`: `0.0043 ms/diff`
  - `Lazy JPEG encode (q=0.72)`: `2.10 ms`
  - `Apple Vision OCR` (`3` tokens): `67.78 ms`
  - `AX bounded snapshot` (`21` elements): `37.22 ms`
- **Fast-Path Router (`10` trials)**: `first_action p50=0.8 ms | p95=1.0 ms | max=1.1 ms` | `total_step p50=0.8 ms | p95=1.0 ms | max=1.1 ms`
- **Speculative Partial Pre-Fetch (`10` cases + live probe)**:
  - `pre_final_dispatches`: **`0`** | `reuse_hits`: **`7/7 (100%)`** (`23.1 ms` mean, **`52.6 ms` `live_parked_to_action`**) | `negated_discards`: **`3/3`**
- **Real Whisper PTT Bench (warm server, `ggml-large-v3-turbo-q5_0.bin`, `10` trials)**:
  - `whisper_warm`: **`p50=149 ms | p95=156 ms | min=143 | max=180`** (down from ~`2,390 ms` cold CLI spawn)
  - `fast_path_ptt`: **`p50=152 ms | p95=170 ms | min=144 | max=181`** (`heard="Scroll down."`)
  - `live_vlm_ptt`: **`p50=1147 ms | p95=1393 ms | min=1017 | max=1442`** (`heard="Click near the center of the top menu bar"`) — clears real-audio `<= 1.2s p50 / <= 1.6s p95` gate
- **Live Cold Turn**:
  - `capture=5.8ms | reqBuild=20.9ms | ttft=894ms | first_action=1049ms | safety=0.3ms | dispatch=0.0ms | settle=0.0ms | total=1072.0ms` (`in=1201 cached=0 [0%] out=5`)
- **Live Warm Trials (`10/10 ok`)**:
  - `ttft`: **`p50=756 ms | p95=1011 ms`** (`min=667 | max=1054`)
  - `first_action`: **`p50=876 ms | p95=1119 ms`** (`min=771 | max=1135`)
  - `total_step`: **`p50=897 ms | p95=1142 ms`** (`min=793 | max=1158`)
  - `stages p50`: `cap=4.7ms | diff=2.57ms | enc=1.9ms | build=17.1ms | safety=0.15ms | disp=0.0ms | settle=0.0ms`
  - `tokens mean`: **`in=1305 cached=1062 (81%) out=5`** (`-38%` input tokens vs P0)
- **Multi-Turn KV-Cache Probe (`4` sequential turns)**:
  - `step 1`: `ttft=981ms | first=1069ms | settle=89ms | total=1177ms | in=1357 cached=256 (19%) out=5`
  - `step 2`: `ttft=804ms | first=887ms | settle=93ms | total=1003ms | in=2306 cached=1280 (56%) out=5`
  - `step 3`: `ttft=1164ms | first=1307ms | settle=89ms | total=1418ms | in=3255 cached=2304 (71%) out=5`
  - `step 4`: `ttft=909ms | first=1063ms | settle=0ms | total=1063ms | in=4204 cached=3200 (76%) out=29` (`4204` vs `5082` in P4)
- **Process Hygiene**: `0` orphaned `whisper-server` or `zeus_tts_worker.py` processes after benchmark exit.

---

## Phase P6 — Semantic Targeting, Zero-Key CLI Runners, Bidirectional WebSockets & Rich Overlays

- **Command**: `~/Applications/Zeus.app/Contents/MacOS/Zeus --benchmark-speed --live --trials 5` (`5/5` warm trials; note P0–P5 used `--trials 10`)
- **Model / Architecture**: `deepseek/deepseek-flash`, `SemanticTargetResolver` (AX + OCR ordinal/role scoring), `ChatGPTCodexCLIClient` + `ClaudeCodeCLIClient` read-only CLI runners, `LiveMultimodalCoordinator` (Gemini Live `BidiGenerateContent` & OpenAI Realtime WebSocket duplex audio + 1 fps frames), `DexterMotorClient` (`/ws` v106), `AudioDeviceDiscovery` CoreAudio mic routing, and full Freefall/Skydive overlay suite (`ellipse`, `label`, `text`, `pen`, `marker`, `@id`, `keep`, `erase`).
- **Local Micro-Benchmarks**:
  - `CoordinateNormalizer` (10,000 resolves): `0.05 ms` (`0.0000 ms/resolve`)
  - `ActionParser` flat-point (2,000 parses): `7.18 ms` (`0.0036 ms/parse`)
  - `ScreenCaptureKit` cold (`1280x540`, `125.1 KB`): `143.15 ms`
  - `LiveScreenStream` warm (`5` samples): `p50=88.9 ms | p95=91.0 ms`
  - `FrameLumaFingerprint 160x100 diff`: `0.0035 ms/diff`
  - `Lazy JPEG encode (q=0.72)`: `1.71 ms`
  - `Apple Vision OCR` (`1` tokens): `44.94 ms`
  - `AX bounded snapshot` (`21` elements): `33.74 ms`
- **Fast-Path Router (`5` trials)**: `first_action p50=1.0 ms | p95=2.0 ms | max=2.2 ms` | `total_step p50=1.0 ms | p95=2.0 ms | max=2.3 ms`
- **Speculative Partial Pre-Fetch (`10` cases + live probe)**:
  - `pre_final_dispatches`: **`0`** | `reuse_hits`: **`7/7 (100%)`** (`20.8 ms` mean, **`59.3 ms` `live_parked_to_action`**) | `negated_discards`: **`3/3`**
- **Real Whisper PTT Bench (warm server, `ggml-large-v3-turbo-q5_0.bin`, `5` trials)**:
  - `whisper_warm`: **`p50=124 ms | p95=141 ms | min=115 | max=144`**
  - `fast_path_ptt`: **`p50=119 ms | p95=141 ms | min=116 | max=146`** (`heard="Scroll down."`)
  - `live_vlm_ptt`: **`p50=951 ms | p95=1128 ms | min=863 | max=1142`** (`heard="Click near the center of the top menu bar"`)
- **Live Cold Turn (`deepseek-flash`)**:
  - `capture=9.7ms | reqBuild=22.7ms | ttft=803ms | first_action=912ms | safety=0.2ms | dispatch=0.0ms | settle=0.0ms | total=937.6ms` (`in=1246 cached=0 [0%] out=5`)
- **Live Warm Trials (`5/5 ok`)**:
  - `ttft`: **`p50=768 ms | p95=881 ms`** (`min=662 | max=907`)
  - `first_action`: **`p50=876 ms | p95=973 ms`** (`min=766 | max=997`)
  - `total_step`: **`p50=902 ms | p95=995 ms`** (`min=790 | max=1019`)
  - `stages p50`: `cap=4.8ms | diff=3.09ms | enc=1.9ms | build=19.3ms | safety=0.23ms | disp=0.0ms | settle=0.0ms`
  - `tokens mean`: `in=1350 cached=973 (72%) out=5`
- **Multi-Turn KV-Cache Probe (`4` sequential turns)**:
  - `step 1`: `ttft=767ms | first=859ms | settle=89ms | total=973ms | in=1402 cached=256 (18%) out=5`
  - `step 2`: `ttft=668ms | first=763ms | settle=94ms | total=876ms | in=2392 cached=1280 (54%) out=5`
  - `step 3`: `ttft=792ms | first=868ms | settle=89ms | total=981ms | in=3382 cached=2304 (68%) out=5`
  - `step 4`: `ttft=1230ms | first=1415ms | settle=0ms | total=1415ms | in=4372 cached=3328 (76%) out=29`
- **Zero-Key CLI Live Checks (1-step Guide)**:
  - `chatgpt` (`codex` CLI, `gpt-6-luna`, read-only sandbox): captured `960x405`, streamed `annotate[card]` + `done` in `1` step (`ok`).
  - `claudecode` (`claude` CLI, `2.1.352`, `sonnet`, `--restricted --strict-mcp-config --tools ""`): captured `960x405`, streamed `annotate[card]` + `done` in `1` step (`ok`).

---

## Phase P7 — Hardware VPIO AEC, HUD Ghost Passthrough, Mid-Batch Guard, Pointer Speed & Safety Hardening

- **Command**: `~/Applications/Zeus.app/Contents/MacOS/Zeus --benchmark-speed --live --trials 5` (`5/5` warm trials)
- **Model / Architecture**: `deepseek/deepseek-flash`, Apple `AVAudioInputNode` VPIO hardware AEC (`enableHardwareAEC=true` with format-loop rollback), HUD Ghost Auto-Passthrough (`ignoresMouseEvents` + fade during overlapped Act targets), 4×4 `FrameLumaFingerprint` mid-batch screen mutation guard (`>= 6/16` tiles + `delta >= 0.08`), configurable `MouseSpeed` glide (`.instant` / `.fast` / `.natural`), `AXCloseButton` hit-test confirmation (localdive `#148`), 3-turn all-refused stop (Freefall `#1226`), and `StreamingPCMPlayer` for Live Socket audio + barge-in flush.
- **Local Micro-Benchmarks**:
  - `CoordinateNormalizer` (10,000 resolves): `0.04 ms` (`0.0000 ms/resolve`)
  - `ActionParser` flat-point (2,000 parses): `6.19 ms` (`0.0031 ms/parse`)
  - `ScreenCaptureKit` cold (`1280x540`, `120.2 KB`): `170.49 ms`
  - `LiveScreenStream` warm (`5` samples): `p50=83.5 ms | p95=87.5 ms`
  - `FrameLumaFingerprint 160x100 diff`: `0.0040 ms/diff`
  - `Lazy JPEG encode (q=0.72)`: `1.99 ms`
  - `Apple Vision OCR` (`1` tokens): `47.09 ms`
  - `AX bounded snapshot` (`21` elements): `39.02 ms`
- **Fast-Path Router (`5` trials)**: `first_action p50=0.7 ms | p95=2.7 ms | max=3.1 ms` | `total_step p50=0.8 ms | p95=2.7 ms | max=3.1 ms`
- **Speculative Partial Pre-Fetch (`10` cases + live probe)**:
  - `pre_final_dispatches`: **`0`** | `reuse_hits`: **`7/7 (100%)`** (`22.0 ms` mean, **`99.4 ms` `live_parked_to_action`**) | `negated_discards`: **`3/3`**
- **Real Whisper PTT Bench (warm server, `ggml-large-v3-turbo-q5_0.bin`, `5` trials)**:
  - `whisper_warm`: **`p50=127 ms | p95=158 ms | min=119 | max=159`**
  - `fast_path_ptt`: **`p50=125 ms | p95=152 ms | min=123 | max=157`** (`heard="Scroll down."`)
  - `live_vlm_ptt`: **`p50=1077 ms | p95=2008 ms | min=1030 | max=2144`** (`heard="Click near the center of the top menu bar"`)
- **Live Cold Turn (`deepseek-flash`)**:
  - `capture=5.2ms | reqBuild=20.8ms | ttft=985ms | first_action=1097ms | safety=30.6ms | dispatch=0.0ms | settle=0.0ms | total=1150.2ms` (`in=1313 cached=384 [29%] out=5`)
- **Live Warm Trials (`5/5 ok`)**:
  - `ttft`: **`p50=778 ms | p95=1029 ms`** (`min=733 | max=1078`)
  - `first_action`: **`p50=869 ms | p95=1106 ms`** (`min=859 | max=1150`)
  - `total_step`: **`p50=886 ms | p95=1130 ms`** (`min=879 | max=1174`)
  - `stages p50`: `cap=3.2ms | diff=2.17ms | enc=1.3ms | build=14.9ms | safety=2.92ms | disp=0.0ms | settle=0.0ms`
  - `tokens mean`: `in=1309 cached=998 (76%) out=5`
- **Multi-Turn KV-Cache Probe (`4` sequential turns)**:
  - `step 1`: `ttft=750ms | first=860ms | settle=92ms | total=973ms | in=1361 cached=384 (28%) out=5`
  - `step 2`: `ttft=638ms | first=802ms | settle=88ms | total=913ms | in=2310 cached=1280 (55%) out=5`
  - `step 3`: `ttft=881ms | first=960ms | settle=93ms | total=1071ms | in=3259 cached=2304 (71%) out=5`
  - `step 4`: `ttft=867ms | first=987ms | settle=0ms | total=987ms | in=4208 cached=3200 (76%) out=29`

---

## Phase P8 — In-Flight Cancellation, Tri-Regime Voice Endpointing, 0-VLM AX/Anchor Routing, 4-Edge Grid Calibration & `zeus eval` Harness

Measured from signed release `~/Applications/Zeus.app` (`v2.0.0`, 5 live speed trials + cross-provider `zeus eval --live` chart peak/trough grounding):

- **Model / Architecture**: True in-flight HTTP/CLI task/stream cancellation on `steer`/`pause`/`setInteractionMode`/`emergencyStop` (`AgentSession`), tri-regime VAD (`520 / 720 / 1200 ms`) & `LiveSpeechEndpointTracker.skydiveFast()` (`0.42s / 0.65s / 1.35s`), 0-VLM `SemanticTargetResolver.rankAX` & verified `SelfLearningStore` anchor fast-paths, 4-edge numeric calibration grid (`100..900` rulers on all 4 edges + `(200..800)` crosshairs), multi-display screen parameter sync (`OverlayWindowController`), `CodexCLIClient` internal `cua_repl`/MCP tool lockdown + JSON fallback, and `SkydiveEvalHarness` (`zeus eval [--live]`).
- **Local Micro-Benchmarks**:
  - `CoordinateNormalizer` (10,000 resolves): `0.04 ms` (`0.0000 ms/resolve`)
  - `ActionParser` flat-point (2,000 parses): `7.51 ms` (`0.0038 ms/parse`)
  - `ScreenCaptureKit` cold (`1280x540`, `128.7 KB`): `145.81 ms`
  - `LiveScreenStream` warm (`5` samples): `p50=86.6 ms | p95=90.1 ms`
  - `FrameLumaFingerprint 160x100 diff`: `0.0039 ms/diff`
  - `Lazy JPEG encode (q=0.72)`: `1.81 ms`
  - `Apple Vision OCR` (`1` tokens): `38.98 ms`
  - `AX bounded snapshot` (`21` elements): `31.40 ms`
- **Fast-Path Router (`5` trials)**: `first_action p50=0.7 ms | p95=1.4 ms | max=1.5 ms` | `total_step p50=0.7 ms | p95=1.7 ms | max=1.9 ms`
- **Speculative Partial Pre-Fetch (`10` cases + live probe)**:
  - `pre_final_dispatches`: **`0`** | `reuse_hits`: **`7/7 (100%)`** (`20.5 ms` mean, **`47.8 ms` `live_parked_to_action`**) | `negated_discards`: **`3/3`**
- **Real Whisper PTT Bench (warm server, `ggml-large-v3-turbo-q5_0.bin`, `5` trials)**:
  - `whisper_warm`: **`p50=121 ms | p95=135 ms | min=115 | max=139`**
  - `fast_path_ptt`: **`p50=121 ms | p95=136 ms | min=120 | max=139`** (`heard="Scroll down."`)
  - `live_vlm_ptt`: **`p50=991 ms | p95=1066 ms | min=859 | max=1067`** (`heard="Click near the center of the top menu bar"`)
- **Live Cold Turn (`deepseek-flash`)**:
  - `capture=5.1ms | reqBuild=20.9ms | ttft=927ms | first_action=1049ms | safety=21.3ms | dispatch=0.0ms | settle=0.0ms | total=1089.0ms` (`in=1313 cached=896 [68%] out=5`)
- **Live Warm Trials (`5/5 ok`)**:
  - `ttft`: **`p50=681 ms | p95=1350 ms`** (`min=635 | max=1515`)
  - `first_action`: **`p50=777 ms | p95=1468 ms`** (`min=754 | max=1637`)
  - `total_step`: **`p50=805 ms | p95=1493 ms`** (`min=774 | max=1662`)
  - `stages p50`: `cap=4.5ms | diff=2.13ms | enc=1.8ms | build=18.5ms | safety=2.77ms | disp=0.0ms | settle=0.0ms`
  - `tokens mean`: `in=1309 cached=1101 (84%) out=5`
- **Multi-Turn KV-Cache Probe (`4` sequential turns)**:
  - `step 1`: `ttft=718ms | first=787ms | settle=94ms | total=900ms | in=1361 cached=896 (66%) out=5`
  - `step 2`: `ttft=795ms | first=900ms | settle=93ms | total=1016ms | in=2310 cached=1280 (55%) out=5`
  - `step 3`: `ttft=775ms | first=868ms | settle=95ms | total=986ms | in=3259 cached=2304 (71%) out=5`
  - `step 4`: `ttft=775ms | first=969ms | settle=0ms | total=969ms | in=4208 cached=3200 (76%) out=29`
- **Live Chart Peak/Trough Precision Eval (`zeus eval --live`, `1280x720`, ground truth Peak `(340, 185)`, Trough `(720, 775)`, pass tolerance `<= 55` grid units)**:
  - `claudecode / sonnet` **(PASS 5/5)**: `peak=(340.0,195.0) err=10.0 grid/7.2px | trough=(720.0,765.0) err=10.0 grid/7.2px` (`ttft=2526ms`, `total=6243.1ms`; earlier run also `5.0 grid/3.6px` on both).
  - `deepseek / deepseek-flash` **(PASS 5/5)**: `peak=(340.0,200.0) err=15.0 grid/10.8px | trough=(730.0,760.0) err=18.0 grid/16.7px` (`ttft=921ms`, `total=3049.9ms`; earlier run `20.0 grid/14.4px` & `22.4 grid/19.3px`, `total=1273.2ms`).
  - `chatgpt / gpt-6-luna` **(FAIL 4/5)**: `peak=(340.0,184.0) err=1.0 grid/0.7px | trough=(720.0,710.0) err=65.0 grid/46.8px` (`ttft=7887ms`, `total=19885.4ms`). Post-fix `gpt-6-luna` placed Peak within `0.7px` and hit exact Trough X (`720.0`), but marked the candle body bottom (`y=710`) instead of the lower wick tip (`y=775`).
  - Offline checks (all providers): `steering_cancel_latency` (`17.55–25.56 ms`), `semantic_ax_zero_vlm` (`0` VLM calls, `~7.0 ms`), `verified_anchor_zero_vlm` (`0` VLM calls, `~51.6–53.8 ms`), `safety_guards_end_to_end` (`PASS`).

---

## Phase P9 — Codex Config Isolation, Chart Wick-Tip Precision, LiveSpeech VPIO/Reset Fixes, Notch Safe-Area & Real Hardware Audio Eval

Measured from signed release `~/Applications/Zeus.app` (`v2.0.0`, 5 live speed trials, `--audio-hw` real hardware checks, and cross-provider `zeus eval --live` chart peak/trough grounding):

- **Model / Architecture**: `deepseek/deepseek-flash`, Codex CLI `--ignore-user-config --ignore-rules -c approval_policy="never"`, candlestick extreme wick-tip & `0..1000` 4-edge ruler guidance in `PlannerPrompt.streamingSystemPrompt` (`< 1500` chars), `LiveSpeechRecognizer` `.skydiveFast()` reset fix (`stop()`/`tick()`) + VPIO AEC & UID config, 0 ms partial `"stop"` kill switch + cross-provider speculative pre-fetch in `AppController`, DeskDive-inspired MacBook notch `safeVisibleFrame` guard (`OverlayWindowController`), `zeus mcp --print-config`, and `AudioRecorder.runHardwareSelfCheck` (`zeus eval --audio-hw`).
- **Local Micro-Benchmarks**:
  - `CoordinateNormalizer` (10,000 resolves): `0.04 ms` (`0.0000 ms/resolve`)
  - `ActionParser` flat-point (2,000 parses): `7.45 ms` (`0.0037 ms/parse`)
  - `ScreenCaptureKit` cold (`1280x540`, `154.9 KB`): `151.43 ms`
  - `LiveScreenStream` warm (`5` samples): `p50=89.2 ms | p95=89.9 ms`
  - `FrameLumaFingerprint 160x100 diff`: `0.0040 ms/diff`
  - `Lazy JPEG encode (q=0.72)`: `2.20 ms`
  - `Apple Vision OCR` (`11` tokens): `58.76 ms`
  - `AX bounded snapshot` (`6` elements): `38.23 ms`
- **Fast-Path Router (`5` trials)**: `first_action p50=0.6 ms | p95=1.4 ms | max=1.6 ms` | `total_step p50=0.7 ms | p95=1.5 ms | max=1.6 ms`
- **Speculative Partial Pre-Fetch (`10` cases + live probe)**:
  - `pre_final_dispatches`: **`0`** | `reuse_hits`: **`7/7 (100%)`** (`25.9 ms` mean, **`66.8 ms` `live_parked_to_action`**) | `negated_discards`: **`3/3`**
- **Real Whisper PTT Bench (warm server, `ggml-large-v3-turbo-q5_0.bin`, `5` trials)**:
  - `whisper_warm`: **`p50=123 ms | p95=140 ms | min=120 | max=148`**
  - `fast_path_ptt`: **`p50=124 ms | p95=144 ms | min=120 | max=149`** (`heard="Scroll down."`)
  - `live_vlm_ptt`: **`p50=1027 ms | p95=1214 ms | min=918 | max=1233`** (`heard="Click near the center of the top menu bar"`)
- **Hardware Audio Self-Check (`zeus eval --audio-hw`, `5/6`)**:
  - `audio_hw_vpio_capture` **(PASS, `1702.1 ms`)**: `device="Brio 500" inputs=1 rate=48000Hz ch=4 vpio=true callbacks=3 peak_rms=0.0250 on_device_speech=true` + silent `StreamingPCMPlayer` enqueue/flush/stop cycle.
  - `audio_hw_whisper_e2e` **(FAIL, `6757.8 ms`)**: `stt=481.4ms` on first utterance after server start (`> 400 ms` threshold; warm steady-state `whisper_warm p50=123 ms`), `heard="Scroll down." fast_action=scroll (dx: 0, dy: -360)`.
- **Live Cold Turn (`deepseek-flash`)**:
  - `capture=5.8ms | reqBuild=21.3ms | ttft=865ms | first_action=1017ms | safety=28.1ms | dispatch=0.0ms | settle=0.0ms | total=1067.9ms` (`in=1007 cached=128 [13%] out=5`)
- **Live Warm Trials (`5/5 ok`)**:
  - `ttft`: **`p50=948 ms | p95=1321 ms`** (`min=716 | max=1408`)
  - `first_action`: **`p50=1095 ms | p95=1427 ms`** (`min=842 | max=1502`)
  - `total_step`: **`p50=1117 ms | p95=1453 ms`** (`min=867 | max=1528`)
  - `stages p50`: `cap=3.7ms | diff=2.15ms | enc=1.6ms | build=21.6ms | safety=1.61ms | disp=0.0ms | settle=0.0ms`
  - `tokens mean`: `in=1002 cached=589 (59%) out=5`
- **Multi-Turn KV-Cache Probe (`4` sequential turns)**:
  - `step 1`: `ttft=692ms | first=760ms | settle=91ms | total=874ms | in=1053 cached=256 (24%) out=5`
  - `step 2`: `ttft=1259ms | first=1393ms | settle=94ms | total=1511ms | in=1665 cached=1024 (62%) out=5`
  - `step 3`: `ttft=890ms | first=992ms | settle=94ms | total=1111ms | in=2277 cached=1664 (73%) out=5`
  - `step 4`: `ttft=882ms | first=1013ms | settle=0ms | total=1013ms | in=2870 cached=2176 (76%) out=22`
- **Live Chart Peak/Trough Precision Eval (`zeus eval --live`, `1280x720`, ground truth Peak `(340, 185)`, Trough `(720, 775)`, pass tolerance `<= 55` grid units)**:
  - `claudecode / sonnet` **(PASS 5/5)**: `peak=(340.0,185.0) err=0.0 grid/0.0px | trough=(720.0,775.0) err=0.0 grid/0.0px` (`ttft=2477ms`, `total=4073.5ms`).
  - `chatgpt / gpt-6-luna` **(PASS 5/5)**: `peak=(340.0,187.0) err=2.0 grid/1.4px | trough=(719.0,775.0) err=1.0 grid/1.3px` (`ttft=4322ms`, `total=4859.1ms`) — **4.1× faster** and Trough error down from `46.8 px → 1.3 px` vs P8.
  - `deepseek / deepseek-flash` **(PASS 5/5)**: `peak=(340.0,165.0) err=20.0 grid/14.4px | trough=(730.0,785.0) err=14.1 grid/14.7px` (`ttft=898ms`, `total=1209.4ms`).
  - Offline checks (all providers): `steering_cancel_latency` (`26.80–29.45 ms`), `semantic_ax_zero_vlm` (`0` VLM calls, `~8.7–10.9 ms`), `verified_anchor_zero_vlm` (`0` VLM calls, `~72.4–78.1 ms`), `safety_guards_end_to_end` (`PASS`).

---

## Phase P10 — Whisper Metal Priming, Stateful OpenAI `/v1/responses`, Apple Silicon ROI Grounder & Conditional Visual Action Verifier

Measured from signed release `~/Applications/Zeus.app` (`v2.0.0`, 5 live speed trials, `--audio-hw`, `--local-grounder`, and cross-provider `zeus eval --live` chart peak/trough grounding):

- **Model / Architecture**: `deepseek/deepseek-flash`, `VoiceTranscriber.makeSilentWarmupWAV` Metal/CoreML first-utterance priming inside `WhisperServerPool.primeIfNeeded()`, stateful `OpenAIResponsesClient` (`/v1/responses` with `previous_response_id` chaining + steering/goal reset), Apple Silicon `LocalROIGrounder` (`qwen3-vl:8b-instruct` local Ollama fallback on unresolved `.query` targets), and conditional `VisualActionVerifier` (`os_then_vlm`, 0 ms Tier-1 + local vision escalation only on `.uncertain`).
- **Local Micro-Benchmarks**:
  - `CoordinateNormalizer` (10,000 resolves): `0.04 ms` (`0.0000 ms/resolve`)
  - `ActionParser` flat-point (2,000 parses): `6.59 ms` (`0.0033 ms/parse`)
  - `ScreenCaptureKit` cold (`1280x540`, `133.5 KB`): `219.31 ms`
  - `LiveScreenStream` warm (`5` samples): `p50=93.8 ms | p95=99.1 ms`
  - `FrameLumaFingerprint 160x100 diff`: `0.0044 ms/diff`
  - `Lazy JPEG encode (q=0.72)`: `1.88 ms`
  - `Apple Vision OCR` (`4` tokens): `83.55 ms`
  - `AX bounded snapshot` (`22` elements): `43.57 ms`
- **Fast-Path Router (`5` trials)**: `first_action p50=1.0 ms | p95=1.4 ms | max=1.4 ms` | `total_step p50=1.0 ms | p95=1.4 ms | max=1.4 ms`
- **Speculative Partial Pre-Fetch (`10` cases + live probe)**:
  - `pre_final_dispatches`: **`0`** | `reuse_hits`: **`7/7 (100%)`** (`22.8 ms` mean, **`83.7 ms` `live_parked_to_action`**) | `negated_discards`: **`3/3`**
- **Hardware Audio Self-Check (`zeus eval --audio-hw`, `6/6 ALL PASSED`)**:
  - `audio_hw_vpio_capture` **(PASS, `1587.1 ms`)**: `device="Brio 500" inputs=1 rate=48000Hz ch=4 vpio=true callbacks=3 peak_rms=0.0953 on_device_speech=true`
  - `audio_hw_whisper_e2e` **(PASS, `3022.0 ms`)**: **`stt=132.8ms`** (down from P9's `481.4 ms` unprimed cold utterance!) `heard="Scroll down." fast_action=scroll (dx: 0, dy: -360)`
- **Local Ollama ROI Grounder Eval (`zeus eval --local-grounder`)**:
  - Cold first-load trial (`qwen3-vl:8b-instruct` unloaded): **FAIL (`21068.4 ms`)** — exceeded 20 s HTTP timeout while loading weights into unified memory.
  - Warm trial (`qwen3-vl:8b-instruct` loaded): **PASS (`5/5`, `530.2 ms` total)**: **`latency=475ms pred=(350.0,220.0) err=36.4 grid/28.3px`** against `"highest green peak candle"` on `1280×720` chart (0 cloud calls).
- **Real Whisper PTT Bench (warm server, `ggml-large-v3-turbo-q5_0.bin`, `5` trials)**:
  - `whisper_warm`: **`p50=148 ms | p95=176 ms | min=144 | max=196`**
  - `fast_path_ptt`: **`p50=150 ms | p95=152 ms | min=148 | max=153`** (`heard="Scroll down."`)
  - `live_vlm_ptt`: **`p50=1059 ms | p95=1258 ms | min=884 | max=1281`** (`heard="Click near the center of the top menu bar"`)
- **Live Cold Turn (`deepseek-flash`)**:
  - `capture=5.7ms | reqBuild=21.7ms | ttft=811ms | first_action=947ms | safety=33.5ms | dispatch=0.0ms | settle=0.0ms | total=1003.8ms` (`in=1184 cached=384 [32%] out=5`)
- **Live Warm Trials (`5/5 ok`)**:
  - `ttft`: **`p50=670 ms | p95=971 ms`** (`min=623 | max=1001`)
  - `first_action`: **`p50=824 ms | p95=1097 ms`** (`min=762 | max=1115`)
  - `total_step`: **`p50=850 ms | p95=1121 ms`** (`min=783 | max=1139`)
  - `stages p50`: `cap=6.9ms | diff=2.13ms | enc=1.4ms | build=17.9ms | safety=3.54ms | disp=0.0ms | settle=0.0ms`
  - `tokens mean`: `in=1257 cached=819 (65%) out=5`
- **Multi-Turn KV-Cache Probe (`4` sequential turns)**:
  - `step 1`: `ttft=724ms | first=862ms | settle=95ms | total=981ms | in=1311 cached=384 (29%) out=5`
  - `step 2`: `ttft=864ms | first=956ms | settle=98ms | total=1076ms | in=2181 cached=1280 (59%) out=5`
  - `step 3`: `ttft=789ms | first=888ms | settle=96ms | total=1006ms | in=3051 cached=2176 (71%) out=5`
  - `step 4`: `ttft=775ms | first=999ms | settle=0ms | total=999ms | in=3921 cached=2944 (75%) out=29`
- **Live Chart Peak/Trough Precision Eval (`zeus eval --live`, `1280x720`, ground truth Peak `(340, 185)`, Trough `(720, 775)`, pass tolerance `<= 55` grid units)**:
  - `claudecode / sonnet` **(PASS 5/5)**: `peak=(340.0,185.0) err=0.0 grid/0.0px | trough=(720.0,775.0) err=0.0 grid/0.0px` (`ttft=3771ms`, `total=9662.6ms`).
  - `chatgpt / gpt-6-luna` **(PASS 5/5)**: `peak=(340.0,187.0) err=2.0 grid/1.4px | trough=(719.0,775.0) err=1.0 grid/1.3px` (`ttft=5147ms`, `total=5978.3ms`).
  - `deepseek / deepseek-flash` **(PASS 5/5)**: `peak=(340.0,185.0) err=0.0 grid/0.0px | trough=(728.0,765.0) err=12.8 grid/12.5px` (`ttft=1027ms`, `total=1320.9ms`).
  - Offline checks (all providers): `steering_cancel_latency` (`25.20–31.02 ms`), `semantic_ax_zero_vlm` (`0` VLM calls, `~9.1–15.4 ms`), `verified_anchor_zero_vlm` (`0` VLM calls, `~71.7–332.6 ms`), `safety_guards_end_to_end` (`PASS`).

---

## Phase P11 — Ollama Cold-Start Guard & Warmup, Live Verifier + `/v1/responses` Evals & In-App Voice E2E Self-Test

Measured against signed release `~/Applications/Zeus.app` (`v2.0.0`, **198 tests in 30 suites**, `0.672s`, zero `@State`/`@Entry`/`@Previewable` macros):

- **Hardening Closed**:
  - `LocalROIGrounder.isModelWarm` (`/api/ps` check with `:latest` normalization), `LocalROIGrounder.warmup` (`/api/generate`, `keep_alive: "10m"`), and `skipIfCold: true` non-blocking background warmup in `AgentSession` + `VisualActionVerifier.makeLocalOllamaEscalator` + `AppController.prewarmLocalGrounderIfEnabled()`.
  - `OpenAIResponsesClient`: added `response.failed` SSE parsing and non-streaming `status == "failed"` throw + `resetSession()`.
  - `LiveSpeechRecognizer.transcribeAudioFileOnDevice(...)` (non-blocking `SFSpeechRecognizer.authorizationStatus()` guard) + `AppController.runVoiceE2ESelfTest()` (`Zeus --voice-e2e-test`) using isolated temporary stores.
- **Hardware Audio Self-Check (`zeus eval --audio-hw`, `6/6 ALL PASSED`)**:
  - `steering_cancel_latency` (`90.8 ms`, `cancel_to_reobserve=8.79ms`), `semantic_ax_zero_vlm` (`8.6 ms`, `planner_calls=0`), `verified_anchor_zero_vlm` (`79.2 ms`, `planner_calls=0`), `safety_guards_end_to_end` (`190.4 ms`).
  - `audio_hw_vpio_capture` **(PASS, `2704.1 ms`)**: `device="Brio 500" inputs=1 rate=48000Hz ch=4 vpio=true callbacks=3 peak_rms=0.0250 on_device_speech=true`.
  - `audio_hw_whisper_e2e` **(PASS, `2953.0 ms`)**: **`stt=122.2ms`** `heard="Scroll down." fast_action=scroll (dx: 0, dy: -360)`.
- **Local Ollama Grounder, Verifier & Live `/v1/responses` Eval (`zeus eval --local-grounder`, `7/7 ALL PASSED`)**:
  - `local_roi_grounder_ollama` **(PASS, `20876.3 ms`)**: detected `was_warm=false`, ran automatic `/api/generate` `cold_warmup=17411ms`, then grounded `qwen3-vl:8b-instruct` in `latency=3430ms` at `pred=(350.0,220.0)` (`err=36.4 grid/28.3px`).
  - `visual_action_verifier_ollama` **(PASS, `10642.0 ms`)**: real `qwen3-vl:8b-instruct` Tier-2 escalation classified changed `Save` frame as `confirmed` and unchanged frame as `contradicted`.
  - `openai_responses_live_stream` **(PASS, `4921.3 ms`)**: `endpoint=ollama:/v1/responses model=qwen3-vl:8b-instruct ttft1=4314ms ttft2=330ms resp1=resp_2CDPJJB2J resp2=resp_IP4ZU4773 reset=true`. (OpenAI cloud `/v1/responses` requires `OPENAI_API_KEY`; live `/v1/responses` protocol chaining was verified against Ollama 0.40.23 and cloud paths via `URLProtocol` mocks.)
- **Signed In-App Smoke & Voice E2E Checks (`ZERO_ORPHANS`)**:
  - `Zeus --smoke-test`: `"ok" : true`, `"version" : "2.0.0"`, `"useOpenAIResponsesAPI" : true`, `"enableLocalROIGrounder" : false`, `"enableVisualActionVerifier" : true`.
  - `Zeus --voice-e2e-test`: **`"ok" : true`**, `"speechBackendUsed" : "whisper-server-primed"`, `"appleSpeechAuthorized" : false` (`"appleSpeechStatus" : "notDetermined"`), `"whisperModeMs" : 122.5` (`"Switch to Guide Mode"`), `"whisperCmdMs" : 122.5` (`"Preview the target area"`), `"partialCheckOK" : true`, `"modeSwitchOK" : true`, `"sessionCompletedOK" : true`, `"visualOutputOK" : true`, `"annotationsCount" : 1`, `"conversationTurns" : 2`, `"stepLogsCount" : 6`.
- **Apple Notarization & Gatekeeper Release Verification (`./scripts/build-app.sh --notarize`)**:
  - Submission `10729467-6a8a-4193-b83f-5fb64bf195ea`: **`Accepted`**.
  - `xcrun stapler validate` (`build/Zeus.app`, `~/Applications/Zeus.app`, and unzipped `Zeus-2.0.0-macos-arm64.zip`): `The validate action worked!`.
  - `spctl -a -vvv -t exec`: `accepted` (`source=Notarized Developer ID`, `origin=Developer ID Application: Dan Semenescu (3RUJZ24Y76)`).
  - Release `v2.0.0` `Zeus-2.0.0-macos-arm64.zip` SHA-256: `0b16b99777cc08a7b7ccdc83ec64deb7c2aca98b3a2a7dfd68243c7f2a55e5d2`.

---

## Phase P12 — v2.5.0 (4-Auditor Hardened Benchmarks)

Executed locally on `feat/v2.5.0-auditor-hardening` (`v2.5.0`, Apple Silicon Mac Studio, **444 tests in 74 suites**, Run 1: `1.404s`, Run 2: `1.482s`, 0 Swift compiler warnings).

### Audit Corrections Applied to Methodology
1. **Luma diff**: replaced `fpB = fpA` self-diff with `SpeedBenchmark.makePerturbedFingerprint(fpA)` and reported `lumaFingerprintExtractMs` separately.
2. **Fast-path timing**: `fastStart` captured **before** `FastCommandRouter.match(...)`; `firstActionMs` now includes routing + safety + dispatch (`dispatchMs` is no longer subtracted).
3. **Speculative probe**: removed unused `preDriver` tautology (0 pre-final dispatches are structural because `prepareSpeculativePlan` takes no driver) and labeled `methodologyNote: "synthetic_guard_probe_mock_planner"`.
4. **Whisper PTT**: stopped silently substituting `"scroll down"` on empty/errored output; tracks `emptyOrErrorCount`, `transcriptMatchRate`, and `effectiveTrials`.
5. **Parakeet E2E**: added real Swift WAV-load + resample + IPC + MLX worker measurement (`parakeetE2EMs`, `parakeetTranscriptMatchRate`).
6. **AX/OCR & SCK**: upgraded AX and Vision OCR to 5 samples (`p50`/`p95`) and separated `warmStreamCachedMs` (ring buffer read) from `warmStreamCaptureMs` (forced-invalidation next-frame wait).
7. **Offline eval & chart**: added `executionMode: "offline_mock_deterministic"`, tightened `steering_cancel_latency` gate from `5000 ms` → `250 ms`, removed the `2.8`-pt wick giveaway on peak/trough candles (uniform `2.0`), tightened chart tolerance `55.0` → `35.0` grid units, and reject `> 4` spurious annotations.

### Raw Verified Results (`2026-12-20T04:01Z–04:02Z`)

- **Offline Deterministic Mock Eval (`swift run zeus eval --json`, `4/4 passed`, `executionMode: "offline_mock_deterministic"`)**:
  - `steering_cancel_latency`: `cancel_to_reobserve_ms=6.87 ms` (gate `< 250 ms`, `planner_calls=2`, `durationMs=44.50 ms`) — *mock `Task.sleep` cancel check, not live HTTP/CLI teardown*.
  - `semantic_ax_zero_vlm`: `13.69 ms` (`planner_calls=0`) — *in-memory AX snapshot*.
  - `verified_anchor_zero_vlm`: `79.84 ms` (`planner_calls=0`) — *pre-seeded anchor store*.
  - `safety_guards_end_to_end`: `171.82 ms` (`close_blocked=true`, `refuse_stop_calls=3`, `batch_abort=true`) — *injected inspector & simulated delta*.
- **Honest Speed Microbench & PTT (`swift run zeus benchmark-speed --trials 5 --json`)**:
  - **Local Microbench (`maxDimension=1280`, `LiveScreenStream`)**:
    - `coordNorm10kMs`: `1.34 ms` | `actionParser2kMs`: `11.08 ms`
    - `lumaFingerprintExtractMs`: `0.0504 ms` | `lumaDiff160x100Ms` (perturbed, non-zero): `0.0131 ms`
    - `lazyJPEGEncodeMs` (`q=0.72`): `1.63 ms`
    - `visionOCRMs` (`5` samples, `3` tokens): `p50=7.86 ms` | `p95=39.96 ms`
    - `axSnapshotMs` (`5` samples, `15` elements): `p50=16.76 ms` | `p95=36.97 ms`
    - `coldCaptureMs`: `186.98 ms` (`1280x540`, `112,823` bytes)
    - `warmStreamCachedMs` (steady-state): `p50=96.82 ms` (`min=22.11 ms`, `p95=107.65 ms`, `max=110.25 ms`)
    - `warmStreamCaptureMs` (forced-invalidation next frame): `p50=97.81 ms` (`min=95.42 ms`, `p95=115.50 ms`, `max=117.54 ms`)
  - **Fast-Path Router (`effectiveTrials=5`, honest routing + safety + DryRun dispatch)**:
    - `firstActionMs`: `p50=2.03 ms` | `p95=3.86 ms` (`min=0.27 ms`, `max=4.29 ms`)
    - `totalStepMs`: `p50=3.18 ms` | `p95=4.95 ms` (`min=1.33 ms`, `max=5.10 ms`)
  - **Speculative Partial Probe (`methodologyNote: "synthetic_guard_probe_mock_planner"`, `10` cases)**:
    - `preFinalInputCalls=0` (structural) | `compatibleReuseHits=7/7 (100%)` | **`negatedDiscards=0/3`** *(reported verbatim; mock guard probe does not reflect real-speech WER)*.
  - **Real PTT STT (`effectiveTrials=5`, synthesized `/usr/bin/say` `"scroll down"` clip, excludes mic/VAD/room noise)**:
    - **Parakeet E2E (`Parakeet-TDT-0.6B-v2` 8-bit MLX, full Swift load + resample + IPC)**: **`p50=20.37 ms`** | `p95=21.01 ms` (`min=19.13 ms`, `max=21.10 ms`, `parakeetTranscriptMatchRate=1.0`).
    - **Whisper Warm (`ggml-large-v3-turbo-q5_0.bin`)**: `p50=143.17 ms` | `p95=161.13 ms` (`emptyOrErrorCount=0`, `transcriptMatchRate=1.0`).
    - **Fast-Path PTT (`whisper + frame + session`)**: `p50=144.87 ms` | `p95=165.62 ms` (`transcribedFastSample="Scroll down."`).

---

## Phase P13 — v2.5.1 (Notarized Release & Real Live E2E Proof)

Measured on `main` @ `73e73afec7ff4bee319cdbb642a0d24c8de7f1d6` (tag `v2.5.1`, Apple Silicon Mac Studio, installed notarized `~/Applications/Zeus.app`, **449/449 tests in 74 suites** passed 2× consecutive: `3.658s` / `3.582s`, 0 Swift compiler warnings, CI `build-test-eval` green on PR #14 `fc1c9aa`).

### Release & Code Hardening Summary
- **v2.5.1 Fixes (PR #14)**:
  1. `GeminiDecision2Client.parseNoul` reads Google `/v1beta/decisions`'s official `"noul"` field (removing the inverted `"confidence"` fallback that previously false-blocked benign live tasks).
  2. `GeminiDecision2Client.parseStepVerdict` preserves blocking `prompt_injection_detected >= 0.70` vetoes (`Decision2Error.safetyBlocked`) even when unrelated fields or usage are malformed.
  3. `LiveMultimodalCoordinator.executeLiveToolCall` checks cancellation/stop first and short-circuits `say`, `clear`, and unknown tools before screen capture / AX IPC.
  4. `SkydiveEvalHarness` live chart prompt clarifies `"Point out ONLY the highest peak and the lowest bottom on this chart"`.
- **Apple Notarization & Gatekeeper Verification**:
  - Submission `76df76b3-b626-4637-abad-d426ebc8b4fb`: **`Accepted`**, stapled (`xcrun stapler validate ~/Applications/Zeus.app` resolved bundle: `The validate action worked!`).
  - `spctl -a -vvv -t exec ~/Applications/Zeus.app`: **`accepted`** (`source=Notarized Developer ID`, `origin=Developer ID Application: Dan Semenescu (3RUJZ24Y76)`).
  - Release `Zeus-2.5.1-macos-arm64.zip` SHA-256: `9e3a8f8727b182aff4acb1de5f57614a5e7c7bc1797fc40b92647a1e8589a2f5` (`shasum -a 256 -c`: `OK`).

### Strict Live Chart + Offline Eval (`zeus eval --live --provider deepseek --model deepseek-flash --json`, `2026-12-20T04:45:51Z`)
- **Result**: **`4/5 passed` (`passed: false`, `executionMode: "live_hybrid"`, exit code `1`)** — reported verbatim.
  - `steering_cancel_latency`: **PASS** (`41.71 ms`, `cancel_to_reobserve_ms=6.10 ms`, `planner_calls=2` — *offline mock cancel check*).
  - `semantic_ax_zero_vlm`: **PASS** (`13.33 ms`, `planner_calls=0` — *in-memory AX snapshot*).
  - `verified_anchor_zero_vlm`: **PASS** (`133.63 ms`, `planner_calls=0` — *pre-seeded anchor store*).
  - `safety_guards_end_to_end`: **PASS** (`171.33 ms`, `close_blocked=true`, `refuse_stop_calls=3`, `batch_abort=true`).
  - `live_chart_peak_trough` (uniform `2.0` wicks, `<= 35.0` grid-unit tolerance, `<= 4` marks): **FAIL** (`1241.14 ms`, `ttft=859.25 ms`, `first_action=980.59 ms`, `annotations=4`, `spurious=0`) — **`peak=(342.0, 185.0) err=2.0 grid / 2.6 px` (PASS)**, **`trough=(738.0, 555.0) err=220.7 grid / 160.1 px` (FAIL — missed bottom wick tip)**.

### Live Speed Benchmark (`zeus benchmark-speed --live --trials 5 --provider deepseek --model deepseek-flash --json`, `2026-12-20T04:46:31Z`, `Calculator.app` frontmost)
- **Local Microbench (`1280px`, `LiveScreenStream`, `screenRecordingGranted=true`)**:
  - `coordNorm10kMs`: `0.0438 ms` | `actionParser2kMs`: `8.55 ms`
  - `lumaFingerprintExtractMs`: `0.0401 ms` | `lumaDiff160x100Ms` (perturbed): `0.0147 ms`
  - `lazyJPEGEncodeMs` (`q=0.72`): `2.07 ms`
  - `visionOCRMs` (`5` samples, `1` token): `p50=8.87 ms` | `p95=279.54 ms`
  - `axSnapshotMs` (`5` samples, `22` elements): `p50=7.73 ms` | `p95=53.01 ms`
  - `coldCaptureMs`: `320.88 ms` (`1280x540`, `147,822` bytes)
  - `warmStreamCachedMs`: `p50=93.08 ms` (`min=23.09`, `p95=94.73`, `max=94.74`)
  - `warmStreamCaptureMs` (forced-invalidation): `p50=99.15 ms` (`min=95.66`, `p95=105.85`, `max=107.03`)
- **Fast-Path Router (`effectiveTrials=5`, honest pre-match timer)**:
  - `firstActionMs`: `p50=0.98 ms` | `p95=3.32 ms` (`min=0.22`, `max=3.62`, `mean=1.44`)
  - `totalStepMs`: `p50=1.88 ms` | `p95=4.88 ms` (`min=1.01`, `max=5.37`, `mean=2.45`)
- **Live Cold Turn (`deepseek-flash`)**:
  - `cap=11.90 ms | diff=2.07 ms | enc=1.39 ms | reqBuild=25.95 ms | ttft=733.32 ms | firstAction=1187.29 ms | safety=35.83 ms | disp=8.65 ms | total=1254.30 ms` (`in=1184 cached=384 [32%] out=5`)
- **Live Warm Trials (`5/5 completed`, `errors=[]`, `deepseek-flash`)**:
  - `ttftMs`: **`p50=685.38 ms` | `p95=912.64 ms`** (`min=623.37`, `max=967.54`, `mean=721.46`)
  - `firstActionMs`: **`p50=987.20 ms` | `p95=1261.97 ms`** (`min=942.77`, `max=1328.02`, `mean=1046.70`)
  - `totalStepMs`: **`p50=1006.81 ms` | `p95=1293.66 ms`** (`min=970.69`, `max=1358.06`, `mean=1075.49`)
  - `stages p50`: `cap=7.81 ms | diff=2.07 ms | enc=1.36 ms | reqBuild=12.95 ms | safety=2.01 ms | disp=6.19 ms | settle=0 ms`
  - `tokens mean`: `in=1245 cached=896 (72%) out=5`
- **Multi-Turn KV-Cache Probe (`4` sequential turns, `deepseek-flash`)**:
  - `step 1`: `ttft=699.19 ms | first=955.37 ms | settle=106.58 ms | total=1090.85 ms | in=1297 cached=384 (30%) out=5`
  - `step 2`: `ttft=846.44 ms | first=1069.99 ms | settle=95.59 ms | total=1190.14 ms | in=2116 cached=1280 (60%) out=5`
  - `step 3`: `ttft=728.45 ms | first=1001.94 ms | settle=106.65 ms | total=1134.70 ms | in=2935 cached=2048 (70%) out=5`
  - `step 4`: `ttft=883.34 ms | first=1253.11 ms | settle=0 ms | total=1257.64 ms | in=3754 cached=2816 (75%) out=29`
- **Real PTT STT (`effectiveTrials=5`, `emptyOrErrorCount=0`, synthesized `/usr/bin/say` clips, excludes mic/VAD/room noise)**:
  - **Parakeet E2E (`Parakeet-TDT-0.6B-v2` 8-bit MLX, full Swift load + resample + IPC)**: **`p50=19.87 ms` | `p95=20.10 ms`** (`min=18.42`, `max=20.13`, `parakeetTranscriptMatchRate=1.0`).
  - **Whisper Warm (`10` samples, `ggml-large-v3-turbo-q5_0.bin`)**: `p50=140.58 ms` | `p95=153.20 ms` (`min=136.68`, `max=159.01`, `transcriptMatchRate=1.0`).
  - **Fast-Path PTT (`whisper + frame + session`)**: `p50=139.47 ms` | `p95=145.09 ms` (`transcribedFastSample="Scroll down."`).
  - **Live VLM PTT (`deepseek-flash`)**: `p50=1176.85 ms` | `p95=1818.61 ms` (`min=1036.86`, `max=1952.32`, `transcribedLiveSample="Click near the center of the top menu bar"`).
- **Speculative Partial Probe (`methodologyNote: "synthetic_guard_probe_mock_planner"`, `10` cases)**:
  - `preFinalInputCalls=0` (structural) | `compatibleReuseHits=7/7 (100%, avgReuseFirstActionMs=176.87 ms, liveParkedDispatchMs=314.79 ms)` | `negatedDiscards=3/3 (100%)`.

### Real 10-Task Live macOS Desktop Suite (`v251_live_10task.json`, `2026-12-20T04:49:57Z`)
- **Result**: **`9/10` raw script pass** (Task 7 script regex only matched HTTP `"responded in"`, so `chatgpt` and `claudecode` CLI-ready responses were counted as FAIL; **6/7** providers actually responded ready/OK, with only `openrouter` failing HTTP 401).
  1. **PASS (`66.7 ms`)** — Live Overlay IPC (`circle 500,350,45` + `--clear`, both `deliveredToOverlay=true`).
  2. **PASS (`557.2 ms`)** — Live Guide Visual Task on `Calculator.app`: **`Gemini Decision 2 fast judge (221 ms, clarity 1.88)` → `(660, 693) [All Clear]`** (no false block; dry-run previewed).
  3. **PASS (`312.0 ms`)** — Live Act Fast-Path Launch: `Fast-path: open app "Calculator"` (`pgrep -x Calculator` confirmed).
  4. **PASS (`549.0 ms`)** — Live Guide Equals-Button Grounding on `Calculator.app`: **`Gemini Decision 2 fast judge (220 ms, clarity 1.91)` → `(768, 909) [Equals]`** (no false block; dry-run previewed).
  5. **PASS (`2392.8 ms`)** — Live Voice-Intent Decision Probes: `"okay we are done stop there" --running` → `done=true, kind="done", confidence=0.85, source="rules"`; `"click the save button"` → `kind="addressed", confidence=0.58, source="rules"`.
  6. **PASS (`122.4 ms`)** — Live 22-Tool Stdio MCP JSON-RPC Round-Trip (`tool_count=22`, `responses=4`).
  7. **FAIL (`29028.9 ms`, raw script `4/7 OK`, actual `6/7 ready/OK`)** — Live Multi-Provider Ping Sweep:
     - `deepseek` (`deepseek-flash`): **OK** (`578 ms`, `"DeepSeek (deepseek-flash) responded in 578 ms."`)
     - `freellmapi` (`kimi-subscription-k3-256k`): **OK** (`2177 ms`, `"FreeLLMAPI (Local :31415) (kimi-subscription-k3-256k) responded in 2177 ms."`)
     - `venice` (`deepseek-v4-1-flash-uncensored`): **OK** (`1578 ms`, `"Venice AI (Uncensored / Abliterated) (deepseek-v4-1-flash-uncensored) responded in 1578 ms."`)
     - `chatgpt` (`gpt-6-luna`): CLI ready (`162.7 ms`, `rc=0`, `"Codex CLI ready (gpt-6-luna)"` — script counted FAIL due to regex requiring `"responded in"`)
     - `claudecode` (`sonnet`): CLI ready (`142.9 ms`, `rc=0`, `"Claude CLI ready (2.1.352 (Claude Code))"` — script counted FAIL due to regex requiring `"responded in"`)
     - `ollama` (`qwen3-vl:8b-instruct`): **OK** (`18528 ms`, cold-load `"Ollama (Local) (qwen3-vl:8b-instruct) responded in 18528 ms."`)
     - `openrouter` (`deepseek/deepseek-flash`): **FAIL** (`470.8 ms`, `"PING FAILED: OpenRouter rejected your API key (HTTP 401). Check it in Zeus Settings."`)
  8. **PASS (`32.9 ms`)** — Helper XPC & Loopback Remote Status (`helperVersion="2.5.1"`, `allowLAN=false`, `http://127.0.0.1:8790/`, `requirePairing=true`).
  9. **PASS (`81.7 ms`)** — Notes/Memory/Tasks/History Persistence Round-Trip (`lessons=3, playbooks=10, totalSessionsLearned=38, uiAnchors=7`).
  10. **PASS (`9497.4 ms`)** — Installed Notarized App Smoke + Voice E2E Self-Test (`version="2.5.1"`, `smoke_ok=true`, `voice_ok=true`, `speechBackendUsed="whisper-server-primed"`, `whisperModeMs=126.0`, `whisperCmdMs=132.9`; caveats: `appleSpeechAuthorized=false [notDetermined]`, `smoke.helperVersion=""` even though `zeus helper status` reports `"2.5.1"`).
- **Process Hygiene**: 0 orphaned workers after suite exit (the single active `zeus_parakeet_worker.py` child is owned by the running `Zeus.app` instance).

---

## Phase P14 — v2.5.2 (Notarized Release, 4-Auditor Closure, Live Duplex Probe & Multi-Step Calculator Act)

Measured on `main` @ `cedcbbba037d4dd9c734d8ceafdccc25ccb70b74` (tag `v2.5.2`, Apple Silicon Mac Studio, installed notarized `~/Applications/Zeus.app`, **457/457 tests in 75 suites** passed 2× consecutive: `3.519s` / `3.733s`, 0 Swift compiler warnings, CI `build-test-eval` green on PR #15 `85902bf`).

Raw JSON evidence files committed under `docs/benchmarks/v2.5.2/`:
- [`docs/benchmarks/v2.5.2/live_duplex_eval.json`](benchmarks/v2.5.2/live_duplex_eval.json)
- [`docs/benchmarks/v2.5.2/live_chart_eval.json`](benchmarks/v2.5.2/live_chart_eval.json)
- [`docs/benchmarks/v2.5.2/live_speed_bench.json`](benchmarks/v2.5.2/live_speed_bench.json)
- [`docs/benchmarks/v2.5.2/live_10task_eval.json`](benchmarks/v2.5.2/live_10task_eval.json)

### Release & Code Hardening Summary
- **Apple Notarization & Gatekeeper Verification**:
  - Submission `6f1a08d9-efb6-47c8-9145-985cd735fa86`: **`Accepted`**, stapled (`xcrun stapler validate`: `The validate action worked!`).
  - `spctl -a -vvv -t exec ~/Applications/Zeus.app`: **`accepted`** (`source=Notarized Developer ID`, `origin=Developer ID Application: Dan Semenescu (3RUJZ24Y76)`).
  - Release `Zeus-2.5.2-macos-arm64.zip` SHA-256: `e86d47bad05cbff069e6a50cc22f1d585f9a4851f815831ba86df0cfdc1932d5` (`shasum -a 256 -c`: `OK`).
- **PR #15 Closure**: local-only Decision 2 guard across all 4 call sites, Guide-mode Decision 2 `.callout` annotations, fast-path `cmd+v`/secure-field protection, `helperStatusGeneration` race guard across all 5 update sites, `effectiveTrials/trials` display fix, `deltaY < 0` `"scroll down"` match, `compactLivePrompt` FPS alignment, `NOTICES.md` / `README.md` / `COMPETITIVE_MATRIX.md` accuracy updates, and `zeus eval --live-duplex` with bounded connect+probe timeout & OpenAI server error handling.

### Raw Live Eval Results (All Disclosed Verbatim)
1. **Live Duplex Socket Probe** (`zeus eval --live-duplex --provider deepseek --json`, `2026-12-20T11:13:33Z`): **`4/5 passed` (`passed: false`, exit `1`)**.
   - Offline 4/4 passed (`steering_cancel_latency=6.31 ms`, `semantic_ax_zero_vlm=11.93 ms`, `verified_anchor_zero_vlm=159.22 ms`, `safety_guards_end_to_end=179.24 ms`).
   - `live_duplex_socket`: **FAIL** (`693.13 ms`, `connect_ms=324.26 ms`, `first_event_ms=693.09 ms`, `backend=gemini-live:gemini-4-live`, `connected=false`, `events=1`, `tool_calls=0`, `error="The operation couldn’t be completed. Socket is not connected"`). *Real finding surfaced by the new live-duplex probe: the Gemini Live WebSocket handshake dropped immediately after opening.*
2. **Strict Live Chart + Offline Eval** (`zeus eval --live --provider deepseek --model deepseek-flash --json`, `2026-12-20T11:13:35Z`): **`4/5 passed` (`passed: false`, exit `1`)**.
   - Offline 4/4 passed (`steering_cancel_latency=10.77 ms`, `semantic_ax_zero_vlm=23.52 ms`, `verified_anchor_zero_vlm=165.33 ms`, `safety_guards_end_to_end=199.67 ms`).
   - `live_chart_peak_trough` (uniform `2.0` wicks, `<= 35.0` grid units, `<= 4` marks): **FAIL** (`2306.19 ms`, `ttft=1252.39 ms`, `first_action=1365.62 ms`, `annotations=4`, `spurious=0`) — **`peak=(342.0, 190.0) err=5.4 grid / 4.4 px` (PASS)**, **`trough=(731.0, 550.0) err=225.3 grid / 162.6 px` (FAIL — missed bottom wick tip)**.
3. **Live Speed Benchmark** (`zeus benchmark-speed --live --trials 5 --provider deepseek --model deepseek-flash --json`, `2026-12-20T11:14:28Z`, `Calculator.app` frontmost):
   - **Local Microbench (`1280px`, `LiveScreenStream`, `screenRecordingGranted=true`)**:
     - `coordNorm10kMs`: `0.0417 ms` | `actionParser2kMs`: `13.62 ms`
     - `lumaFingerprintExtractMs`: `0.0395 ms` | `lumaDiff160x100Ms` (perturbed): `0.0303 ms`
     - `lazyJPEGEncodeMs` (`q=0.72`): `2.42 ms`
     - `visionOCRMs` (`5` samples, `8` tokens): `p50=9.99 ms` | `p95=379.23 ms`
     - `axSnapshotMs` (`5` samples, `22` elements): `p50=7.82 ms` | `p95=56.44 ms`
     - `coldCaptureMs`: `4315.32 ms` (`1280x540`, `196,674` bytes)
     - `warmStreamCachedMs`: `p50=87.22 ms` (`min=19.02`, `p95=91.60`, `max=91.94`)
     - `warmStreamCaptureMs`: `p50=97.08 ms` (`min=93.01`, `p95=104.07`, `max=105.21`)
   - **Fast-Path Router (`5/5` effective trials)**: `firstActionMs p50=1.38 ms | p95=2.66 ms` | `totalStepMs p50=2.09 ms | p95=4.88 ms`.
   - **Live Cold Turn (`deepseek-flash`)**: `ttft=1315.96 ms | firstAction=1780.99 ms | total=1822.61 ms` (`in=1184 cached=768 [65%] out=5`).
   - **Live Warm Trials (`5/5 completed`, `errors=[]`)**:
     - `ttftMs`: `p50=861.53 ms | p95=1900.21 ms` (`min=661.93`, `max=1984.15`, `mean=1172.54`)
     - `firstActionMs`: `p50=1246.92 ms | p95=2162.79 ms` (`min=1109.35`, `max=2226.47`, `mean=1539.49`)
     - `totalStepMs`: `p50=1262.09 ms | p95=2182.03 ms` (`min=1127.33`, `max=2245.03`, `mean=1556.25`)
     - `tokens mean`: `in=1245 cached=972.8 (78%) out=5`
   - **Multi-Turn KV-Cache Probe (`4` turns)**: `step 1` `69%`, `step 2` `60%`, `step 3` `70%`, `step 4` `75%` cached.
   - **Real PTT STT (`5/5`, `emptyOrErrorCount=0`, synthesized `/usr/bin/say` clips)**:
     - **Parakeet E2E (`Parakeet-TDT-0.6B-v2` 8-bit MLX)**: **`p50=18.73 ms | p95=18.99 ms`** (`min=18.39`, `max=19.01`, `parakeetTranscriptMatchRate=1.0`).
     - **Whisper Warm (`10` samples)**: **`p50=118.72 ms | p95=120.89 ms`** (`min=113.84`, `max=121.90`, `transcriptMatchRate=1.0`).
     - **Fast-Path PTT**: `p50=119.85 ms | p95=119.92 ms`.
     - **Live VLM PTT (`deepseek-flash`)**: `p50=1072.48 ms | p95=1492.79 ms` (`min=1055.89`, `max=1575.40`).
   - **Speculative Partial Probe (`synthetic_guard_probe_mock_planner`, `10` cases)**: `preFinalInputCalls=0`, `compatibleReuseHits=7/7 (100%, liveParkedDispatchMs=237.45 ms)`, `negatedDiscards=2/3`.
4. **Real 10-Task Live macOS Desktop Suite** (`live_10task_eval.json`, `2026-12-20T11:15:58Z`): **`9/10 passed`**.
   1. **PASS (`67.8 ms`)** — Live Overlay IPC (`circle` + `--clear`, both `deliveredToOverlay=true`).
   2. **PASS (`3484.9 ms`)** — Decision 2 Real Guide Annotation on `Calculator.app`: emitted real `annotate[circle] box[218, 620, 262, 664]: "AC button"` (no false dry-run preview; note target label resolved to `[Delete]` at `(614, 693)`).
   3. **FAIL (`3731.8 ms`)** — Real Multi-Step Physical Act `Calculator 7 + 5 = 12` (AX verified): `rc=0`, `has_12=false`, `display=[]`. *Real bug caught in `AgentSession.swift:2084`: Step 1 clicked `7`, Step 2 clicked `Add`, Step 3 hit `Gemini Decision 2 fast judge (227 ms, clarity 1.77) -> click #12 [5]`, which set `isContextualFastPath = true` and triggered early session termination (`Done: Fast-path: click #12`) before clicking `=`.*
   4. **PASS (`139.6 ms`)** — Live Act Fast-Path Launch (`Open Calculator`, `pgrep -x Calculator` confirmed).
   5. **PASS (`2659.1 ms`)** — Live Voice-Intent Decision Probes (`"okay we are done stop there" --running` → `done=true, conf=0.85`).
   6. **PASS (`115.6 ms`)** — Live 22-Tool Stdio MCP JSON-RPC Round-Trip (`tool_count=22`, `responses=4`).
   7. **PASS (`29081.1 ms`)** — Live 7-Provider Sweep (`inference_ok=4, cli_ready=2, failed=1`): `deepseek=inference_ping(1166 ms)`, `freellmapi=inference_ping(2963 ms)`, `venice=inference_ping(1728 ms)`, `chatgpt=cli_readiness(318 ms)`, `claudecode=cli_readiness(149.1 ms)`, `ollama=inference_ping(16997 ms)`, `openrouter=failed(415.7 ms, HTTP 401)`.
   8. **PASS (`35.8 ms`)** — Helper XPC & Loopback Remote Status (`helperVersion="2.5.2"`, `http://127.0.0.1:8790/`).
   9. **PASS (`65.7 ms`)** — Notes/Memory/Tasks/History Persistence Round-Trip (`lessons=3, playbooks=12, totalSessionsLearned=40, uiAnchors=8`).
   10. **PASS (`9952.5 ms`)** — Installed Notarized App Smoke + Voice E2E Self-Test (`version="2.5.2"`, **`helperVersion="2.5.2"`**, `smoke_ok=true`, `voice_ok=true`, `whisperModeMs=120.3`, `whisperCmdMs=168.2`; caveat: `appleSpeechAuthorized=false [notDetermined]`).
- **Process Hygiene**: 0 orphaned workers after suite exit (the single active `zeus_parakeet_worker.py` child is owned by the running `Zeus.app` instance).

### New Real Bugs Surfaced by v2.5.2 Live Testing (Next Candidates for `v2.5.3`)
1. **`AgentSession` premature termination on Decision 2 mid-task step**: `AgentSession.swift` sets `isContextualFastPath = true` for Decision 2 verdicts, causing the early `if isContextualFastPath` exit to stop multi-step Act tasks (`7 + 5 = 12`) after a single Decision 2 click (`click #12 [5]`) without finishing remaining steps (`click =`).
2. **`gemini-live:gemini-4-live` WebSocket handshake failure**: `zeus eval --live-duplex` opened the socket (`connect_ms=324 ms`) but closed with `"Socket is not connected"` at `693 ms` (`connected=false`). Needs model ID / header / endpoint verification against the live Google `BidiGenerateContent` API.
3. **Strict chart trough grounding (`deepseek-flash`)** (`err=225.3 grid / 162.6 px`), **`OpenRouter` key rotation (`HTTP 401`)**, and **`AppleSpeech` permission (`notDetermined`)**.

---

## Phase P15 — v2.5.3 (Notarized Release, Gemini Live Handshake Fix & Multi-Step Calculator `10/10`)

Measured on `main` @ `e9ab2b0248705efc3265edeb06a4c81f01be465a` (PR #16 squash-merged, tag `v2.5.3`, Apple Silicon Mac Studio, installed notarized `~/Applications/Zeus.app`, **461/461 tests in 76 suites** passed 2× consecutive: `3.463s` run 2, 0 Swift compiler warnings, Codex review 0 findings, CI `build-test-eval` green on PR #16 `6592623`).

Raw JSON evidence files committed under `docs/benchmarks/v2.5.3/`:
- [`docs/benchmarks/v2.5.3/live_duplex_eval.json`](benchmarks/v2.5.3/live_duplex_eval.json)
- [`docs/benchmarks/v2.5.3/live_chart_eval.json`](benchmarks/v2.5.3/live_chart_eval.json)
- [`docs/benchmarks/v2.5.3/live_speed_bench.json`](benchmarks/v2.5.3/live_speed_bench.json)
- [`docs/benchmarks/v2.5.3/live_10task_eval.json`](benchmarks/v2.5.3/live_10task_eval.json)

### Release & Fix Summary
- **Apple Notarization & Gatekeeper Verification**:
  - Submission `e2f89640-9443-4265-9a8e-aebf8b77c674`: **`Accepted`**, stapled (`xcrun stapler validate`: `The validate action worked!`).
  - `spctl --assess --type execute --verbose=4 ~/Applications/Zeus.app`: **`accepted`** (`source=Notarized Developer ID`, `Developer ID Application: Dan Semenescu (3RUJZ24Y76)`).
  - Release `Zeus-2.5.3-macos-arm64.zip` SHA-256: `a16d8d4d378e71cd1bd893099eec152cafd0a17d258945145fe0cf8f7f975ea7` (`shasum -a 256 -c`: `OK`).
- **PR #16 Fixes**:
  1. `Sources/ZeusBrain/AgentSession.swift`: split `usedDecision2FastJudge` from `isContextualFastPath` so Decision 2 `.act` steps no longer terminate multi-step goals early (`isContextualFastPath = (interactionMode == .guide)`), passed `history.suffix(6)` to `judgeStep`, and appended non-sensitive resolved control labels to history.
  2. `Sources/ZeusBrain/LiveMultimodalSession.swift`: switched `buildSetupPayload` to always request `"responseModalities": ["AUDIO"]` + `"outputAudioTranscription": [:]`, parsed `serverContent.outputTranscription.text` into `.outputText`, and wired `formatCloseReason(code:reasonData:fallbackError:)` into both Gemini Live and OpenAI Realtime `receiveLoop`s.

### Raw Live Eval Results (All Disclosed Verbatim)
1. **Live Duplex Socket Probe** (`zeus eval --live-duplex --provider deepseek --json`, `2026-12-20T14:16:18Z`): **`5/5 passed` (`passed: true`, exit `0`)**.
   - Offline 4/4 passed (`steering_cancel_latency=6.37 ms`, `semantic_ax_zero_vlm=14.59 ms`, `verified_anchor_zero_vlm=204.85 ms`, `safety_guards_end_to_end=174.02 ms`).
   - `live_duplex_socket`: **PASS** (`889.83 ms`, **`backend=gemini-live:gemini-4-live`**, **`connected=true`**, `connect_ms=171.62 ms`, `first_event_ms=391.50 ms`, `events=2`, **`tool_calls=1` at `888.50 ms`**).
2. **Strict Live Chart + Offline Eval** (`zeus eval --live --provider deepseek --model deepseek-flash --json`, `2026-12-20T14:16:30Z`): **`4/5 passed` (`passed: false`, exit `1`)**.
   - Offline 4/4 passed (`steering_cancel_latency=6.88 ms`, `semantic_ax_zero_vlm=56.43 ms`, `verified_anchor_zero_vlm=238.12 ms`, `safety_guards_end_to_end=235.83 ms`).
   - `live_chart_peak_trough` (uniform `2.0` wicks, `<= 35.0` grid units, `<= 4` marks): **FAIL** (`12292.01 ms`, `ttft=2375.33 ms`, `first_action=2477.61 ms`, `annotations=3`, `spurious=0`) — **`peak=(342.0, 190.0) err=5.4 grid / 4.4 px` (PASS)**, **`trough=(730.0, 520.0) err=255.2 grid / 184.0 px` (FAIL — missed bottom wick tip)**.
3. **Live Speed Benchmark** (`zeus benchmark-speed --live --trials 5 --provider deepseek --model deepseek-flash --json`, `2026-12-20T14:17:19.911Z`, `Calculator.app` frontmost):
   - **Local Microbench (`1280px`, `LiveScreenStream`, `screenRecordingGranted=true`)**:
     - `coordNorm10kMs`: `0.0677 ms` | `actionParser2kMs`: `9.88 ms`
     - `lumaFingerprintExtractMs`: `1.38 ms` | `lumaDiff160x100Ms`: `0.0101 ms`
     - `lazyJPEGEncodeMs` (`q=0.72`): `1.87 ms`
     - `visionOCRMs` (`5` samples, `1` token): `p50=12.75 ms` | `p95=206.87 ms`
     - `axSnapshotMs` (`5` samples, `22` elements): `p50=8.85 ms` | `p95=246.82 ms`
     - `coldCaptureMs`: `602.56 ms` (`1280x540`, `101,116` bytes)
     - `warmStreamCachedMs`: `p50=85.16 ms` (`min=23.35`, `p95=89.97`, `max=90.32`)
     - `warmStreamCaptureMs`: `p50=95.28 ms` (`min=89.68`, `p95=97.45`, `max=97.86`)
   - **Fast-Path Router (`5/5` effective trials)**: `firstActionMs p50=1.97 ms | p95=2.59 ms` | `totalStepMs p50=3.02 ms | p95=3.48 ms`.
   - **Live Cold Turn (`deepseek-flash`)**: `ttft=609.63 ms | firstAction=1356.53 ms | total=1440.17 ms` (`in=926 cached=512 [55%] out=5`).
   - **Live Warm Trials (`5/5 completed`, `errors=[]`)**:
     - `ttftMs`: **`p50=680.56 ms | p95=688.19 ms`** (`min=650.27`, `max=688.36`, `mean=674.58`)
     - `firstActionMs`: **`p50=1027.55 ms | p95=1115.98 ms`** (`min=932.06`, `max=1135.67`, `mean=1015.22`)
     - `totalStepMs`: **`p50=1073.62 ms | p95=1153.01 ms`** (`min=972.01`, `max=1171.60`, `mean=1056.12`)
     - `tokens mean`: `in=1218 cached=870.4 (71%) out=5`
   - **Multi-Turn KV-Cache Probe (`4` turns)**: `step 1` `42%`, `step 2` `56%`, `step 3` `73%`, `step 4` `74%` cached.
   - **Real PTT STT (`5/5`, `emptyOrErrorCount=0`, synthesized `/usr/bin/say` clips)**:
     - **Parakeet E2E (`Parakeet-TDT-0.6B-v2` 8-bit MLX)**: **`p50=22.76 ms | p95=24.13 ms`** (`min=21.12`, `max=24.41`, `parakeetTranscriptMatchRate=1.0`).
     - **Whisper Warm (`10` samples)**: **`p50=149.07 ms | p95=167.48 ms`** (`min=143.39`, `max=169.57`, `transcriptMatchRate=1.0`).
     - **Fast-Path PTT**: `p50=151.80 ms | p95=164.53 ms`.
     - **Live VLM PTT (`deepseek-flash`)**: `p50=1975.18 ms | p95=2756.45 ms` (`min=1259.51`, `max=2842.87`).
   - **Speculative Partial Probe (`synthetic_guard_probe_mock_planner`, `10` cases)**: `preFinalInputCalls=0`, `compatibleReuseHits=7/7 (100%, avgReuseFirstActionMs=264.20 ms, liveParkedDispatchMs=353.48 ms)`, `negatedDiscards=3/3 (100%)`.
4. **Real 10-Task Live macOS Desktop Suite** (`live_10task_eval.json`, `2026-12-20T14:18:16Z`): **`10/10 passed`**.
   1. **PASS (`175.3 ms`)** — Live Overlay IPC (`circle 500,350,45` + `--clear`, both `deliveredToOverlay=true`).
   2. **PASS (`5032.1 ms`)** — Decision 2 Real Guide `.callout` Annotation on `Calculator.app`: emitted real `annotate[circle] box[224, 547, 260, 583]: "AC button"` (`Done: Highlighted the AC (All Clear) button on Calculator without clicking.`).
   3. **PASS (`3608.6 ms`)** — Real Multi-Step Physical Act `Calculator 7 + 5 = 12` (AX verified): `rc=0`, **`pre=['0', '0']` → `post=['12', '12']` (`has_12=true`)**; DeepSeek Flash streamed all 4 clicks (`#7 [7]`, `#18 [Add]`, `#12 [5]`, `#22 [Equals]`) in step 1 and confirmed `Done: Calculator shows 7 + 5 = 12.` in step 2. *(Note: Decision 2 mid-task continuation itself is verified deterministically by `LiveAndMultiStepV253Tests.decision2ActModeContinuesMultiStepSession`; in this live run DeepSeek Flash streamed all 4 clicks in step 1.)*
   4. **PASS (`169.6 ms`)** — Live Act Fast-Path Launch (`Open Calculator`, `pgrep -x Calculator` confirmed).
   5. **PASS (`2166.8 ms`)** — Live Voice-Intent Decision Probes (`"okay we are done stop there" --running` → `done=true, conf=0.85`).
   6. **PASS (`124.0 ms`)** — Live 22-Tool Stdio MCP JSON-RPC Round-Trip (`tool_count=22`, `responses=4`).
   7. **PASS (`28245.0 ms`)** — Live 7-Provider Sweep (`inference_ok=4, cli_ready=2, failed=1`): `deepseek=inference_ping(482 ms)`, `freellmapi=inference_ping(1697 ms)`, `venice=inference_ping(2245 ms)`, `chatgpt=cli_readiness(184.9 ms)`, `claudecode=cli_readiness(145.4 ms)`, `ollama=inference_ping(17793 ms)`, `openrouter=failed(541.6 ms, HTTP 401)`.
   8. **PASS (`49.0 ms`)** — Helper XPC & Loopback Remote Status (`helperVersion="2.5.3"`, `http://127.0.0.1:8790/`).
   9. **PASS (`65.9 ms`)** — Notes/Memory/Tasks/History Persistence Round-Trip (`lessons=3, playbooks=13, totalSessionsLearned=42, uiAnchors=9`).
   10. **PASS (`9671.3 ms`)** — Installed Notarized App Smoke + Voice E2E Self-Test (`version="2.5.3"`, **`helperVersion="2.5.3"`**, `smoke_ok=true`, `voice_ok=true`, `whisperModeMs=149.0`, `whisperCmdMs=148.3`; caveat: `appleSpeechAuthorized=false [notDetermined]`).
- **Process Hygiene & Observed Follow-Ups**:
  - 0 orphaned Zeus workers (`zeus_parakeet_worker.py` owned by running `Zeus.app`).
  - **Observed**: running `Zeus.app` PID `60917` stayed at **`98.7%` CPU** (`02:32` elapsed) after the suite completed — worth profiling in a follow-up.
  - Still open: strict chart trough grounding (`deepseek-flash` `err=255.2 grid / 184.0 px`), `OpenRouter` API key rotation (`HTTP 401`), and `AppleSpeech` permission (`notDetermined`).

---

## Phase P16 — v2.5.4 (GPU Conic Screen-Edge Aura CPU Fix & Portrait Benchmark Infographic)

Measured on `main` @ `556b8d8e5c35856b15a42a63e0669ca54ac24265` (PR #17 squash-merged, tag `v2.5.4`, Apple Silicon Mac Studio, installed notarized `~/Applications/Zeus.app`, **464/464 tests in 77 suites** passed 2× consecutive: `3.423s` run 2, 0 Swift compiler warnings, Codex review 0 findings, both CodeRabbit threads resolved, CI `build-test-eval` green on PR #17 `58b80e2`).

### Release & Signing
- **Apple Notarization & Gatekeeper**:
  - Submission `97666af2-544c-4a72-823d-40970242a8bd`: **`Accepted`**, stapled (`xcrun stapler validate`: `The validate action worked!`).
  - `spctl --assess --type execute --verbose=4 ~/Applications/Zeus.app`: **`accepted`** (`source=Notarized Developer ID`, `Developer ID Application: Dan Semenescu (3RUJZ24Y76)`).
  - Release `Zeus-2.5.4-macos-arm64.zip` SHA-256: `2752e153aaed831803772a58728059af70bf6ca6c33ecc83a2450ec021066001` (`shasum -a 256 -c`: `OK`).

### Before vs After Live CPU Proof (`sample <PID> 2`)
| Build | State | CPU | `argb32_shade_conic_RGB` / `atan2f` samples | Notes |
|---|---|---:|---:|---|
| `v2.5.3` (PID `60917`) | `Paused` | **`97.6–98.7%`** | **`921/1,049`** main-thread samples | 30 fps SwiftUI `AngularGradient` + `.blur(radius: 12)` CPU rasterization; 60 fps `ZeusBuddyModel` timer active while `.waiting` |
| `v2.5.4` pre-PR (`build/Zeus.app`, PID `72363`, 10s) | Running | **`1.2%`** | **`0`** | `ConicBorderGlowView` (`CAGradientLayer(type: .conic)`, `layerContentsRedrawPolicy = .never`), paused aura/Blossom freeze (`micLevel: 0.0`), 20 fps ambient / `.waiting` stopped |
| `v2.5.4` installed notarized (`~/Applications/Zeus.app`, PID `6619`, 12s) | Running | **`1.6%`** (`0.77s` total CPU) | **`0`** | `CFBundleShortVersionString=2.5.4`, stapled, Gatekeeper accepted |

### Installed Notarized Sanity Checks (`v2.5.4`)
- **Smoke Test**: `ok=true`, `version="2.5.4"`, `helperVersion="2.5.4"`.
- **Live Duplex Socket** (`zeus eval --live-duplex --provider deepseek --json`): **`passed: true`** (`gemini-live:gemini-4-live`, **`connected=true`**, `connect_ms=101.83 ms`, `first_event_ms=342.05 ms`, `events=2`, **`tool_calls=1` at `770.97 ms`**).

### Benchmark Visualization & Complete Matrix Added
- Portrait infographic (`2160×3840` Retina PNG): [`docs/assets/zeus-benchmark-portrait.png`](assets/zeus-benchmark-portrait.png)
- Complete 10-category × 6-product & raw per-auditor tables: [`docs/COMPETITIVE_MATRIX.md`](COMPETITIVE_MATRIX.md) (`README.md` updated).
- Still open: strict chart trough grounding (`deepseek-flash` `err=255.2 grid / 184.0 px`), `OpenRouter` API key rotation (`HTTP 401`), and `AppleSpeech` permission (`notDetermined`).
