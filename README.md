<div align="center">

# ⚡ Zeus

**Skydive for free — DeepSeek-first, pure Swift 6 native macOS desktop agent (GUI + CLI + stdio MCP).**

Unified parity with **OpenAI Skydive** (*voice steering, dual Guide annotations & Act take-over, double-Esc stop, mouse takeover pause*) plus **GPU-compositor App-Level Privacy Blackouts**, **Set-of-Marks (`#1`, `#2`) grounding**, and architectural fixes for every known DeepSeek bug in Opensky, Open Skydive, Freefall, and DeskDive.

</div>

---

## Why Zeus Exists

| Capability / Fix | OpenAI Skydive | Opensky | Open Skydive | Freefall | DeskDive | ⚡ **Zeus** |
|---|---|---|---|---|---|---|
| **DeepSeek `deepseek-flash` First-Class Default** | No | Yes | Yes | Partial (#759) | Partial | **Yes (Default #1)** |
| **Flat `{"x":..,"y":..}` + Nested Target Parser** | N/A | Strict | Strict | Strict | Open PR #103 | **Fixed & Tested** |
| **Image + Display Dimension Prompting** | Native | Partial | PR #52 | Yes | Partial | **Always Embedded** |
| **Hover-Safe Click Execution (Zero Self-Pause)** | Native | Bug #291 | Experimental Mac | Good | Good | **ZEUS-Tagged CGEvent** |
| **Dual Guide (On-Screen Annotations) + Act Modes** | Yes | Partial | Yes | No | No | **Yes (`annotate` + `act`)** |
| **Live Mid-Task Steering** | Yes | Partial | Partial | No | No | **Yes (`steer`)** |
| **App-Level Privacy Blackout Shield** | **No** | No | No | No | No | **Yes (`SCContentFilter`)** |
| **Offline Local Vision + Whisper STT** | No | Yes | Yes | Yes | Yes | **Yes (Ollama + Whisper)** |
| **Stdio MCP Server + Signed macOS `.app`** | No | Signed DMG | Unsigned Mac | Signed Mac | Binary | **14-Tool MCP + Developer ID `.app`** |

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

### 3. Attach Zeus via 14-Tool Stdio MCP (Claude Code, Codex, Cursor, OpenCode, T3 Code)

```sh
/Volumes/XS1000/Applications/Zeus.app/Contents/Helpers/zeus setup-mcp --client claude
```

Or use directly in your MCP configuration (`zeus_status`, `zeus_screenshot`, `zeus_ocr`, `zeus_inspect_ui`, `zeus_click`, `zeus_type`, `zeus_hotkey`, `zeus_scroll`, `zeus_drag`, `zeus_open_app`, `zeus_annotate`, `zeus_clear_annotations`, `zeus_list_displays`, `zeus_run_task`):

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
