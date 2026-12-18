# Contributing to Zeus

Thank you for helping improve Zeus! Zeus is a pure Swift 6 native macOS desktop & voice agent targeting **macOS 15+ (Apple Silicon)**.

## Prerequisites
- macOS 15+ with Xcode / Swift 6 toolchain (`swift --version` >= 6.0)
- Optional local runtimes for integration checks: `ollama`, `whisper-cli`

## Build & Test Commands

```sh
# 1. Verify zero forbidden SwiftUI observation macros
! grep -rnE '@State\b|@Entry\b|@Previewable\b' Sources/ZeusApp/ Sources/ZeusUI/

# 2. Verify single-source version synchronization
./scripts/check-version.sh

# 3. Build and run full Swift Testing suite
swift build
swift test --enable-swift-testing --disable-xctest

# 4. Run offline evaluation, demos, and microbenchmarks
swift run zeus eval
swift run zeus demo
swift run zeus demo --mode guide
swift run zeus bench --trials 3
```

## App Bundle & Signing Rules
- Building a local unsigned development bundle when you do not have an Apple Developer signing identity requires opting in explicitly:
  ```sh
  ./scripts/build-app.sh --no-install --allow-adhoc
  ```
- Distribution builds require a `Developer ID Application` certificate and `--notarize` cannot be combined with `--allow-adhoc`.
- Never hardcode user-specific home paths or machine-specific external volume names (`/Volumes/<Name>`) in tracked files; use `$HOME`, environment overrides (`ZEUS_INSTALL_ROOT`, `ZEUS_APP_BUNDLE`, `ZEUS_VOICE_PYTHON`, `ZEUS_VOICE_HOME`, `ZEUS_WHISPER_MODELS_DIR`), or runtime directory discovery.

## SwiftUI Rule (`Sources/ZeusApp/` & `Sources/ZeusUI/`)
- Do **not** use `@State`, `@Entry`, or `@Previewable` macros in `Sources/ZeusApp/` or `Sources/ZeusUI/`. Put persistent view state in an `ObservableObject` (`@ObservedObject`) or pass plain state parameters so SwiftPM CLI builds stay warning- and macro-plugin-free.

## Versioning & PR Checklist
- Bump the version in `VERSION` and `zeusVersion` in `Sources/ZeusCore/Models.swift` together (`./scripts/check-version.sh` enforces parity).
- Document user-facing changes in `CHANGELOG.md`.
- Add unit tests in `Tests/ZeusCoreTests/` (prefer `ZeusUI` tests for controller/theme/animation logic and `ContinuousClock` deadlines for async waits instead of short fixed polling counts).
- Never commit API keys, `.p8` keys, `.env` files, or personal filesystem paths.
