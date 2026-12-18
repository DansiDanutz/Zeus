# Zeus v2.0.0 ("Skydive Edition" / Kydive Safety) — Reliability, Streaming & UX Architecture

_Integrated on Zeus `main` (18 December 2026) combining Skydive UI/Streaming speed with DSH/Kydive fail-closed safety._

This release brings **Zeus v2.0.0** to full **OpenAI Skydive** UX & speed parity while keeping the pure Swift 6 native macOS engine, DeepSeek `deepseek-flash` default, 15-tool MCP server, and multi-model fallback chain.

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
- **60fps Flying Lightning Companion & Edge Glow**: `ZeusFlight` quadratic Bezier upward-arc flight with velocity tilt, 6-dot trail, landing ripple, and subtle screen-edge aura glow.
- **SSE Streaming DSL + 0ms Contextual Fast Router**: `StreamCommandParser` executes line 1 while line 2 streams, and `FastCommandRouter` runs common navigation/open/URL/focused-type/unique-element commands locally in 0ms.
- **I Talk, Zeus Acts (Silent by Default)**: `voiceSpeakBackEnabled` defaults to `false` (zero Python TTS worker processes on startup), paired with live on-device `SFSpeechRecognizer` streaming words into the pill (`LiveSpeechRecognizer`) and crisp synthesized native sound cues (`ZeusSoundCues`).
