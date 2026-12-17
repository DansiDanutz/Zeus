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
- **Guide Mode**: Blocks all mutating desktop actions (`click`, `type_text`, `hotkey`, `drag`, `open_app`) while allowing non-destructive visual `annotate` overlays.
- **Physical Takeover**: Moving your physical mouse or pressing a key pauses Zeus immediately.
- **Emergency Kill Switch**: Double-tapping `Esc` (< 600ms) stops Zeus immediately.
- **Safe Subprocess Invocation**: `whisper-cli` is invoked directly via `Process` with fixed argument arrays (no shell interpolation).
