<div align="center">

# ⚡ Zeus

**Skydive for free — DeepSeek-first, pure Swift 6 native macOS desktop agent (GUI + CLI + 15-tool stdio MCP).**

Unified parity with **OpenAI Skydive** (*live ScreenCaptureKit video feed, voice input & TTS speak-back, dual Guide annotations & Act dedicated cursor, fast-path local command routing, background AX clicks, live mid-task steering, double-Esc stop, mouse takeover pause*) plus **GPU-compositor App-Level Privacy Blackouts**, **Self-Learning Memory (`memory.json`)**, **Set-of-Marks (`#1`, `#2`) grounding**, and architectural fixes for every known DeepSeek bug in Opensky, Open Skydive, Freefall, and DeskDive.

</div>

---

## Why Zeus Exists

| Capability / Fix | OpenAI Skydive | Opensky | Open Skydive | Freefall | DeskDive | ⚡ **Zeus v0.4.0** |
|---|---|---|---|---|---|---|
| **DeepSeek `deepseek-flash` First-Class Default** | No | Yes | Yes | Partial (#759) | Partial | **Yes (Default #1)** |
| **Flat `{"x":..,"y":..}` + Nested Target Parser** | N/A | Strict | Strict | Strict | Open PR #103 | **Fixed & Tested** |
| **Image + Display Dimension Prompting** | Native | Partial | PR #52 | Yes | Partial | **Always Embedded** |
| **Hover-Safe Click Execution (Zero Self-Pause)** | Native | Bug #291 | Experimental Mac | Good | Good | **ZEUS-Tagged CGEvent + Optional Background AX** |
| **Dual Guide (Annotations) + Act + Live Steer** | Yes | Partial | Yes | Partial | No | **Yes (`annotate` + `act` + `steer`)** |
| **Live Video Stream + Fast-Path Local Routing** | Live Video | Smart Router | No | Streaming + Router | Fast Capture | **`LiveScreenStream` + `FastCommandRouter` (0 ms)** |
| **Voice Input + Local Whisper + TTS Speak-Back** | Live Audio | Local Whisper | Bilingual ASR | Whisper + TTS | Voice Option | **`whisper-cli` + Apple Speech + `AVSpeechSynthesizer`** |
| **Self-Learning Playbooks & UI Anchors** | No | No | No | No | No | **Yes (`SelfLearningStore` + `zeus_memory`)** |
| **App-Level Privacy Blackout Shield** | **No** | No | No | No | No | **Yes (`SCContentFilter`)** |
| **Offline Local Vision (Ollama)** | No | Yes | Yes | Yes | Yes | **Yes (`qwen3-vl` / Ollama)** |
| **Stdio MCP Server + Signed macOS `.app`** | No | Signed DMG | Unsigned Mac | Signed Mac | Binary | **15-Tool MCP + Developer ID `.app`** |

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

### 1. Run Tests & CLI Immediately

```sh
swift test --enable-swift-testing --disable-xctest
./scripts/build-app.sh
/Volumes/XS1000/Applications/Zeus.app/Contents/Helpers/zeus doctor --check-bundle
/Volumes/XS1000/Applications/Zeus.app/Contents/Helpers/zeus demo
/Volumes/XS1000/Applications/Zeus.app/Contents/Helpers/zeus demo --mode guide
/Volumes/XS1000/Applications/Zeus.app/Contents/Helpers/zeus audit
```

### 2. Build & Install Signed `Zeus.app`

```sh
./scripts/build-app.sh
open /Volumes/XS1000/Applications/Zeus.app
```

### 3. Attach Zeus via 15-Tool Stdio MCP (Claude Code, Codex, Cursor, OpenCode, T3 Code)

```sh
/Volumes/XS1000/Applications/Zeus.app/Contents/Helpers/zeus setup-mcp --client claude
```

Or use directly in your MCP configuration (`zeus_status`, `zeus_screenshot`, `zeus_ocr`, `zeus_inspect_ui`, `zeus_click`, `zeus_type`, `zeus_hotkey`, `zeus_scroll`, `zeus_drag`, `zeus_open_app`, `zeus_annotate`, `zeus_clear_annotations`, `zeus_list_displays`, `zeus_run_task`, `zeus_memory`):

```json
{
  "mcpServers": {
    "zeus": {
      "command": "/Volumes/XS1000/Applications/Zeus.app/Contents/Helpers/zeus",
      "args": ["mcp"]
    }
  }
}
```

### 4. Hotkeys & Kill Switches
- `⌥Space`: Toggle floating Zeus Command Bar (invisible in all screenshots)
- `⌃Space`: Hold/toggle Voice Command via local `whisper-cli` (falls back to Apple Speech)
- `Esc` twice (`< 600ms`): Instant emergency stop
- Move mouse or press any key: Pause autonomous control and hand back to you

---

## Supported Providers
- **DeepSeek** (`deepseek-flash`, default; non-vision `deepseek-v4-pro` / `deepseek-reasoner` hidden unless explicitly enabled)
- **Ollama (100% Local)** (auto-discovers installed vision models such as `qwen3-vl:8b-instruct`; never falls back to cloud)
- **OpenAI**, **Anthropic**, **Gemini**, **OpenRouter**, **Custom OpenAI-Compatible**, and **Demo (Offline)**

---

## License
MIT — see [LICENSE](LICENSE).
