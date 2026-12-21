# Zeus Architecture Decision Records (ADRs)

## Execution boundaries

- **ZeusApp and ZeusUI** own the application lifecycle, SwiftUI settings, overlays, voice state and task lanes. Only the normal app launch starts a configured Remote Desktop listener. Verification commands do not start a listener.
- **ZeusCore** owns the policy and reporting model. SafetyGate checks review mode, Guide mode, risk and target stability. Approval applies to a single observed action. AgentSession, live voice, MCP and Remote Desktop each recheck relevant targets before dispatch.
- **ZeusBrain** plans turns, compares pre-action and settled windows, verifies outcomes and records redacted history. ConcurrentTaskArbiter serializes lane input. Pausing cancels in-flight input and waits for release. Interrupted clicks and text require checking the result before retrying.
- **ZeusDesktop** captures filtered frames, inspects accessibility state and posts input. RemoteDesktopInputDriver serializes transactions from clients of the same session. The updater checks archive integrity, signing identity and Gatekeeper before replacement.
- **ZeusVoice** owns recording, transcription and speech. The streaming microphone uses a generation counter to reject callbacks from replaced sessions. ZeusBrain routes duplex tools through live review and input arbitration.
- **ZeusHelper** serializes XPC shortcut registration and Carbon callbacks on the main thread. **ZeusMCP** uses JSON-RPC over standard I/O. Only a local interactive prompt can approve a gated MCP task action.
- **Distribution** targets Apple silicon. CI uses ad-hoc signing for bundle tests. Published releases require Developer ID signing, notarization, a stapled ticket and verification of the extracted archive.

## ADR-001: Pure Native Swift 6 (Zero External Dependencies)
- **Decision**: Build `ZeusCore`, `ZeusDesktop`, `ZeusBrain`, `ZeusVoice`, `ZeusMCP`, `ZeusCLI`, and `ZeusApp` purely on macOS 15+ Apple frameworks (`ScreenCaptureKit`, `Vision`, `ApplicationServices`, `CoreGraphics`, `AVFoundation`, `Speech`, `Security`, `SwiftUI`, `AppKit`).
- **Why**: Zero npm/node/Electron bloat, sub-20 MB footprint, native `SCContentFilter` exclusion of Zeus HUD & Privacy Blackout apps, native Apple Vision OCR, and direct Developer ID codesigning.

## ADR-002: Multi-Scale Deterministic Coordinate Normalization
- **Decision**: Embed `submitted_image_px` and `logical_display_pt` + `origin` + `scale` in every planner request and resolve `[0,1]`, `0..1000`, image pixel, Retina pixel, `box_2d`, `#element_id`, and semantic `query` targets through one unified `CoordinateNormalizer`.
- **Fixes**: Valen-Team/open-skydive PR #52 coordinate scaling mismatches across Retina and multi-monitor layouts.

## ADR-003: Tolerant ActionParser + Bounded Self-Healing Retry
- **Decision**: Normalize OpenAI `tool_calls` and fenced/raw JSON content, accepting nested `{"point":{"x":...,"y":...}}`, flattened `{"x":...,"y":...}`, arrays, `box_2d`, `element_id`, and `query` while strictly rejecting unknown extra fields or mixed/negative payloads and feeding crisp error corrections back to the model for up to 2 retries per step.
- **Fixes**: DeskDive PR #103 DeepSeek flat-target rejections.

## ADR-004: ZEUS-Tagged Synthetic Events & Pre-Move Stability Checks
- **Decision**: Tag every synthetic `CGEvent` with `.eventSourceUserData = 0x5A455553` (`ZEUS`), ignore `ZEUS`-tagged events in `TakeoverGuard`, and verify `frontmostBundleID` stability **before** moving the cursor instead of comparing post-hover pixels against pre-move patches.
- **Fixes**: Opensky issue #291 hover-induced false click pauses.

## ADR-005: Compositor-Level Privacy Blackout Shield
- **Decision**: Pass `privacyBlackoutBundleIDs` into `SCContentFilter(display:excludingApplications:exceptingWindows:)` so password managers and sensitive apps never enter capture buffers.
- **Advantage**: Solves OpenAI Skydive's unredacted whole-screen capture criticism at the macOS window-server level.

## ADR-006: Dual Act & Guide Modes + Live Mid-Task Steering
- **Decision**: Support `InteractionMode.guide` (uses `annotate` circles/boxes/arrows/callouts on click-through `NSPanel` with `sharingType = .none` and blocks mutating OS actions) alongside `InteractionMode.act` and real-time `AgentSession.steer(_:)` injection.
