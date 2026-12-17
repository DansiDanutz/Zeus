import Testing
import ZeusCore
import ZeusDesktop

@Suite("SafetyGate")
struct SafetyGateTests {
    private let normalContext = WindowContextSnapshot(
        frontmostAppName: "Google Chrome",
        frontmostBundleID: "com.google.Chrome",
        windowTitle: "DeepSeek Platform",
        focusedRole: "AXTextField",
        isSecureTextFieldFocused: false
    )

    @Test("Flags destructive commands, hotkeys, labels, and secure fields")
    func classifiesDestructiveActions() {
        let rmText = DesktopAction.typeText(text: "rm -rf /tmp/something", submit: true)
        #expect(SafetyGate.classifyRisk(action: rmText, context: normalContext) == .destructive)

        let quitKey = DesktopAction.hotkey(keys: ["cmd", "q"])
        #expect(SafetyGate.classifyRisk(action: quitKey, context: normalContext) == .destructive)

        let deleteClick = DesktopAction.click(target: .query("Delete Account"), button: .left, clicks: 1)
        #expect(SafetyGate.classifyRisk(action: deleteClick, context: normalContext) == .destructive)

        let secureCtx = WindowContextSnapshot(
            frontmostAppName: "Safari",
            frontmostBundleID: "com.apple.Safari",
            windowTitle: "Login",
            focusedRole: "AXSecureTextField",
            isSecureTextFieldFocused: true
        )
        #expect(SafetyGate.classifyRisk(action: .typeText(text: "secret123", submit: false), context: secureCtx) == .destructive)
    }

    @Test("Enforces Guide mode and Dry-Run non-mutation guarantees")
    func enforcesGuideAndDryRun() {
        let click = DesktopAction.click(target: .point(PointSpec(x: 500, y: 500)), button: .left, clicks: 1)
        let annotate = DesktopAction.annotate(target: .point(PointSpec(x: 500, y: 500)), style: .circle, label: "Look here", durationSeconds: 8)

        let guideClick = SafetyGate.evaluate(action: click, context: normalContext, interactionMode: .guide, reviewMode: .safe)
        if case .dryRunPreview = guideClick {
            // expected
        } else {
            Issue.record("Expected dryRunPreview for click in Guide mode")
        }

        let guideAnnotate = SafetyGate.evaluate(action: annotate, context: normalContext, interactionMode: .guide, reviewMode: .dryRun)
        #expect(guideAnnotate == .allow)

        let dryRunClick = SafetyGate.evaluate(action: click, context: normalContext, interactionMode: .act, reviewMode: .dryRun)
        if case .dryRunPreview = dryRunClick {
            // expected
        } else {
            Issue.record("Expected dryRunPreview in dry-run reviewMode")
        }
    }

    @Test("Hover-safe pre-flight stability & ZEUS magic tag check (Opensky #291 fix)")
    func hoverSafePreFlightAndMagicTag() {
        let sameWindow = WindowContextSnapshot(
            frontmostAppName: "Google Chrome",
            frontmostBundleID: "com.google.Chrome",
            windowTitle: "API Platform",
            focusedRole: "",
            isSecureTextFieldFocused: false
        )
        #expect(SafetyGate.checkPreFlightStability(expected: normalContext, current: sameWindow) == .unchanged)

        let switchedApp = WindowContextSnapshot(
            frontmostAppName: "Terminal",
            frontmostBundleID: "com.apple.Terminal",
            windowTitle: "zsh",
            focusedRole: "",
            isSecureTextFieldFocused: false
        )
        #expect(SafetyGate.checkPreFlightStability(expected: normalContext, current: switchedApp) == .appChanged(from: "com.google.Chrome", to: "com.apple.Terminal"))
        #expect(zeusEventMagic == 0x5A45_5553)
        #expect(defaultPrivacyBlackoutBundleIDs.contains("com.apple.Passwords"))
        #expect(defaultPrivacyBlackoutBundleIDs.contains("com.1password.1password"))
    }

    @Test("Enforces Always vs Never review modes and allowDestructiveInNeverMode flag")
    func enforcesAlwaysAndNeverReviewModes() {
        let lowClick = DesktopAction.click(target: .point(PointSpec(x: 400, y: 300)), button: .left, clicks: 1)
        let elevatedOpen = DesktopAction.openApp(name: "Calculator")
        let destructiveType = DesktopAction.typeText(text: "rm -rf /tmp/zeus-test", submit: true)
        let nonMutatingWait = DesktopAction.wait(seconds: 1.0)

        // Always mode: non-mutating allowed; low/elevated require confirmation unless session-approved;
        // destructive always requires confirmation even when sessionApprovedElevated == true.
        #expect(SafetyGate.evaluate(action: nonMutatingWait, context: normalContext, interactionMode: .act, reviewMode: .always) == .allow)

        if case .confirm = SafetyGate.evaluate(action: lowClick, context: normalContext, interactionMode: .act, reviewMode: .always, sessionApprovedElevated: false) {
            // expected
        } else {
            Issue.record("Expected confirm for lowClick in .always mode without session approval")
        }

        if case .confirm = SafetyGate.evaluate(action: elevatedOpen, context: normalContext, interactionMode: .act, reviewMode: .always, sessionApprovedElevated: false) {
            // expected
        } else {
            Issue.record("Expected confirm for elevatedOpen in .always mode without session approval")
        }

        #expect(SafetyGate.evaluate(action: lowClick, context: normalContext, interactionMode: .act, reviewMode: .always, sessionApprovedElevated: true) == .allow)
        #expect(SafetyGate.evaluate(action: elevatedOpen, context: normalContext, interactionMode: .act, reviewMode: .always, sessionApprovedElevated: true) == .allow)

        if case .confirm = SafetyGate.evaluate(action: destructiveType, context: normalContext, interactionMode: .act, reviewMode: .always, sessionApprovedElevated: true) {
            // expected
        } else {
            Issue.record("Expected destructive action in .always mode to still require confirmation")
        }

        // Never mode: low/elevated allowed without confirmation; destructive still requires confirmation
        // unless allowDestructiveInNeverMode == true.
        #expect(SafetyGate.evaluate(action: lowClick, context: normalContext, interactionMode: .act, reviewMode: .never) == .allow)
        #expect(SafetyGate.evaluate(action: elevatedOpen, context: normalContext, interactionMode: .act, reviewMode: .never) == .allow)

        if case .confirm = SafetyGate.evaluate(action: destructiveType, context: normalContext, interactionMode: .act, reviewMode: .never, allowDestructiveInNeverMode: false) {
            // expected
        } else {
            Issue.record("Expected destructive safeguard confirmation in .never mode when allowDestructiveInNeverMode is false")
        }

        #expect(SafetyGate.evaluate(action: destructiveType, context: normalContext, interactionMode: .act, reviewMode: .never, allowDestructiveInNeverMode: true) == .allow)
    }

    @Test("Rejects path-traversal app names in CoreGraphicsInputDriver.locateApplicationURL")
    func rejectsPathTraversalAppNames() {
        #expect(CoreGraphicsInputDriver.locateApplicationURL(named: "../../etc/passwd") == nil)
        #expect(CoreGraphicsInputDriver.locateApplicationURL(named: "Foo/Bar") == nil)
        #expect(CoreGraphicsInputDriver.locateApplicationURL(named: "Foo\\Bar") == nil)
        #expect(CoreGraphicsInputDriver.locateApplicationURL(named: "") == nil)
    }
}
