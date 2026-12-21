# Zeus Security & Privacy Model

## 1. Credential Storage
Zeus resolves credentials in this order:
1. **macOS Login Keychain** (non-interactive lookup, no prompt).
2. **Environment variables**: `DEEPSEEK_API_KEY`, `OPENAI_API_KEY`, `ANTHROPIC_API_KEY`, `GEMINI_API_KEY`, `GOOGLE_API_KEY`, `MOONSHOT_API_KEY`, `OPENROUTER_API_KEY`, `FREELMAPI_API_KEY`, `FREELLMAPI_API_KEY`, `OPENUNCENSORED_API_KEY`, `VENICE_API_KEY`, `ZEUS_CUSTOM_API_KEY`, `FISH_API_KEY`, and `FISH_AUDIO_API_KEY`.
3. **Local OpenCode configuration** (`~/.config/opencode/opencode.json`) for `freellmapi`, `venice`, and `openrouter`.
4. **Interactive macOS Login Keychain lookup** (only when `allowInteractiveUI` is enabled).

CLI providers use their own authentication. Bounded async helpers (`resolveCredentialBounded`, `resolveFishAudioAPIKeyBounded`) prevent ad-hoc builds from stalling on `securityd`.

Audit logs and newly saved settings, readiness and learning files use owner-only permissions. Redaction protects known credential patterns and secure-field actions. Avoid entering secrets in goals, notes or prompts. Invalid settings are backed up next to the file when possible. If Zeus cannot recover the selected safety policy, it starts in Guide and dry-run mode.

## 2. What leaves your Mac

- Demo uses scripted actions. Ollama and LM Studio use the configured server, which may be on another computer. Local-only planning blocks cloud speech replies.
- DeepSeek, OpenAI, Anthropic, Gemini, Kimi, FreeLLMAPI, OpenRouter, OpenUncensored, Venice and custom HTTP endpoints can receive task prompts, images and UI context. ChatGPT CLI and Claude Code use their respective subscription clients. Choose a provider and endpoint you trust.
- Cloud speech and duplex sessions can transmit audio or text to the selected service. Remote Desktop streams a filtered view to paired clients. Use a private network and keep pairing enabled.
- Notification Center does not reliably expose the originating app for every banner. When any app is blacked out, Zeus omits the dedicated banner accessibility feed. Avoid displaying sensitive notifications during capture.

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
- **Terminal review** — In recognized terminal apps, and in code editors with a built-in terminal (VS Code and its forks, Zed, JetBrains IDEs, Android Studio, Nova, Xcode), Safe mode asks before submitting even an ordinary line when the focused pane is unknown or matches a terminal/console/shell label. When Accessibility clearly identifies a non-terminal editor/search control, ordinary editing stays low risk while destructive shell commands and chords still prompt. Inspect the entire line before approving. The app list is fixed and the keys are the default zsh and bash ones (Return, Ctrl+J, Ctrl+M, Ctrl+O): shell detection is heuristic and may miss other apps with an embedded terminal, custom key bindings, or a key sequence such as Escape followed by `a` in zsh.
- **Secure fields** — When Accessibility identifies a secure field, Zeus redacts typed and pasted action text in transcripts, audit entries, confirmation previews and planner history. Avoid putting secrets in task goals or steering instructions.
- **MCP task approval** — Start `zeus mcp --interactive` for a local, single-action prompt. The server denies requests requiring review when unattended, on prompt failure or after 45 seconds. Calling `zeus_run_task` with `"mode": "act"` under saved Guide mode or `"dry_run": false` under configured dry-run mode is rejected explicitly (`ok: false`, `policy_clamped: true`), and successful runs return `effective_mode`, `effective_review_mode`, and `dry_run`.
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
  - `AuditLogger` redacts bearer tokens and common provider API key prefixes (`sk-...`, `sk-ant-...`, `AIza...`, `gsk_...`, `ghp_...`, `xai_...`) before appending to `audit.jsonl`. Non-interactive `zeus` CLI inspection paths pass `allowKeychain: false` to avoid Keychain UI prompts, while `zeus mcp` resolves configured provider credentials via `KeychainStore` (non-interactive Login Keychain → environment variables → local OpenCode config for supported providers → interactive Login Keychain) without returning raw secrets in tool responses.
  - **Local Overlay IPC Mailbox**: `zeus mcp` (`zeus_annotate`, `zeus_clear_annotations`) communicates with the running `Zeus.app` GUI over a user-private `0700` `overlay-ipc` directory (`0600` command/ack JSON files, 120s TTL pruning, no listening network socket). Same-user processes share filesystem access to that mailbox without per-process peer authentication.

## 6. Signed & Notarized Auto-Update Verification (`ZeusUpdater`)
- Update discovery, checksum fetching, and artifact downloads enforce strict `https://` allowlisted GitHub Releases hosts (`api.github.com`, `github.com`, `objects.githubusercontent.com`, `release-assets.githubusercontent.com`, `github-releases.githubusercontent.com`) both initially and prior to following any HTTP redirect (`willPerformHTTPRedirection`).
- Before touching the installed bundle, `ZeusUpdater` verifies exact **SHA-256** digest equality against the release `.sha256` manifest, **`codesign --verify --deep --strict`**, pinned Developer ID **`TeamIdentifier=3RUJZ24Y76`**, Gatekeeper / Apple Notarization (**`spctl -a -t exec`**), and extracted `Info.plist` `CFBundleShortVersionString` parity against the advertised release (plus downgrade protection under an exclusive install lock), then replaces the target bundle atomically via `FileManager.replaceItemAt`.

## 7. Local Session Frames, Remote Desktop & Shortcut Helper (`v2.0.4`)
- **Local Session Transcript Screenshots**: `AgentSession` persists per-step captured frames (already filtered by the ScreenCaptureKit Privacy Blackout Shield before leaving the GPU compositor) next to session transcripts as `<sessionID>-frames/step-N.jpg` inside an owner-only `0700` directory (`0600` files). Old frame directories are pruned automatically alongside the 30-session transcript cap. `SessionMovieExporter` confines MCP output to `~/Movies/Zeus/*.mov` and optional audio to regular non-symlink files inside `$HOME`.
- **Remote Desktop (`RemoteDesktopServer`)**: Binds strictly to loopback (`127.0.0.1`) by default; `--lan` / `allowLAN` is explicit opt-in and always forces pairing. Enforces WebSocket `Origin` validation against `Host` (CSWSH guard), `16 KiB` HTTP header cap (`431`), `4 MiB` WebSocket frame cap, authentication on keyframe requests, 300s pairing-code TTL rotation, and 5-attempt exponential lockout with code rotation and disconnect. Every remote click, key, scroll, and text event runs through `SafetyGate` (including `AXSecureTextField`, `Guide` / dry-run blocking, and scroll delta range validation) and writes to `AuditLogger`. For remote/phone HTTPS access, prefer Tailscale Serve (`tailscale serve --bg http://127.0.0.1:<port>`) over plain LAN HTTP.
- **Shortcut Helper XPC Agent (`ZeusHelper`)**: The embedded `com.danslab.zeus.agent` Mach service enforces `NSXPCConnection.setCodeSigningRequirement` pinned to Zeus identifiers and the host Apple Developer Team ID (`3RUJZ24Y76`), fetches hotkey actions over authenticated XPC (`consumePendingAction`), and defaults `borrowSystemShortcuts` to `false` (explicit opt-in; restores original `com.apple.symbolichotkeys` entries on unregister/restore).
