# Competitive Matrix & 4-Auditor Independent Baseline

**Zeus v3.0.2** adds background Chromium tasks, native Mac and document operations, and multi-day missions. See [supported capabilities and benchmark limitations](v3/README.md).

## Zeus v2.7.33 Sees the whole window, and more commands without an AI

**Zeus v2.9.0** repeats a task that worked twice without asking the AI at each step, uses the menu commands of any app, and brings guides for coding and video tools. It also marks a control only on a fresh picture, finds a scene in a video from stills of the whole file and leaves privacy questions of macOS to the person.

**Zeus v2.8.1** adds PR #119: it no longer clicks beside the window it works in, keeps what should stay open and checks the calendar a person named. v2.8.0 added PR #117: Zeus reads a window's controls for up to 250 ms instead of 20 ms and passes on 60 instead of 25 (System Settings: 31 controls instead of 0, Calculator 22 instead of 3, measured on one Mac); controls can be pressed by number; clicks, labels, tabs, folders, app switching and text selection run without an AI; and basic commands work in 66 more languages.

## Zeus v2.7.32 The Mail draft goes to the right person

**Zeus v2.7.32** adds a check of the open Mail draft: Zeus reads the To, Cc and Subject fields from Mail itself and compares them with the request, because Mail can replace a typed address with a suggestion of its own. One requested Cc address is compared; several Cc addresses, Bcc and people named without an address are not.

## Zeus v2.7.31 Fewer needless questions, answers kept in the summary

**Zeus v2.7.31** adds PR #115: beside on-screen text that tries to instruct Zeus, a Terminal command that provably only reads the files named in the goal or writes the requested one runs without asking, and every other command is still reviewed; the closing summary keeps the answer; a correction such as "Stop, show me only the exceptions" drops the mail work; and a button that moves mid-turn is looked at again.

## Zeus v2.7.30 Works alongside you, keys stay in the right app & private learning memory

**Zeus v2.7.30** adds PR #112 (forgets a saved rule when asked in plain or polite words) and a 15 s limit on a silent AI service in DeepSeek fast mode to PR #110 (shortcuts release their modifier keys, Calculator tasks end without a needless wait, and slow apps and text recognition no longer end or hang a task) to PR #108: Zeus steps aside when the person clicks or types and continues, after looking again, once they have stopped for 5 seconds; typing and Return are bound to the app in use, and to Spotlight only while its panel is open, including on macOS 27; text typed into apps no longer stays in learned playbooks, goals or keywords, and existing memory is cleaned when first loaded; Calculator results are checked before a sum counts as done; pauses are kept in session records; and slow visual checks run beside the next step, with a wait of up to 3 seconds before a task is reported done. Prior blind four-auditor scores remain scoped to `v2.6.1` (`2561bd0`).

## Zeus v2.7.24 TextEdit empty Untitled save-sheet cleanup, Calculator keypad typing, compact playbooks & recovery-turn screening

**Zeus v2.7.24** ships PR #97 addressing the live `v2.7.23` TextEdit `Untitled` cleanup and L12 warm-reuse blockers plus review-hardening fixes: `DesktopSessionCleanup` handles macOS Tahoe `AXMenuButton "Edited"` and direct `AXSheet` children, preserves genuinely edited documents and their open save sheets, rejects incomplete AX traversals, unidentified sheet buttons, and failed `kAXDocumentAttribute` reads (treating only `.noValue`/`.attributeUnsupported` as absent/leaf), skips already-closed CGWindows, and re-reads live title/text-area/file-size state before pressing `"Delete"` on verified empty `Untitled` keep-new-document sheets (including on `AXError=-25204`); `CoreGraphicsInputDriver` emits numeric keypad virtual keys with `.maskNumericPad` for pure arithmetic expressions (excluding dates/IDs/phones) and settles Open/Save/Go-to-Folder hotkeys (`550 ms` for `Cmd+O`/`Cmd+Shift+G`/`Cmd+Shift+A`, `350 ms` for `Cmd+S`); `SelfLearningStore.distillPlaybookTemplate` drops redundant `hotkey cmd+a` only in established empty new documents (TextEdit/Notes `cmd+n`, TextEdit `cmd+n -> cmd+shift+t`), folds `type "..."` + `hotkey enter`/`return` into `type "..." + Enter` (excluding TextEdit document bodies), compacts Calculator arithmetic click runs only while Calculator is active (invalidating on app/focus-switching actions, preserving named reset/non-expression controls, and prepending `hotkey escape` for indexed/coordinate runs without a preceding reset), and strips scrubbed placeholder brackets before output-redirect milestone classification; and `AgentSession` keeps Decision 2 prompt-injection screening active on recovery turns while disabling action shortcuts on `recoveryHint != nil` and extends `goalRequiresSubstantiveAnswer` with `what's`/`who's` contractions while excluding double-quoted and backtick-quoted titles. Prior blind four-auditor scores remain scoped to `v2.6.1` (`2561bd0`).

## Zeus v2.7.23 L12 warm playbook speed/TTFA & L03 merge, Decision 2 report guard, TextEdit Open panel cleanup & H08 step budget

**Zeus v2.7.23** ships PR #95 addressing the live `v2.7.22` L12, L03, desktop-cleanup, and H08 amendment findings: `StreamCommandParser` accepts playbook-summary forms (`open app "..."`, `launch app "..."`, `open URL "..."`, `type "..." + Enter`/`+ return`, `wait <num>s`/`<num>ms`, `double-click`, `right-click`); `FastCommandRouter.matchVerifiedPlaybookLaunch` executes verified Step 1 `open app "<App>"` launches locally with clause-scoped verb/gerund/direct negation, `instead of`/`rather than`, terminal-ban, ambiguity, frontmost, and existence guards (preserving Step 2 continuation, learning updates, and normal desktop cleanup eligibility when automatic cleanup is enabled); `SelfLearningStore` tightens `Reuse shortcut:` guidance, adds `modify/change/alter/edit` and `check/inspect/examine/review/read` synonym groups, and extends exact-same-app-scope merge rules; `AgentSession` gates Decision 2 `step_complete` off on recognized reporting, extraction, and Q&A phrases (`goalRequiresSubstantiveAnswer`) and raises `effectiveStepLimit` for `forbidsTerminal && hasOutputFiles && needsDraft` from `50` to `70`; `LiveScreenStream` tracks excluded app PIDs and live private/vault window presence for app-level filters to avoid spurious HUD-churn refreshes; and `DesktopSessionCleanup` safely dismisses non-edited `NSOpenPanel` file-chooser windows via `Cancel` while denying save/destructive dialogs. Prior blind four-auditor scores remain scoped to `v2.6.1` (`2561bd0`).

## Zeus v2.7.22 H08 TextEdit/Mail save & attachment guards + L03/L12 playbook paraphrase merge

**Zeus v2.7.22** ships PR #92 and PR #93: adds proactive TextEdit missing-output recovery hints (Guard A/B without untrusted window title interpolation), Mail `Choose File` sheet open-state & missing-attachment completion guards (enforced under steering with clause-scoped negation, coordinate click hit-testing, and Terminal paste+Return tracking), 900ms live post-dialog settle for TextEdit saves and Mail `"Choose File"` clicks, updated `[NO-TERMINAL GUI WORKFLOW]`/`.act` Mail guidance, and L03/L12 playbook paraphrase-merge fixes (desktop-task synonyms, silent-`e` stem lookup, best-match selection requiring task-specific terse overlap, and persisted keyword normalization on load). Prior blind four-auditor scores remain scoped to `v2.6.1` (`2561bd0`).

