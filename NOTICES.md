# Third-Party Notices & Attributions

Zeus is an independent native macOS Swift 6 desktop and voice agent. Several architectural patterns and ergonomics in Zeus v2.3.0 were inspired by MIT-licensed open-source projects:

- **OsmoDive** (`https://github.com/shreyvaughn/osmodive`, MIT License) — Inspired warm persistent CLI sessions (`claude stream-json`, `codex app-server`), CoreAudio external-mic auto-yield, adaptive rolling room noise-floor VAD, NVIDIA Parakeet-TDT-0.6B-v2 8-bit MLX STT worker design, direct site/search URL routing, continuous reading glide scroll, relative scroll follow-ups, on-demand AX-first vision, Notification Center targeting, and Ridge-regression webcam gaze hints.
- **Freefall** (MIT License) — Inspired local instant-command routing, safety gate heuristics, and 1280px JPEG capture bounds.
- **OpenSky** (MIT License) — Inspired fast deterministic desktop command parsing.

Zeus includes zero telemetry/analytics and keeps camera frames strictly on-device. When a local-only provider (`ollama`, `lmstudio`, or `demo`) is selected, all audio, automation, live-socket, and Decision 2 calls stay strictly on-device. When a non-local cloud provider is configured with Live Multimodal Socket or Gemini Decision 2 enabled, microphone audio / motion-gated screen frames or accessibility context are streamed to the configured cloud vendor.
