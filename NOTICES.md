# Third-Party Notices & Attributions

Zeus is an independent native macOS Swift 6 desktop and voice agent. Several architectural patterns and ergonomics in Zeus were inspired by MIT-licensed open-source projects:

- **OsmoDive** (`https://github.com/shreyvaughn/osmodive`, MIT License) — Inspired warm persistent CLI sessions (`claude stream-json`, `codex app-server`), CoreAudio external-mic auto-yield, adaptive rolling room noise-floor VAD, NVIDIA Parakeet-TDT-0.6B-v2 8-bit MLX STT worker design, direct site/search URL routing, continuous reading glide scroll, relative scroll follow-ups, on-demand AX-first vision, Notification Center targeting, and Ridge-regression webcam gaze hints.
- **Freefall** (MIT License) — Inspired local instant-command routing, safety gate heuristics, and 1280px JPEG capture bounds.
- **OpenSky** (MIT License) — Inspired fast deterministic desktop command parsing. The phrases in `Sources/ZeusBrain/TranslatedCommands.swift` are taken from its `app/phrases.json`; its license is below.

Zeus includes zero telemetry/analytics and keeps camera frames strictly on-device. When a local-only provider (`ollama`, `lmstudio`, or `demo`) is selected, all audio, automation, live-socket, Decision 2, and `zeus eval --live-duplex` paths stay strictly on-device. For non-local providers (such as DeepSeek, Anthropic, Venice, or CLI subscriptions), enabling Live Multimodal Socket routes live microphone audio and motion-gated screen frames to **Google Gemini Live** (preferred when a Gemini key is present) or **OpenAI Realtime** (fallback when an OpenAI key is present), and enabling Gemini Decision 2 sends accessibility summaries or ambiguous voice transcripts to **Google Gemini (`/v1beta/decisions`)**.

## Opensky license

```text
MIT License

Copyright (c) 2026 Saad Kamal and Opensky contributors

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```