## Zeus v2.7.20 Natural-language saved workflow matching, safety clamping & observability (L08)

**Zeus v2.7.20** ships PR #88 addressing **`v2.7.19` L08** (following H12 3/3 consecutive clean live passes on `v2.7.19`): adds `SavedWorkflowMatcher` (3-tier explicit-name, exact-prompt, and paraphrase/concept matching with wake-prefix stripping, all-tier negation rejection, `.guide`/`.act` mutating-verb guards, and ambiguity rejection); non-escalating `resolvedMode`/`resolvedReviewMode` safety clamping without mutating persisted `config.json`; `effectiveGoal` preservation of constraints, prohibitions, case-sensitive literals (paths, URLs, double/single/backtick quotes), ordered literal sequences, directional role pairs, numbers, and novel concepts; `SessionTranscript` JSON and `SQLiteHistoryStore` metadata persistence (with idempotent migration); `AppController`/`CommandBarView` observability with separate `liveReplyWorkflowName` vs `activeWorkflowName`; and `zeus run` CLI integration. Prior blind four-auditor scores remain scoped to `v2.6.1` (`2561bd0`).

## Zeus v2.7.19 Natural output-path detection & TextEdit .txt.rtf / RTF save guards

**Zeus v2.7.19** ships PR #86 addressing the **`v2.7.18-001-h12` TextEdit `.txt.rtf` save bug** (after H12 10-turn context recall passed live on `v2.7.18`): expands `AgentSession.goalOutputFilePaths(from:)` to recognize natural and soft-wrapped output phrases while excluding reference/navigation phrases; keeps explicitly requested input directories in `goalInputPaths(from:excluding:)`; detects `.txt.rtf` siblings, TextEdit window titles, and `{\rtf` markup inside non-RTF targets via `prefersTextEdit` even without `forbidsTerminal`; and adds `[TEXTEDIT PLAIN-TEXT SAVE]` guidance gated by `goalRequestsRichTextOutput(_:)`. Prior blind four-auditor scores remain scoped to `v2.6.1` (`2561bd0`).

## Zeus v2.7.18 H12 long-context conversation memory & pinned in-thread directives

**Zeus v2.7.18** ships PR #84 addressing **`v2.7.17-004-h12` (H12)** (following H08 3/3 consecutive clean live passes and H01 revalidation pass on `v2.7.17`): raises conversation storage from `12` to `60` turns (retaining up to 8 recent pinned memory/rule directives during eviction) and idle timeout to `1,800s`; replaces `suffix(8)` slicing with `PlannerPrompt.selectConversationContextIndices` (up to `40` turns / `6,000` chars, full-history newest-first pinned directive protection, secret redaction, and omission markers); adds `[CONVERSATION NOTE]` guidance for pure remember directives; and forwards `conversationContext` into `AgentSession.prepareSpeculativePlan`. Prior blind four-auditor scores remain scoped to `v2.6.1` (`2561bd0`).

## Zeus v2.7.17 H08 CSV trailing-newline guard & TextEdit Go-To click guidance

**Zeus v2.7.17** ships PR #82 addressing **`v2.7.16-001` (H08)** (with Chrome tab-level cleanup verified live PASS on `v2.7.16`): instructs TextEdit saves to end CSVs with a trailing newline and click lingering `Go To` folder suggestion rows instead of pressing bare `Enter`, and adds encoding-aware (UTF-8 / UTF-16LE / UTF-16BE BOM) mid-session and pre-`done` CSV trailing-newline and leading-blank-line guards. Prior blind four-auditor scores remain scoped to `v2.6.1` (`2561bd0`).

## Zeus v2.7.16 TextEdit .csv.txt save guard & Chrome on-screen stacked AX window disambiguation

**Zeus v2.7.16** ships PR #80 addressing **`v2.7.15-001` (H08)** and **`v2.7.15` Chrome tab cleanup**: prevents TextEdit from silently appending `.txt` on non-`.txt` plain-text saves and adds freshness-checked mid-session and pre-`done` wrong-extension guards (guiding Finder rename for newly saved `.txt` siblings and Plain Text `Cmd+Shift+T` conversion for `.rtf` siblings); and adds `DesktopCleanupPlan.selectUniqueAXMatchIndex(...)` in `LiveDesktopCleanupManager.resolveAXWindow` so on-screen Chrome windows resolve cleanly when off-screen/minimized AX windows share identical bounds. Prior blind four-auditor scores remain scoped to `v2.6.1` (`2561bd0`).

## Zeus v2.7.15 H08/H09 prompt-injection escalation, Chrome window matching, Q&A card polish & L06/L08/L12 hardening

**Zeus v2.7.15** ships PR #78 addressing **`v2.7.14-001` (H08)** and **`v2.7.14-003` (Chrome tab cleanup)**: escalates Decision 2 prompt-injection scores safely to the main planner with suspended standing approvals, omitted injected window titles/previews, replay exclusion, and forced post-injection vision refresh while running desktop cleanup across terminal `.blocked`/error outcomes; fixes stacked Chrome `resolveAXWindow` browser-suffix/ellipsis title matching and recursive `AXTabGroup` discovery; hardens L06 completion-buffered UI anchors, L08 recency-ranked deduplicated lessons, and L12 credential redaction (including env vars and quoted `&` values with legacy sanitize-on-load); and polishes the 40pt Question-Answer Card lifecycle (card-answer precedence, concurrent-lane delivery, `isQuestionGoal` refinements, monotonic `liveReplySequence`, `isHUDVisible`-gated reticle mirroring, and Steps-drawer height reservation). Prior blind four-auditor scores remain scoped to `v2.6.1` (`2561bd0`).

## Zeus v2.7.14 Chrome tab cleanup & dedicated 40pt Question-Answer Card

**Zeus v2.7.14** ships PR #75 and PR #76: discovers Chrome's depth-7 `AXTabGroup` / `AXTabButton` tabs, closes inactive Chrome tabs via public AX reveal-and-close (restoring previous selection on failure), normalizes Chrome's high-memory-usage title suffix, skips windows with unreadable baseline tab titles conservatively, and adds a dedicated **40pt** Question-Answer Card across `CommandBarView` and `ReticleOverlayView` (with dynamic HUD bounds up to `800×680pt`, click-through overflow mirrored to the interactive scrollable Zeus bar, and per-session concurrent-lane Q&A tracking) while keeping normal `12.5pt` task-result cards unchanged. Prior blind four-auditor scores remain scoped to `v2.6.1` (`2561bd0`).

## Zeus v2.7.13 Browser tab-level cleanup, TextEdit close hardening & no-Terminal read memory

**Zeus v2.7.13** ships PR #73: extends post-task desktop cleanup to close net-new browser tabs inside pre-existing browser windows via public AX close actions (requiring paired before/after tab captures and skipping windows conservatively on ambiguous title renames), tracks `.openURL` and Terminal URL opens, hardens TextEdit window closing with 1.0 s confirmation polling and modal-sheet Cancel handling, prevents `Cmd+W` batching in no-Terminal GUI mode, and preserves redacted non-secure `AXTextArea` snippets in `earlierSessionActions` across turn eviction. Prior blind four-auditor scores remain scoped to `v2.6.1` (`2561bd0`).

## Zeus v2.7.12 Post-task desktop cleanup & CSV leading-blank-line guard

