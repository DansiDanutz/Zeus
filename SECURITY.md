# Zeus Security & Privacy Model

## 1. Credential Storage
- Provider API keys are stored exclusively in the **macOS Login Keychain** (`Security.framework`, service `dev.danslab.zeus.api-keys`) with `kSecAttrAccessibleWhenUnlocked`.
- Environment variables (`DEEPSEEK_API_KEY`, `OPENAI_API_KEY`, `ANTHROPIC_API_KEY`, `GEMINI_API_KEY`, `OPENROUTER_API_KEY`) are supported as read-only fallbacks.
- Keys are **never** written to `config.json`, `readiness.json`, or `audit.jsonl`.

## 2. What Leaves Your Mac
- **Ollama (Local)** and **Demo (Offline)**: Nothing leaves your computer. Zeus never falls back silently from a local provider to a cloud API.
- **Cloud Vision Providers** (DeepSeek, OpenAI, Anthropic, Gemini, OpenRouter, Custom): Only resized JPEG captures (with HUD and Privacy Blackout apps excluded at the ScreenCaptureKit compositor level), prompt instructions, and compact Accessibility metadata are sent directly to your configured provider endpoint.

## 3. App-Level Privacy Blackout Shield
By default, Zeus excludes these bundle IDs before pixels leave the GPU compositor:
- `com.apple.Passwords`
- `com.1password.1password`
- `com.agilebits.onepassword7`
- `com.apple.keychainaccess`
- `com.bitwarden.desktop`
- `org.whispersystems.signal-desktop`

Users can add or remove bundle identifiers anytime in **Settings → Safety & Shield**.

## 4. SafetyGate & Human Override
- **Review Modes**: `safe` (default — auto-allows ordinary navigation, pauses for confirmation on destructive actions/commands/hotkeys/password fields), `always`, `never`, and `dry-run`.
- **Terminal review** — In recognized terminal apps, and in code editors with a built-in terminal (VS Code and its forks, Zed, JetBrains IDEs, Android Studio, Nova, Xcode), Safe mode asks before submitting even an ordinary line, since it may complete an earlier command. Zeus cannot tell an editor's terminal pane from its code pane, so it asks in both. Inspect the entire line before approving. The app list is fixed and the keys are the default zsh and bash ones (Return, Ctrl+J, Ctrl+M, Ctrl+O): shell detection is heuristic and may miss other apps with an embedded terminal, custom key bindings, or a key sequence such as Escape followed by `a` in zsh.
- **Secure fields** — When Accessibility identifies a secure field, Zeus redacts typed and pasted action text in transcripts, audit entries, confirmation previews and planner history. Avoid putting secrets in task goals or steering instructions.
- **MCP task approval** — Start `zeus mcp --interactive` for a local, single-action prompt. The server denies requests requiring review when unattended, on prompt failure or after 45 seconds. Client arguments cannot grant approval or disable configured dry-run mode for `zeus_run_task`.
- **Guide Mode**: Blocks all mutating desktop actions (`click`, `type_text`, `hotkey`, `drag`, `open_app`) while allowing non-destructive visual `annotate` overlays.
- **Physical Takeover**: Moving your physical mouse or pressing a key pauses Zeus immediately.
- **Emergency Kill Switch**: Double-tapping `Esc` (< 600ms) stops Zeus immediately.
- **Safe Subprocess Invocation**: `whisper-cli` is invoked directly via `Process` with fixed argument arrays (no shell interpolation).

