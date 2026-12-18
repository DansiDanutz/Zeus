# Zeus Speed Scoreboard (Skydive Architecture Benchmark Log)

Measured on macOS Sequoia/Darwin (`2560x1440` logical / Retina 2x ultrawide, Apple Silicon) using `/Volumes/XS1000/Applications/Zeus.app/Contents/MacOS/Zeus --benchmark-speed --live --trials 10` with `DryRunInputDriver` and isolated temp audit/session storage against live `deepseek/deepseek-flash`.

---

## Phase Summary Table

| Phase | Config / Highlight | Fast-Path p50 / p95 | Warm `cap` p50 | Warm `TTFT` p50 / p95 | Warm `first_action` p50 / p95 | Warm `step` p50 / p95 | Mean In Tokens | Multi-Turn Turn-4 Cache Hit |
| :--- | :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| **P0** *(baseline on `4a13123`)* | `1920px`, `grid=true`, `URLSession.shared`, `detail="high"`, stateless | 0.7 ms / 1.3 ms | 222.5 ms | 1208 ms / 2811 ms | 1554 ms / 3127 ms | 1630 ms / 3205 ms | 2092 in (39% cached) | **12%** (256 / 2189) |
| **P1** *(Fast Actor + Warm H2)* | `1280px q=0.72`, `grid=false`, `WarmHTTPTransport`, `detail="auto"`, `max_tokens=512`, compact prompt | 0.7 ms / 1.0 ms | **2.4 ms** | **877 ms / 1240 ms** | **991 ms / 1354 ms** | **1070 ms / 1432 ms** | **1330 in** (79% single-turn cached) | **9%** (128 / 1427) |
| **P2** *(Append-Only KV-Cache)* | Append-only multimodal prefix (`≤3` prior + `1` current), single-encode reuse, Anthropic `ephemeral` | 0.7 ms / 0.9 ms | **2.2 ms** | **838 ms / 1587 ms** | **953 ms / 1687 ms** | **1029 ms / 1764 ms** | **1330 in** (84% single-turn cached) | **75%** (3456 / 4610) |
| **P3** *(20fps Ring + Event Clock)* | `160x100` vDSP luma diff (`0.0041ms`), lazy JPEG (`2.2ms`), reactive settle & `prefetchedNextFrame` | 0.7 ms / 0.9 ms | **2.3 ms** (`0ms` prefetch) | **747 ms / 2643 ms** | **869 ms / 2762 ms** (multi step2: **867ms**) | **896 ms / 2787 ms** (multi step2: **982ms**) | **1448 in** (81% single-turn cached) | **76%** (3840 / 5082) |
| **P4** *(Speculative Voice + Parallel PTT)* | Stable 2-decode clause pre-fetch (`100%` hit, `45.9ms` parked→act), late-negation discard, parallel PTT capture | 0.7 ms / 1.2 ms | **2.4 ms** | **843 ms / 1154 ms** | **952 ms / 1272 ms** *(parked: **45.9ms**)* | **981 ms / 1297 ms** | **1448 in** (82% single-turn cached) | **76%** (3840 / 5082) |

---

## Phase P0 — Unmodified Stateless v2 Baseline

- **Base Commit**: `4a13123` + P0 `LatencyTrace` instrumentation (`2026-12-18`)
- **Command**: `/Volumes/XS1000/Applications/Zeus.app/Contents/MacOS/Zeus --benchmark-speed --live --trials 10 --grid`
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

- **Command**: `/Volumes/XS1000/Applications/Zeus.app/Contents/MacOS/Zeus --benchmark-speed --live --trials 10`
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

- **Command**: `/Volumes/XS1000/Applications/Zeus.app/Contents/MacOS/Zeus --benchmark-speed --live --trials 10`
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

- **Command**: `/Volumes/XS1000/Applications/Zeus.app/Contents/MacOS/Zeus --benchmark-speed --live --trials 10`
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

- **Command**: `/Volumes/XS1000/Applications/Zeus.app/Contents/MacOS/Zeus --benchmark-speed --live --trials 10`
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