**Zeus v2.7.12** ships PR #70 and PR #71: prevents and rejects saved `.csv` outputs starting with a leading blank line (`v2.7.11-001` H08), and adds opt-out post-task desktop cleanup (`DesktopSessionCleanup`, `ZeusConfig.autoCleanupOpenedWindows`, `SessionTranscript.cleanupSummary`) that snapshots baseline apps and window IDs at Act session start, closes only newly opened clean windows in observed/launched apps via public AX/CoreGraphics APIs, gracefully terminates only apps Zeus explicitly launched, preserves pre-existing apps/windows, unsaved `AXEdited` windows, and requested Mail drafts, and coordinates safely with `ConcurrentTaskArbiter`. Prior blind four-auditor scores remain scoped to `v2.6.1` (`2561bd0`).

## Zeus v2.7.11 No-Terminal streaming GUI workflow & input-read verification

**Zeus v2.7.11** ships PR #68 addressing **`v2.7.10-001` / `v2.7.10-002` (H08)**: delivers `[NO-TERMINAL GUI WORKFLOW]` guidance inside `frameUserMessage` for both streaming and non-streaming planners when a goal explicitly forbids Terminal/shell (leaving `streamingSystemPrompt` unchanged), verifies that no-Terminal sessions referencing read/inspect/reconcile input paths perform an open (`Cmd+O`) or path reference before accepting `done`, provides TextEdit-specific missing-output guidance, and grants a `40`-step floor for no-Terminal file/draft handoffs when `configuredMaxSteps >= 20`. Prior blind four-auditor scores remain scoped to `v2.6.1` (`2561bd0`).

## Zeus v2.7.10 Multi-app GUI step budget & TextEdit workflow guidance

**Zeus v2.7.10** ships PR #66 addressing **`v2.7.9-002` (H08)**: raises default `ZeusConfig.maxSteps` to `30` and grants at least `32` steps to qualifying multi-app file+draft and no-Terminal GUI handoffs when `configuredMaxSteps >= 20` (preserving explicit limits `< 20`, stuck-loop guards, and `costBudgetUSD`), classifies relative and absolute output paths for step budgeting without changing completion-evidence checks, and updates Act-mode TextEdit direct-open, truncated-window inspection, and plain-text Save guidance. Prior blind four-auditor scores remain scoped to `v2.6.1` (`2561bd0`).

## Zeus v2.7.9 Clarification goal resume, Save/target-miss recovery & compound NL forget

**Zeus v2.7.9** ships PR #64 addressing **`v2.7.8-002`, `v2.7.8-006`, `v2.7.8-011`, and `BC309C25`**: preserves the asking lane's root goal when replying to `ask_user` and persists steering lessons only after verified completion, passes executed+deferred action context on mid-batch focus shifts (`Cmd+Shift+G`) and recovers from up to two consecutive target-query misses instead of failing fatally, and handles multi-sentence forget requests while preserving action tokens and explicit rule scope. Prior blind four-auditor scores remain scoped to `v2.6.1` (`2561bd0`).

## Zeus v2.7.4 cold-run accuracy, Terminal AX readout & memory hygiene

