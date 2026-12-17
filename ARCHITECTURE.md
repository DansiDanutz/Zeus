# Zeus Architecture Decision Records (ADRs)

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
