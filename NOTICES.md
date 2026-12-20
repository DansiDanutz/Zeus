# Third-Party Notices & Attributions

Zeus is an independent native macOS Swift 6 desktop and voice agent. Several architectural patterns and ergonomics in Zeus v2.3.0 were inspired by MIT-licensed open-source projects:

- **OsmoDive** (`https://github.com/shreyvaughn/osmodive`, MIT License) — Inspired warm persistent CLI sessions (`claude stream-json`, `codex app-server`), CoreAudio external-mic auto-yield, adaptive rolling room noise-floor VAD, NVIDIA Parakeet-TDT-0.6B-v2 8-bit MLX STT worker design, direct site/search URL routing, continuous reading glide scroll, relative scroll follow-ups, on-demand AX-first vision, Notification Center targeting, and Ridge-regression webcam gaze hints.
- **Freefall** (MIT License) — Inspired local instant-command routing, safety gate heuristics, and 1280px JPEG capture bounds.
- **OpenSky** (MIT License) — Inspired fast deterministic desktop command parsing.

Zeus includes zero telemetry/analytics and keeps camera frames strictly on-device. When a local-only provider (`ollama`, `lmstudio`, or `demo`) is selected, all audio, automation, live-socket, Decision 2, and `zeus eval --live-duplex` paths stay strictly on-device. For non-local providers (such as DeepSeek, Anthropic, Venice, or CLI subscriptions), enabling Live Multimodal Socket routes live microphone audio and motion-gated screen frames to **Google Gemini Live** (preferred when a Gemini key is present) or **OpenAI Realtime** (fallback when an OpenAI key is present), and enabling Gemini Decision 2 sends accessibility summaries or ambiguous voice transcripts to **Google Gemini (`/v1beta/decisions`)**.