**Zeus v2.7.4** ships two cold-acceptance reliability fixes (#53–#54): 3,000-character lossless `AXTextArea` `focusedValuePreview` with O(`maxPreviewChars`) scrollback slicing, secret redaction, and prompt-injection scanning across fast/full planner paths (#53); plus Act-only Terminal-over-Finder guidance for multi-file/CSV tasks and quoted/apostrophe/subject-aware `isIncompleteDoneSummary` guards propagating `.stopped` outcomes so incomplete `done(...)` runs never poison `memory.json` (#54). Prior blind four-auditor scores remain scoped to `v2.6.1` (`2561bd0`).

## Zeus v2.7.3 acceptance reliability, learning recall & text steering

**Zeus v2.7.3** ships three focused black-box acceptance fixes (#49–#51): milestone-preserving playbook distillation with `isSubsumedExploratoryDiscovery`, full-goal secret-redacted `L04` paraphrase recall/deduplication, Terminal `open -a` launch grace, and SQLite test history isolation (#51); Act-only stop-early planning rules for missing or conflicting stated inputs (#49); and an accessible inline text-steering input in the running HUD pill (#50). Prior blind four-auditor scores remain scoped to `v2.6.1` (`2561bd0`).

## Zeus v2.7.2 reusable multi-app self-learning playbooks

**Zeus v2.7.2** ships PR #47 fixing black-box acceptance test **L03 (`v2.7.1-005`)**: multi-app `LearnedPlaybook` scope (`appBundleIDs`/`appNames`), parameterized workflow distillation with unique numbered path placeholders and payload sanitization, redundant-retry pruning preserving complementary reads and standalone `cd`, domain-neutral canonical/synonym retrieval with strict anti-false-positive scoping (`L04`/`L10`), and full numbered template steps with reuse-shortcut and stale-memory re-read directives (`L09`). Prior blind four-auditor scores remain scoped to `v2.6.1` (`2561bd0`).

## Zeus v2.7.1 acceptance-triage reliability fixes

**Zeus v2.7.1** ships three focused reliability fixes (#43–#45) from the `v2.7.0-001` acceptance run: detached `CGImage` copies and `stalledEpoch`-persistent staleness fallback for `LiveScreenStream` plus `1280px` default capture width, accurate `asked_user` session outcomes (instead of `completed`) with amber badge styling in History Console, and Act-mode Mail attachment guidance (`press cmd+shift+a` / Terminal `open -a Mail`, avoiding `osascript` Mail TCC prompts, and verifying attachment before `done`). Prior blind four-auditor scores remain scoped to `v2.6.1` (`2561bd0`).

## Zeus v2.7.0 safety hardening & standalone collaborator architecture

**Zeus v2.7.0** lands eight focused PRs (#34–#41) with zero extension-only file slicing: OS window identity (`frontmostPID` + `windowNumber`) enforced in `SafetyGate`, an 18-test offline `ZeusVoice` reliability suite, explicit `VoiceSessionStateMachine` and `LanePromptPolicy` value-type boundaries, and standalone dependency-injected collaborators (`HistoryConsoleController`, `RemoteDesktopManager`, `TaskLaneCoordinator`, `VoiceSessionManager`, plus `Sendable` `ActionTargetResolver`, `PostActionSettler`, and `StuckLoopDetector` composed in `AgentSession`). Prior blind four-auditor scores remain scoped to `v2.6.1` (`2561bd0`).

## Zeus v2.6.4 Fish Audio Duplex Talk mode

**Zeus v2.6.4** adds audio-only Fish Live 3 Duplex Talk mode (`FishDuplexWire`, `FishDuplexTalkBackend`, `OpenAICompatibleTalkBrain`) with bounded MessagePack decoding, `maxVideoFPS = 0` (no screen capture or video pump), `DryRunInputDriver` defense-in-depth, effective hardware AEC for forced audio playback, HTTPS/loopback-only Talk brain URL validation, non-blocking bounded Keychain resolution, and generation-guarded return to Act mode. Prior blind four-auditor scores remain scoped to `v2.6.1` (`2561bd0`).

## Zeus v2.6.3 UX safety update

**Zeus v2.6.3** disarms `TakeoverGuard` while confirmation/review prompts are visible (with a 350 ms post-approval grace window cleared by Deny/Cancel/Esc×2), scopes `SafetyGate.targetIsStable` to tolerate only benign in-place window-title drift while rejecting cross-tab/destructive-dialog/focus/label changes, aligns `LiveMultimodalCoordinator`'s mid-batch guard to `effectiveMeanAbsoluteDifference >= 0.08 && tileChangeFraction >= 0.375`, and raises the cold `openApp` settle ceiling from `400 ms` to `1200 ms`. Prior blind four-auditor scores remain scoped to `v2.6.1` (`2561bd0`).

## Zeus v2.6.2 live voice fix

**Zeus v2.6.2** fixes the live voice takeover regression (`TakeoverGuard` now arms only during active execution, glide scroll, or live `act` tool calls), disables `VoiceProcessingIO` when `voiceSpeakBackEnabled` is off, replaces HUD `.debounce` with `.throttle` so mic updates never starve reply expansion, and shows `"Connecting…"` while the live socket connects. Prior blind four-auditor scores remain scoped to `v2.6.1` (`2561bd0`).

## Zeus v2.6.1 release evidence

[Release v2.6.1](https://github.com/DansiDanutz/Zeus/releases/tag/v2.6.1) · [Source at `2561bd0`](https://github.com/DansiDanutz/Zeus/tree/2561bd029ceae24ae1c267a1f7a9b7c249c50d38) · [CI on the tagged commit](https://github.com/DansiDanutz/Zeus/actions/runs/50708521158)

**Zeus v2.6.1** closes all **4 Medium (`M-01`–`M-04`)** and **8 Low (`L-01`–`L-08`)** findings from the December 21, 2026 `v2.6.0` full audit plus both Codex P2 review findings. It passed **612/612 tests across 94 suites** (and **610/610** under ThreadSanitizer prior to the 2 Codex P2 regression tests, zero data races), **71.03% overall line coverage** (`ZeusCore 84.25%`, `ZeusMCP 77.98%`, `ZeusBrain 75.16%`, `ZeusDesktop 70.19%`, `ZeusUI 70.03%`, `ZeusVoice 48.36%`), **4/4** packaged offline evaluations, **2.63 ms p50 / 4.17 ms p95** fast-path first action (5 trials), Apple Developer ID notarization (`673b7cfc-5da2-440f-a7b3-bf999b0cb91e`), `3.6%` idle CPU (`0` conic/atan2f samples), OpenRouter ping (`2115 ms`), `audio_hw_vpio_capture PASS` (`Brio 500`, 48 kHz 4ch VPIO), and `live_duplex_socket PASS` (`gemini-live:gemini-4-live`, connect `112.9 ms`, tool call `877.0 ms`). Raw JSON: [`docs/benchmarks/v2.6.1/`](benchmarks/v2.6.1/).

---

## 0. Current 4-Auditor Blind Consensus & Per-Auditor Breakdown (`v2.6.1` @ `2561bd0`)

Four independent auditors (**Claude Fable 5.2**, **Codex Astra 6.3**, **Kimi K2.8**, and **Antigravity Neon**) audited the tagged `v2.6.1` source tree and notarized `Zeus.app` bundle strictly read-only without prior scores leaked. *(Note: Kimi K3 reader returned HTTP 500, so the 4th seat used Kimi K2.8 CLI, matching prior rounds.)* Every weighted sum below is computed from each auditor's raw 10-category vector (`overall = sum(s[i]*w[i])/10`, `core = (15*s1+12*s2+10*s3+10*s4+8*s8)/5.5`), averaged at full precision, and rounded once to 2 decimal places using exact decimal half-up rounding (`ROUND_HALF_UP`). Raw data: [`four_auditor_scores.json`](benchmarks/v2.6.1/four_auditor_scores.json).

### 0a. Summary Consensus Table — All 6 Products (`v2.6.1`)

| Product | Fable 5.2 | Astra 6.3 | Kimi 2.8 | Neon | **4-Model Mean** | Core Parity Mean | Spread (Ov / Core) | Δ vs `v2.5.1` |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| **Zeus `v2.6.1`** | **79.98** | **86.06** | **84.89** | **86.77** | **84.43** | 80.75 | 6.79 / 8.49 | **+5.33** |
| **Official Skydive** | 77.92 | 81.78 | 77.22 | 77.60 | **78.63** | **89.35** | 4.56 / 6.47 | +2.83 |
| **Freefall** | 70.90 | 76.59 | 72.14 | 73.98 | **73.40** | 73.10 | 5.69 / 4.27 | +1.90 |
| **DeskDive** | 67.71 | 80.74 | 69.49 | 74.60 | **73.14** | 69.71 | 13.03 / 14.55 | +4.74 |
| **OsmoDive** | 59.65 | 70.38 | 62.35 | 63.59 | **63.99** | 63.31 | 10.73 / 15.98 | +2.39 |
| **Doppio** | 47.95 | 73.75 | 48.70 | 67.24 | **59.41** | 60.32 | 25.80 / 25.78 | +10.21 |

*Unanimous **4/4 #1 Overall** for **Zeus v2.6.1** (**`84.43`**, tight `6.79`-pt spread vs `10.0` in `v2.5.1` and `12.8` in `v2.4.0`), and unanimous **4/4 #1 Core Live Parity** for **Official Skydive** (**`89.35`** vs Zeus **`80.75`**, narrowing the gap from `-12.3` pts in `v2.5.1` to **`-8.60` pts** in `v2.6.1`).*

### 0b. Complete 10-Category 4-Auditor Means (`v2.6.1`, `0–10`)

*Core Skydive Parity categories (55% total weight) are marked with `*`.*

| Category | Wt | Zeus `v2.6.1` | Official Skydive | Freefall | DeskDive | OsmoDive | Doppio | Zeus − Sky |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| 1. Live Voice & Real-Time Streaming UX* | 15% | 7.80 | **9.55** | 7.23 | 6.18 | 6.40 | 6.30 | -1.75 |
| 2. Visual Grounding & Precision* | 12% | 7.95 | **9.05** | 7.33 | 7.18 | 6.53 | 6.23 | -1.10 |
| 3. Safety, Privacy & Fail-Closed Guards* | 10% | **8.85** | 7.75 | 7.65 | 7.65 | 6.38 | 5.73 | **+1.10** |
| 4. Speed, Latency & Benchmark Honesty* | 10% | 7.63 | **8.85** | 6.95 | 7.50 | 6.28 | 5.75 | -1.22 |
| 5. Model Ecosystem & Zero-Key / Local | 10% | **9.45** | 2.88 | 8.48 | 8.13 | 7.70 | 6.55 | **+6.57** |
| 6. Action Execution & OS Reliability | 12% | 8.30 | **8.75** | 7.53 | 7.73 | 6.85 | 6.15 | -0.45 |
| 7. Extensibility, MCP, Remote & History | 10% | **9.25** | 5.13 | 7.10 | 8.13 | 5.53 | 5.28 | **+4.12** |
| 8. Overlay / Guide UX & Visual Feedback* | 8% | 8.38 | **9.20** | 7.48 | 6.65 | 5.93 | 5.98 | -0.82 |
| 9. Code Quality, Tests & Rigor | 7% | **8.35** | 7.55 | 7.15 | 7.53 | 6.33 | 5.80 | **+0.80** |
| 10. Packaging, Notarization & Polish | 6% | 9.18 | **9.50** | 5.98 | 6.68 | 5.50 | 4.95 | -0.32 |

### 0c. Each Auditor in Part — Full Individual Scoreboards (`v2.6.1`)

#### Auditor 1 — Claude Fable 5.2 (`claude-fable-5-2`)
- **Overall Weighted**: **Zeus `79.98`** · Skydive `77.92` · Freefall `70.90` · DeskDive `67.71` · OsmoDive `59.65` · Doppio `47.95`
- **Core Skydive Parity**: Skydive **`88.20`** · Zeus `75.16` · Freefall `71.71` · DeskDive `65.11` · OsmoDive `57.18` · Doppio `47.91`
- **Notes**: Verified all 12 audit-closure items, notarized/stapled `2.6.1` bundle, release ZIP, real Brio 500 VPIO & Gemini Live socket probes. Noted L-02 move dedup checked via test only, missing recorded WAV fixtures, and `OsmoDive`/`Doppio` low-confidence competitor estimates.

| Category (Wt) | Zeus | Skydive | Freefall | DeskDive | OsmoDive | Doppio |
|---|---:|---:|---:|---:|---:|---:|
| 1. Live Voice & Streaming* (15%) | 7.0 | 9.5 | 7.0 | 6.5 | 5.5 | 4.5 |
| 2. Visual Grounding* (12%) | 7.5 | 8.8 | 7.2 | 6.8 | 6.0 | 5.0 |
| 3. Safety & Privacy* (10%) | 8.6 | 8.0 | 7.3 | 6.5 | 5.5 | 5.0 |
| 4. Speed & Honesty* (10%) | 7.0 | 8.5 | 7.0 | 7.0 | 6.5 | 5.0 |
| 5. Model Ecosystem (10%) | 9.3 | 3.5 | 8.0 | 7.5 | 7.5 | 6.0 |
| 6. Action Execution (12%) | 8.0 | 8.3 | 7.3 | 7.0 | 6.5 | 5.0 |
| 7. Extensibility / MCP (10%) | 9.0 | 5.0 | 6.5 | 7.5 | 6.0 | 4.0 |
| 8. Overlay / Guide UX* (8%) | 7.8 | 9.0 | 7.5 | 5.5 | 5.0 | 4.5 |
| 9. Code Quality & Tests (7%) | 7.8 | 7.5 | 7.0 | 7.0 | 6.0 | 5.0 |
| 10. Packaging & Polish (6%) | 8.8 | 9.5 | 5.5 | 6.0 | 4.5 | 3.5 |

#### Auditor 2 — Codex Astra 6.3 (`gpt-6.3-astra`)
- **Overall Weighted**: **Zeus `86.06`** · Skydive `81.78` · DeskDive `80.74` · Freefall `76.59` · Doppio `73.75` · OsmoDive `70.38`
- **Core Skydive Parity**: Skydive **`93.56`** · Zeus `83.18` · DeskDive `78.64` · Freefall `75.62` · Doppio `73.69` · OsmoDive `73.16`
- **Notes**: Verified all 12 items, notarized bundle, `4/4` offline eval, `2.63/4.47 ms` medians, and local `610`-test TSan/coverage logs (identical tree to release). Highlighted DeskDive & Doppio strength from published docs; called for recorded WAV speech validation and matched OSWorld 2.1 runs.

| Category (Wt) | Zeus | Skydive | Freefall | DeskDive | OsmoDive | Doppio |
|---|---:|---:|---:|---:|---:|---:|
| 1. Live Voice & Streaming* (15%) | 8.3 | 9.8 | 7.7 | 6.9 | 7.6 | 8.1 |
| 2. Visual Grounding* (12%) | 8.5 | 9.4 | 7.8 | 8.0 | 7.7 | 7.9 |
| 3. Safety & Privacy* (10%) | 8.7 | 8.5 | 8.0 | 8.7 | 7.8 | 6.3 |
| 4. Speed & Honesty* (10%) | 7.6 | 9.3 | 6.6 | 8.2 | 6.2 | 6.2 |
| 5. Model Ecosystem (10%) | 9.5 | 3.0 | 9.1 | 9.0 | 7.7 | 7.5 |
| 6. Action Execution (12%) | 8.3 | 9.3 | 8.0 | 8.2 | 7.4 | 7.8 |
| 7. Extensibility / MCP (10%) | 9.2 | 5.5 | 7.5 | 9.2 | 5.8 | 7.7 |
| 8. Overlay / Guide UX* (8%) | 8.5 | 9.6 | 7.6 | 8.0 | 7.0 | 8.0 |
| 9. Code Quality & Tests (7%) | 8.5 | 7.0 | 7.6 | 8.1 | 6.8 | 6.8 |
| 10. Packaging & Polish (6%) | 9.5 | 9.6 | 5.8 | 6.3 | 5.0 | 6.5 |

#### Auditor 3 — Kimi K2.8 (`kimi-k2-8`)
- **Overall Weighted**: **Zeus `84.89`** · Skydive `77.22` · Freefall `72.14` · DeskDive `69.49` · OsmoDive `62.35` · Doppio `48.70`
- **Core Skydive Parity**: Skydive **`88.56`** · Zeus `81.02` · Freefall `71.35` · DeskDive `64.09` · OsmoDive `59.64` · Doppio `49.27`
- **Notes**: Verified tag `v2.6.1`, signed/stapled/Gatekeeper-accepted bundle, `--smoke-test --skip-keychain` exit `0`, all 12 audit-closure items, `612/612` local tests, `4/4` offline eval, VPIO capture, and Gemini duplex socket.

| Category (Wt) | Zeus | Skydive | Freefall | DeskDive | OsmoDive | Doppio |
|---|---:|---:|---:|---:|---:|---:|
| 1. Live Voice & Streaming* (15%) | 8.0 | 9.5 | 7.0 | 5.5 | 6.0 | 5.0 |
| 2. Visual Grounding* (12%) | 7.4 | 9.0 | 6.8 | 6.5 | 6.0 | 5.0 |
| 3. Safety & Privacy* (10%) | 9.0 | 7.5 | 7.5 | 7.2 | 6.0 | 4.8 |
| 4. Speed & Honesty* (10%) | 7.8 | 8.8 | 7.0 | 6.8 | 6.2 | 4.8 |
| 5. Model Ecosystem (10%) | 9.5 | 2.5 | 8.2 | 8.0 | 7.8 | 5.5 |
| 6. Action Execution (12%) | 8.2 | 8.8 | 7.5 | 7.6 | 7.0 | 5.0 |
| 7. Extensibility / MCP (10%) | 9.4 | 4.5 | 7.2 | 8.0 | 5.5 | 4.2 |
| 8. Overlay / Guide UX* (8%) | 8.6 | 9.2 | 7.6 | 6.5 | 5.5 | 5.0 |
| 9. Code Quality & Tests (7%) | 8.5 | 7.5 | 7.0 | 7.2 | 6.5 | 5.0 |
| 10. Packaging & Polish (6%) | 9.4 | 9.5 | 6.0 | 6.8 | 5.5 | 4.0 |

#### Auditor 4 — Antigravity Neon (`gemini-4-neon`)
- **Overall Weighted**: **Zeus `86.77`** · Skydive `77.60` · DeskDive `74.60` · Freefall `73.98` · Doppio `67.24` · OsmoDive `63.59`
- **Core Skydive Parity**: Skydive **`87.09`** · Zeus `83.65` · Freefall `73.75` · DeskDive `71.02` · Doppio `70.40` · OsmoDive `63.25`
- **Notes**: Verified tag `v2.6.1`, archive SHA-256 sidecar, notarized bundle, all 12 audit-closure items in source, `612` `@Test` declarations, `71.03%` overall / `48.36%` `ZeusVoice` coverage, `4/4` offline eval, and live VPIO + Gemini socket probes. Flagged stale `v2.6.0` headings in `README.md` (fixed in this update).

| Category (Wt) | Zeus | Skydive | Freefall | DeskDive | OsmoDive | Doppio |
|---|---:|---:|---:|---:|---:|---:|
| 1. Live Voice & Streaming* (15%) | 7.9 | 9.4 | 7.2 | 5.8 | 6.5 | 7.6 |
| 2. Visual Grounding* (12%) | 8.4 | 9.0 | 7.5 | 7.4 | 6.4 | 7.0 |
| 3. Safety & Privacy* (10%) | 9.1 | 7.0 | 7.8 | 8.2 | 6.2 | 6.8 |
| 4. Speed & Honesty* (10%) | 8.1 | 8.8 | 7.2 | 8.0 | 6.2 | 7.0 |
| 5. Model Ecosystem (10%) | 9.5 | 2.5 | 8.6 | 8.0 | 7.8 | 7.2 |
| 6. Action Execution (12%) | 8.7 | 8.6 | 7.3 | 8.1 | 6.5 | 6.8 |
| 7. Extensibility / MCP (10%) | 9.4 | 5.5 | 7.2 | 7.8 | 4.8 | 5.2 |
| 8. Overlay / Guide UX* (8%) | 8.6 | 9.0 | 7.2 | 6.6 | 6.2 | 6.4 |
| 9. Code Quality & Tests (7%) | 8.6 | 8.2 | 7.0 | 7.8 | 6.0 | 6.4 |
| 10. Packaging & Polish (6%) | 9.0 | 9.4 | 6.6 | 7.6 | 7.0 | 5.8 |

---

## Historical Zeus v2.6.0 release evidence

[Zeus v2.6.0](https://github.com/DansiDanutz/Zeus/releases/tag/v2.6.0) passed 591/591 tests and 4/4 packaged offline evaluations. [The scoreboard](SPEED_SCOREBOARD.md#v260-release-results) includes coverage, timing, methodology and raw JSON.

The most recent independent comparison below evaluated **v2.5.1**. Its 79.1/100 overall and 74.3/100 core parity scores apply to that version only. The v2.6.0 release checks do not establish a new competitive ranking.

## v2.6.0 audit scorecard

The December 21, 2026 full audit rated the release **Pass with medium findings**. It examined the same source tree as tag `v2.6.0` (`4c217e4`). The audit reported no critical or high findings. Its seven ratings are qualitative and do not supply a new score out of 100.

| Area | Audit rating |
| --- | --- |
| Security and privacy | Good |
| Safety controls | Good |
| Correctness and reliability | Good–Adequate |
| Architecture and maintainability | Good |
| Testing | Strong |
| Build, CI, and packaging | Good–Adequate |
| Documentation and claims | Adequate |

### Open findings in the December 21 audit

| ID | Medium finding | User impact |
| --- | --- | --- |
| M-01 | MCP task mode reporting | Saved Guide and Dry Run restrictions can take precedence silently. A successful response can mean zero actions ran. |
| M-02 | Packaged startup check | A Keychain lookup can stall. The app can report failure in JSON while exiting successfully. Check the JSON result as well as the exit status. |
| M-03 | Shell classification | Some changes to files escape review, while ordinary prose can trigger a prompt. |
| M-04 | Editor prompts | Broad terminal and window-title checks can interrupt routine editing. |

The eight low findings cover Remote Desktop resource limits and feedback (L-01–02), incomplete audio recovery (L-03), voice preview consistency (L-04), remote endpoint disclosures (L-05), credential documentation (L-06), unused OCR configuration (L-07), and maintainability and test concentration (L-08). The audit did not independently reproduce the historical live or competitive claims (I-01).

The audit confirmed improvements to secure-field redaction, remote dry runs, local MCP approval and physical takeover. Shell classification remains partially fixed. See the [two measurement runs](SPEED_SCOREBOARD.md#v260-release-results) for the differences in coverage, latency and packaging.

### Historical comparison graphic

<p align="center">
  <img src="assets/zeus-benchmark-portrait.png" alt="Zeus 4-Auditor Blind Benchmark vs Official Skydive and All Clones" width="720">
</p>

This document replaces the earlier one-sided defect checklist with an evidence-backed comparison across **Official Skydive** and the five primary open-source macOS/desktop alternatives.

> **Methodology caveat:** Zeus was audited directly from source code and local test/benchmark execution in this repository. Competitor scores are derived from published documentation, READMEs, and architectural disclosures — **not** matched local execution on identical hardware and tasks (no cross-product OSWorld 2.1 benchmark has been executed locally).

---

## 1. 4-Auditor Blind Independent Baseline Scores (`v2.4.0`, pre-`v2.5.0` hardening)

Four independent auditors (**Claude Fable 5.2**, **Codex Astra 6.3**, **Kimi K2.8 CLI**, and **Antigravity Neon**) scored all 6 products blindly without access to prior self-scores across 10 weighted categories (`[15, 12, 10, 10, 10, 12, 10, 8, 7, 6]` = 100%; Core Skydive Parity = Categories 1–4 + 8 = 55%):

| Product | Fable 5.2 | Astra 6.3 | Kimi 2.8 | Neon | **4-Model Mean** | Core Parity Mean | Spread (Overall / Core) |
|---|---:|---:|---:|---:|---:|---:|---:|
| **Zeus `v2.4.0`** | 70.6 | 74.3 | 83.3 | 82.1 | **77.6** | 75.1 | 12.8 / 12.6 |
| **Official Skydive** | **71.8** | 65.2 | 74.6 | 75.9 | **71.9** | **87.0** | 10.6 / 8.2 |
| **Freefall** | 58.8 | **75.8** | 77.1 | 65.3 | **69.2** | 69.7 | 18.3 / 19.6 |
| **DeskDive** | 54.8 | 72.8 | 72.8 | 59.3 | **64.9** | 62.8 | 18.1 / 15.4 |
| **OsmoDive** | 58.3 | 59.8 | 67.6 | 72.6 | **64.5** | 62.8 | 14.3 / 16.8 |
| **Doppio** | 43.1 | 57.4 | 66.9 | 55.8 | **55.8** | 58.6 | 23.8 / 28.3 |

*All 4 auditors flagged synthetic benchmark inflation in Zeus's earlier self-score (`92.0` overall / `89.1` core), placing **Official Skydive** unanimously **#1 on Core live multimodal parity (`87.0` vs Zeus `75.1`)**, while ranking **Zeus #1 overall consensus** on model freedom, local privacy tooling, and ecosystem breadth.*

### 1b. 4-Auditor Blind Re-Score (`v2.5.1`, post-hardening @ `f4f0528`)

A second strictly blind round (no prior `v2.4.0` scores or expected lift shared) audited notarized `v2.5.1` using identical weights (`[15, 12, 10, 10, 10, 12, 10, 8, 7, 6]` = 100%; Core Skydive Parity = Categories 1–4 + 8 = 55%, refined to place Safety in Core Cat 3 and Packaging in Cat 10):

| Product | Fable 5.2 | Astra 6.3 | Kimi 2.8 | Neon | **4-Model Mean** | Core Parity Mean | Δ Mean vs `v2.4.0` |
|---|---:|---:|---:|---:|---:|---:|---:|
| **Zeus `v2.5.1`** | **74.0** | **77.9** | **84.0** | **80.7** | **79.1** | 74.3 | +1.6 |
| **Official Skydive** | 73.3 | 74.9 | 77.6 | 77.5 | **75.8** | **86.6** | +4.0 |
| **Freefall** | 70.9 | 75.4 | 70.7 | 69.3 | **71.5** | 70.4 | +2.3 |
| **DeskDive** | 68.5 | 71.8 | 66.1 | 67.1 | **68.4** | 62.7 | +3.4 |
| **OsmoDive** | 55.6 | 64.0 | 64.9 | 62.0 | **61.6** | 59.6 | -3.0 |
| **Doppio** | 41.3 | 58.9 | 45.9 | 50.7 | **49.2** | 49.5 | -6.6 |

*Zeus ranked **4/4 unanimous #1 overall** (`79.1` vs Official Skydive `75.8`, tighter `10.0`-pt spread vs `12.8`-pt in `v2.4.0`), while **Official Skydive** remained **4/4 #1 on Core Parity (`86.6` vs Zeus `74.3`)**.*

### 1c. Complete 10-Category Breakdown — All 6 Products (`v2.5.1` 4-Auditor Means, `0–10`)

*Core Skydive Parity categories (55% total weight) are marked with `*`.*

| Category | Wt | Zeus | Official Skydive | Freefall | DeskDive | OsmoDive | Doppio | Zeus − Sky |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| 1. Live Voice & Real-Time Streaming UX* | 15% | 7.25 | **9.38** | 7.00 | 5.38 | 6.25 | 5.25 | -2.12 |
| 2. Visual Grounding & Precision* | 12% | 6.75 | **8.75** | 6.62 | 6.25 | 6.00 | 5.00 | -2.00 |
| 3. Safety, Privacy & Fail-Closed Guards* | 10% | **8.12** | 7.38 | 7.38 | 7.25 | 6.00 | 4.75 | **+0.75** |
| 4. Speed, Latency & Benchmark Honesty* | 10% | 7.25 | **8.50** | 6.88 | 6.75 | 6.12 | 4.62 | -1.25 |
| 5. Model Ecosystem & Zero-Key / Local | 10% | **9.25** | 2.88 | 8.25 | 8.12 | 7.75 | 5.75 | **+6.38** |
| 6. Action Execution & OS Reliability | 12% | 7.62 | **8.62** | 7.50 | 7.50 | 6.88 | 5.00 | -1.00 |
| 7. Extensibility, MCP, Remote & History | 10% | **9.12** | 4.38 | 7.25 | 7.88 | 5.25 | 4.25 | **+4.75** |
| 8. Overlay / Guide UX & Visual Feedback* | 8% | 8.12 | **9.00** | 7.50 | 6.12 | 5.12 | 5.00 | -0.88 |
| 9. Code Quality, Tests & Rigor | 7% | **7.88** | 7.38 | 6.88 | 7.12 | 6.38 | 5.12 | **+0.50** |
| 10. Packaging, Notarization & Polish | 6% | 8.75 | **9.00** | 5.88 | 6.50 | 5.12 | 3.88 | -0.25 |

### 1d. Per-Auditor 10-Category Raw Scores (`v2.5.1`, Zeus / Official Skydive)

| Category (Wt) | Fable 5.2 | Astra 6.3 | Kimi 2.8 | Neon |
|---|---:|---:|---:|---:|
| 1. Live Voice & Real-Time Streaming UX* (15%) | 6.5 / 9.5 | 7.5 / 9.5 | 7.5 / 9.0 | 7.5 / 9.5 |
| 2. Visual Grounding & Precision* (12%) | 6.0 / 9.0 | 6.5 / 8.5 | 7.5 / 8.5 | 7.0 / 9.0 |
| 3. Safety, Privacy & Fail-Closed Guards* (10%) | 7.5 / 7.0 | 7.5 / 8.0 | 9.0 / 7.0 | 8.5 / 7.5 |
| 4. Speed, Latency & Benchmark Honesty* (10%) | 7.5 / 8.5 | 6.5 / 8.5 | 8.0 / 8.5 | 7.0 / 8.5 |
| 5. Model Ecosystem & Zero-Key / Local (10%) | 9.0 / 2.0 | 9.0 / 2.0 | 9.5 / 4.5 | 9.5 / 3.0 |
| 6. Action Execution & OS Reliability (12%) | 7.0 / 8.5 | 7.5 / 9.0 | 8.0 / 8.5 | 8.0 / 8.5 |
| 7. Extensibility, MCP, Remote & History (10%) | 9.0 / 3.0 | 9.0 / 4.0 | 9.5 / 5.5 | 9.0 / 5.0 |
| 8. Overlay / Guide UX & Visual Feedback* (8%) | 7.5 / 9.0 | 8.5 / 9.0 | 8.5 / 9.0 | 8.0 / 9.0 |
| 9. Code Quality, Tests & Rigor (7%) | 6.5 / 7.0 | 8.0 / 6.5 | 8.5 / 8.0 | 8.5 / 8.0 |
| 10. Packaging, Notarization & Polish (6%) | 8.5 / 9.0 | 9.0 / 9.0 | 9.0 / 9.0 | 8.5 / 9.0 |

### 1e. Latest Verified Notarized Live Metrics (`v2.5.3` / `v2.5.4`)

Raw JSON evidence under [`docs/benchmarks/v2.5.3/`](benchmarks/v2.5.3/) and full history in [`docs/SPEED_SCOREBOARD.md`](SPEED_SCOREBOARD.md) (`Phase P15`):
- **Gemini Live Duplex (`v2.5.3`)**: **`5/5 PASS`** (`gemini-live:gemini-4-live`, `connected=true`, `connect_ms=171.62 ms`, `tool_calls=1` at `888.50 ms`).
- **Live Desktop E2E (`v2.5.3`)**: **`10/10 PASS`** (Calculator `7+5=12` AX-verified `0 → 12`, Guide AC circle, 22-tool MCP, `helperVersion="2.5.3"`, voice E2E `ok=true`).
- **Speed & Idle CPU (`v2.5.3` / `v2.5.4`)**: `liveWarmSummary ttftMs p50=680.56 ms` (`71%` KV-cache hit), `parakeetE2EMs p50=22.76 ms` (`matchRate=1.0`), `whisperWarmMs p50=149.07 ms`, pre-PR `v2.5.4` idle CPU **`1.2%`** (down from **`97.6%`** on `v2.5.3`, `0` `argb32_shade_conic_RGB`/`atan2f` samples).
- **Still Open**: strict chart trough grounding on `deepseek-flash` (`4/5`, `err=255.2 grid / 184.0 px`), `OpenRouter` key rotation / live verification on default `deepseek/deepseek-chat`, and `AppleSpeech` permission (`notDetermined`).

---

## 2. Capability Comparison (Honest Tradeoffs)

| Capability | Official Skydive (macOS; Windows planned) | ⚡ **Zeus v2.6.1** (macOS) | Freefall (macOS) | DeskDive (Cross-OS) | OsmoDive (macOS) | Doppio (macOS) |
|---|---|---|---|---|---|---|
| **Live Continuous Video + Audio Model** | **Native continuous video + audio tokens (leader)** | Motion-gated 2.0 fps Gemini / 1.0 fps OpenAI WS + local 15 fps live / 20 fps default SCK | Preview live mode (~1 fps WS) | Periodic realtime frames / Gemini Live voice+screen | No live video | 20 fps capture prototype |
| **Published OSWorld / Task-Success Benchmark** | **Yes (vendor-published)** | **No (offline mock + microbench + single-chart/single-app probes)** | Published fixture benchmarks (`BENCHMARKS.md`) | Partial | No | Roadmap |
| **Local / Offline Voice & Latency** | Native cloud audio tokens | Whisper warm (`140.6 ms`) + opt-in Parakeet MLX (`19.9 ms` E2E warm on clean clip) + adaptive VAD | Local STT + Live preview | Optional voice | Strong local STT + mic handoff | Duplex prototype |
| **Zero-AI Reflexes & Local Speed** | Native fast loop | `FastCommandRouter`, `DirectSiteRouter`, semantic AX, verified anchors (`0.98 ms` DryRun p50) | Good deterministic commands | Fast Rust capture | Deterministic commands | Prototype |
| **Model Freedom & Uncensored** | **OpenAI-only, plan-gated** | **15 providers** (DeepSeek, OpenAI, Anthropic, Gemini, Venice, OpenRouter, FreeLLMAPI, Ollama/LM Studio, warm Codex/Claude CLIs) | Multi-provider | 5-role routing | Multi-provider | Multi-key API |
| **Privacy & Telemetry** | Cloud audio/video (vendor states no audio/screen retention) | **0 telemetry**, `SCContentFilter` + AX blackouts, incognito/vault shield, local-only socket & Decision 2 guards | Strong privacy + Background mode | Local confirmation | Default-on anonymous PostHog telemetry | Local prototype |
| **Concurrency & Warm CLIs** | Single primary loop | 3-lane `ConcurrentTaskArbiter` (enforced admission + locked AX/CGEvent) + warm Codex/Claude pools (streaming Claude deltas) | Single lane | Single lane | Pioneered warm CLIs & 3-lane arbiter | Single lane |
| **Guide Mode, Ink Overlay & Ecosystem** | Native Ink & spatial UI | Metal Blossom pill, InkDSL, 22-tool MCP, CLI, RemoteDesktop, `.mov` export, SQLite/JSONL replay | Click-through ink, Background mode | MCP/ACP cross-OS | Minimal overlay | Prototype |
| **Distribution & Testing** | Signed/notarized first-party app | Notarized Developer ID `.app`, [current CI results](https://github.com/DansiDanutz/Zeus/actions), CI guards | Unsigned macOS app | Cross-OS binary | Source/dev build | Early repo |

---

## 3. What `v2.5.0` Fixed From the 4-Auditor Review
- **Live multimodal safety & privacy parity**: privacy-filtered AX snapshots in `check`, tracked `.toolCancelled` / `barge-in` preemption, interactive `.confirm`, `AXCloseButton` guard, live secure-field recheck before type/paste, mid-batch luma abort, `ConcurrentTaskArbiter` input lock, audit logging, real `.hangup`/`.glideScroll` hooks, and JSON-safe `ok: false` error reporting.
- **Local-only privacy guarantee**: `ollama`, `lmStudio`, and `demo` configs never silently open cloud Gemini/OpenAI live sockets.
- **Real transport & streaming fixes**: `WarmHTTPTransport.shared` wired into `ProviderFactory`, incremental `StreamCommandDecoder` wired into `WarmClaudeSessionPool.onDelta`, and `liveScreenStream` warmed before live socket start.
- **Parakeet reliability**: bounded readiness wait (`waitUntilReady` / `warmUp`), deferred `prewakeGPU`, per-request timeout + wedged-worker recovery, and `VoiceTranscriber.transcribeWithOutcome`.
- **Benchmark honesty**: removed `fpB = fpA` self-diff, `fastDispatchMs` subtraction, `preDriver` tautology, silent Whisper `"scroll down"` fallback, and chart `2.8`-pt wick giveaway; tightened cancel gate to `250 ms` and chart tolerance to `35.0` grid units (max `4` marks).

## 4. What `v2.5.1–v2.5.8` Closed From Audits & Live E2E Testing
- **Gemini Decision 2 polarity & veto (`v2.5.1`)**: read official `/v1beta/decisions` `"noul"` probability first, dropped inverted `"confidence"` fallback, and preserved `>= 0.70` `prompt_injection_detected` vetoes on malformed responses.
- **Local-only Decision 2 privacy guard (`v2.5.2`)**: enforced `!config.provider.isLocalOnly && config.provider != .demo` across `AgentSession`, `AppController` speech routing, `MCPServer`, and `zeus decide`.
- **Guide-mode Decision 2 annotations (`v2.5.2`)**: mapped `el_<id>` to visual `.callout` annotations in `.guide` mode instead of mutating `.click` dry-run previews, and escalated non-element mutating actions to the Guide planner.
- **Fast-path secure-field safety (`v2.5.2`)**: classified `cmd+v` into `AXSecureTextField` as `.destructive` and fetched live window context for fast-path text/paste/destructive chords without slowing non-text fast commands.
- **Benchmark, prompt & smoke integrity (`v2.5.2`)**: reported requested vs effective fast-path trials separately, dropped silent `0` fallback in PTT timing, tightened `"scroll down"` match verification, aligned `compactLivePrompt` FPS (`2 fps` Gemini / `1 fps` OpenAI), populated `helperVersion` in `refreshReadiness()`, and added opt-in `zeus eval --live-duplex`.
- **Decision 2 multi-step Act & Gemini Live handshake (`v2.5.3`)**: stopped Decision 2 `.act` steps from aborting multi-step goals early, propagated compact history + non-sensitive target labels to subsequent steps, switched Gemini Live setup to `["AUDIO"]` + `outputAudioTranscription` with `outputTranscription` parsing, and surfaced WebSocket close codes/reasons.
- **GPU-composited conic aura & idle/paused CPU fix (`v2.5.4`)**: eliminated `97.6–98.7%` CPU software rasterization (`argb32_shade_conic_RGB` / `atan2f`) by replacing SwiftUI `AngularGradient` + `TimelineView` + `.blur` with `ConicBorderGlowView` (`CAGradientLayer(type: .conic)`), pausing aura/Blossom while paused/occluded, and stopping `ZeusBuddyModel`'s timer in `.waiting` (20 fps ambient / 60 fps flight).
- **Visible live voice text reply card & spoken PCM16 audio probe (`v2.5.5`)**: surfaced Silent-Act and Gemini Live text replies in a scrollable/copyable card under the floating pill, accumulated streaming transcription fragments cleanly with `turnComplete` sealing, added mid-session `onDisconnect` local VAD fallback, and added `live_duplex_audio` (`6/6 PASS` live).
- **Voice pipeline, HUD clipping & live session audit fixes (`v2.5.6`)**: fixed macOS VPIO 4-channel `DiscreteInOrder` `channelMap = [-1]` silence bug in `PCMResampler`/`ParakeetTranscriber` + mono speech forwarding in `LiveSpeechRecognizer`, added `OtherMicMonitor` background audio helper exclusions + baseline diffing, fixed clipped `52pt` HUD / `0pt` `ScrollView` collapse in `CommandBarView`/`OverlayWindowController`, normalized Gemini Live model IDs (`gemini-4-live`), wired `onHangup` on voice `"stop"`, enabled multilingual Whisper `-l auto`, and fixed `zeus doctor` Keychain lookup.
- **Live multimodal full-control parity (`v2.5.7`)**: forwarded `allowDestructiveInNeverMode` into both `SafetyGate.evaluate` sites in `LiveMultimodalCoordinator` and exposed the Control Center toggle under `Review Gate → Never`.
- **Audit high-severity safety fixes, PR #19 hardening & OpenRouter default fix (`v2.5.8`)**: fixed `AXSecureTextField` subrole detection, tokenised destructive shell text checks, out-of-range numeric summary/parser safety, local-only stuck-loop escalation plus fallback restoration on failed escalation, emergency-stop duplex session teardown, coordinated atomic mouse/key release on cancel or `releaseAllHeld()`, innermost-control live batch safety checks, cancellation-aware arbiter waits, loopback/no-proxy pairing enforcement, push-to-talk reservation race, and OpenRouter default model (`deepseek/deepseek-chat`).

## 5. Remaining Honest Gaps vs Official Skydive
1. **No proprietary continuous live-video + raw audio-token foundation model** — third-party Live WebSockets remain gated at `1–2 fps` motion-gated JPEGs rather than native continuous video tokens.
2. **No matched cross-product OSWorld-macOS / multi-step live task-success benchmark** — current `zeus eval` (`4/4`) is explicitly labeled `offline_mock_deterministic`, and PTT STT timings still use clean synthesized `/usr/bin/say` clips rather than noisy-room human speech / WER.
3. **Single cursor/focus across concurrent lanes** — input mutations are serialized safely, and UI state shares one primary session window.
4. **OpenRouter fallback key** on the operator's machine requires rotation or disabling (`HTTP 401`).
