# Zeus Speed Scoreboard (Skydive Architecture Benchmark Log)

Measured on macOS Sequoia/Darwin (`2560x1440` logical / Retina 2x ultrawide, Apple Silicon) using `/Volumes/XS1000/Applications/Zeus.app/Contents/MacOS/Zeus --benchmark-speed --live --trials 10` with `DryRunInputDriver` and isolated temp audit/session storage against live `deepseek/deepseek-flash`.

---

## Phase Summary Table

| Phase | Config / Highlight | Fast-Path p50 / p95 | Warm `cap` p50 | Warm `TTFT` p50 / p95 | Warm `first_action` p50 / p95 | Warm `step` p50 / p95 | Mean In Tokens | Multi-Turn Turn-4 Cache Hit |
| :--- | :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| **P0** *(baseline on `4a13123`)* | `1920px`, `grid=true`, `URLSession.shared`, `detail="high"`, stateless | 0.7 ms / 1.3 ms | 222.5 ms | 1208 ms / 2811 ms | 1554 ms / 3127 ms | 1630 ms / 3205 ms | 2092 in (39% cached) | **12%** (256 / 2189) |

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