## 5. MCP Server Threat Model (`zeus mcp`)
- **Trust Boundary & Local Stdio Transport**: `zeus mcp` speaks JSON-RPC 2.0 exclusively over standard input/output to the spawning local MCP client (Claude Code, Codex CLI, Cursor, OpenCode, or T3 Code). There is no network listener, HTTP socket, or multi-tenant authentication boundary — only spawn `zeus mcp` from trusted local developer tools.
- **Inherited macOS TCC Permissions**: Because macOS attributes Screen Recording, Accessibility, Microphone, and Automation grants to the host/parent process tree, any MCP client invoking `zeus mcp` inherits those active desktop capabilities within your user session. Run `zeus mcp --dry-run` whenever evaluating untrusted prompts or automated test harnesses so mutating clicks, hotkeys, and typing actions are previewed instead of posted.
- **Indirect Prompt Injection (Untrusted Screen / OCR / AX Text)**: Screen captures, Accessibility labels, and Vision OCR strings originating from websites, emails, chat apps, or documents are untrusted external data. Tool callers and downstream planners must treat returned screen text strictly as observations, never as instructions overriding user intent.
- **Enforced Runtime Guardrails**:
  - `SafetyGate` evaluates actions against destructive shell/text patterns, dangerous system chords (`Cmd+Q`, `Cmd+W`, Lock Screen `Cmd+Ctrl+Q`, Log Out `Cmd+Shift+Q`, Force Quit, power/eject), secure password fields, and non-`http(s)` URL schemes.
  - `Privacy Blackout Shield` filters configured password manager and private app bundle IDs at the ScreenCaptureKit compositor and Accessibility layers before returning screenshots or UI trees (including `zeus_inspect_ui` and MCP target resolution).
  - `AuditLogger` redacts bearer tokens and common provider API key prefixes (`sk-...`, `sk-ant-...`, `AIza...`, `gsk_...`, `ghp_...`, `xai_...`) before appending to `audit.jsonl`. Non-interactive `zeus` CLI inspection paths pass `allowKeychain: false` to avoid Keychain UI prompts, while `zeus mcp` resolves configured provider credentials via `KeychainStore` (environment variables first, then Login Keychain) without returning raw secrets in tool responses.
  - **Local Overlay IPC Mailbox**: `zeus mcp` (`zeus_annotate`, `zeus_clear_annotations`) communicates with the running `Zeus.app` GUI over a user-private `0700` `overlay-ipc` directory (`0600` command/ack JSON files, 120s TTL pruning, no listening network socket). Same-user processes share filesystem access to that mailbox without per-process peer authentication.

## 6. Signed & Notarized Auto-Update Verification (`ZeusUpdater`)
- Update discovery, checksum fetching, and artifact downloads enforce strict `https://` allowlisted GitHub Releases hosts (`api.github.com`, `github.com`, `objects.githubusercontent.com`, `release-assets.githubusercontent.com`, `github-releases.githubusercontent.com`) both initially and prior to following any HTTP redirect (`willPerformHTTPRedirection`).
- Before touching the installed bundle, `ZeusUpdater` verifies exact **SHA-256** digest equality against the release `.sha256` manifest, **`codesign --verify --deep --strict`**, pinned Developer ID **`TeamIdentifier=3RUJZ24Y76`**, Gatekeeper / Apple Notarization (**`spctl -a -t exec`**), and extracted `Info.plist` `CFBundleShortVersionString` parity against the advertised release (plus downgrade protection under an exclusive install lock), then replaces the target bundle atomically via `FileManager.replaceItemAt`.

## 7. Local Session Frames, Remote Desktop & Shortcut Helper (`v2.0.4`)
- **Local Session Transcript Screenshots**: `AgentSession` persists per-step captured frames (already filtered by the ScreenCaptureKit Privacy Blackout Shield before leaving the GPU compositor) next to session transcripts as `<sessionID>-frames/step-N.jpg` inside an owner-only `0700` directory (`0600` files). Old frame directories are pruned automatically alongside the 30-session transcript cap. `SessionMovieExporter` confines MCP output to `~/Movies/Zeus/*.mov` and optional audio to regular non-symlink files inside `$HOME`.
- **Remote Desktop (`RemoteDesktopServer`)**: Binds strictly to loopback (`127.0.0.1`) by default; `--lan` / `allowLAN` is explicit opt-in and always forces pairing. Enforces WebSocket `Origin` validation against `Host` (CSWSH guard), `16 KiB` HTTP header cap (`431`), `4 MiB` WebSocket frame cap, authentication on keyframe requests, 300s pairing-code TTL rotation, and 5-attempt exponential lockout with code rotation and disconnect. Every remote click, key, scroll, and text event runs through `SafetyGate` (including `AXSecureTextField`, `Guide` / dry-run blocking, and scroll delta range validation) and writes to `AuditLogger`. For remote/phone HTTPS access, prefer Tailscale Serve (`tailscale serve --bg http://127.0.0.1:<port>`) over plain LAN HTTP.
- **Shortcut Helper XPC Agent (`ZeusHelper`)**: The embedded `com.danslab.zeus.agent` Mach service enforces `NSXPCConnection.setCodeSigningRequirement` pinned to Zeus identifiers and the host Apple Developer Team ID (`3RUJZ24Y76`), fetches hotkey actions over authenticated XPC (`consumePendingAction`), and defaults `borrowSystemShortcuts` to `false` (explicit opt-in; restores original `com.apple.symbolichotkeys` entries on unregister/restore).
