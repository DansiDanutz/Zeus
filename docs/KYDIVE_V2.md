# Zeus v2.0.0 ("Skydive Edition" / Kydive Safety) — Reliability, Streaming & UX Architecture

_Integrated on Zeus `main` (18 December 2026) combining Skydive UI/Streaming speed with DSH/Kydive fail-closed safety._

This release brings **Zeus v2.0.0** to full **OpenAI Skydive** UX & speed parity while keeping the pure Swift 6 native macOS engine, DeepSeek `deepseek-flash` default, 22-tool MCP server, and multi-model fallback chain. Post-release parity work adds the Skydive Ink DSL overlay (`pen1..7`, `eraser`, `bg`, `selection`, shapes/labels), the History Replay Console (JSONL + optional SQLite backend), Blossom Metal glass, the XPC helper, **Remote Desktop** (JPEG/H.264/H.265 over WebSocket with a browser player, pairing codes and remote input), **Session Movie Export** (replay-card `.mov` with optional AAC narration and embedded instructions metadata), a **voice decision-model tier** (local rules + optional Ollama first-token logprobs), **custom instructions** (up to 32 KiB, injected into every planner prompt), **step/cost budgets**, and **video-pump back-pressure** notices.

## Implemented Safety & Resilience Guarantees (Kydive Integration)

### DeepSeek responses fail closed
- `finish_reason` and `refusal` are carried on `PlannerResponse` and enforced on both JSON tool calls and SSE streaming paths.
- A `length` response is retried with a concise correction request (and on SSE streams with zero yielded actions, fails back to the retry loop rather than silently completing). Truncated tail lines in a partial SSE stream are never flushed.
- `content_filter`, `insufficient_system_resource`, `aborted`, and provider `refusal` stop immediately without executing unvalidated actions.
- Plain prose no longer becomes an implicit `done` action; completion requires an explicit `done` command or structured tool call.
- DeepSeek-specific `thinking` / `reasoning_effort` fields are scoped to `.deepseek`, and `max_tokens` is omitted on `.deepseek` so non-thinking mode receives its 8K API default and thinking mode receives its 64K default.

### Privacy blackouts cover text as well as pixels
- `AccessibilityInspector.privacyFilteredSnapshot(_:blackoutBundleIDs:)` removes window titles, focused values, and Accessibility elements whenever the frontmost app is in `privacyBlackoutBundleIDs` or belongs to Zeus.

### Pause and steering are execution boundaries
- `AgentSession` tracks an `interruptionEpoch` bumped on `pause`, `resume`, `steer`, and `setInteractionMode`.
- In-flight plans (both SSE streaming and standard JSON) produced under an older epoch are discarded and re-observed before dispatching any mutating action.
- `AppController.emergencyStop()` cancels `activeTask` immediately so in-flight network requests terminate cleanly.
- `⌃Space` (voice) and `⌥Space` (command bar) are recognized by `TakeoverGuard.isReservedShortcut` so pressing them steers an active run rather than triggering a false human-takeover pause.

### Post-action frame barrier & modifier order safety
- `ScreenCapturing.invalidateCachedFrame()` enforces a fresh frame wait on `LiveScreenStream` after every mutating action.
- `SafetyGate.normalizeChord` sorts modifier keys canonically (`cmd`, `ctrl`, `opt`, `shift`) so reordered destructive hotkeys like `shift+cmd+w` cannot bypass confirmation.

## Speed & UX Architecture (v2.0.0)
- **Top-Center Morphing Liquid-Glass Pill**: `276×44` compact idle pill (`[Zeus]` + `Talk or type…` + Mic/Send) expanding cleanly to `410` on hover/focus/listening/action with 6-octave voice mountain wave (`VoiceRidgeWaveView`) and frosted sheet only when needed.
- **Blossom Metal Liquid Glass**: Skydive's native `BlossomSurface.metal` + `DockMotionBlur.metal` (21-tap shutter) render behind the pill row and as a circular cursor orb through a transparent 60fps `MTKView`; state accents (idle blue, listening emerald, acting gold, done emerald), mic-driven phase/sway/breath, Reduce Motion support, and a SwiftUI fallback.
- **60fps Flying Lightning Companion & Edge Glow**: `ZeusFlight` quadratic Bezier upward-arc flight with velocity tilt, 6-dot trail, landing ripple, and subtle screen-edge aura glow.
- **SSE Streaming DSL + 0ms Contextual Fast Router**: `StreamCommandParser` executes line 1 while line 2 streams, and `FastCommandRouter` runs common navigation/open/URL/focused-type/unique-element commands locally in 0ms.
- **Global Hotkeys & XPC Helper**: `ZeusHelper` (`com.danslab.zeus.agent`) is an embedded LaunchAgent/Mach-service helper with Carbon global hotkeys that outlive the main app, optional borrowing of conflicting Spotlight/input-source symbolic shortcuts (persisted, restorable), and a shared `ShortcutSpec` parser. Manage via `zeus helper [status|ping|sync|restore]` or Settings → **Global Hotkeys & XPC Helper**.
- **I Talk, Zeus Acts (Silent by Default)**: `voiceSpeakBackEnabled` defaults to `false` (zero Python TTS worker processes on startup), paired with live on-device `SFSpeechRecognizer` streaming words into the pill (`LiveSpeechRecognizer`) and crisp synthesized native sound cues (`ZeusSoundCues`).
- **Remote Desktop & Movie Export**: `zeus remote serve` (or Settings → Remote & Export) starts the embedded Network.framework server (`/`, `/stream`, `/status`) on `127.0.0.1` by default (`--lan` / Settings opts into all interfaces and always forces pairing); browsers decode H.264/H.265 via WebCodecs (JPEG fallback), pair with a 6-digit code that rotates on a 5-minute TTL and after 5 failed attempts (exponential lockout + disconnect), and `Origin` is validated on `/stream` against cross-site WebSocket hijacking. Remote pointer/keyboard events pass through `SafetyGate` and `AuditLogger`. LAN HTTP is unencrypted; `/status`, `zeus remote`, and Settings expose the `tailscale serve --bg http://127.0.0.1:<port>` HTTPS hint for phone/remote use. Each session persists real step screenshots (`<sessionID>-frames/step-N.jpg`, owner-only, pruned with the transcript) and `zeus movie export` replays them automatically (replay cards remain the fallback), optionally muxing narration and embedding instructions; MCP `zeus_movie` paths are confined to `~/Movies/Zeus` + home audio files.
- **Decision Model, Custom Instructions & Budgets**: the rules-based `SpeechDecisionModel` (with optional `OllamaLogprobClassifier` first-token probability for ambiguous speech) filters live voice into background / addressed / done / risky before planning. `customInstructions` (≤ 32 KiB) append to every planner prompt; `SessionBudget` announces step/cost warnings at 80 % and exhaustion at 100 %; `VideoPumpPacer` reports when the model falls behind the live video pump.
