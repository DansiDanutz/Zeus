import Foundation
import ZeusCore
import ZeusDesktop

/// Web pages that the browser extension hands over. Without it, Zeus uses the screen as before.
extension AgentSession {
    private static let mostTabsShown = 12

    enum PageResolution {
        case step(PageStep)
        /// Zeus now works in another tab.
        case moved(String)
        case refused(String)
    }

    // MARK: - Looking

    /// Reads the page of this task. Costs nothing while no browser is connected.
    func lookAtWebPage(_ context: WindowContextSnapshot) async {
        defer { web.shown = web.page }
        web.page = nil
        web.tabs = []
        web.isOutdated = false
        guard mayReadPages else { return }
        let browsers = browserLink.browsers().filter { !isHiddenFromPages(browserLink.bundleID(of: $0)) }
        guard !browsers.isEmpty else {
            web.bound = nil
            return
        }
        for browser in browsers {
            let name = Self.browserName(browserLink.bundleID(of: browser))
            let tabs = await browserLink.ask(BrowserRequest(op: .tabs), browser: browser).tabs ?? []
            web.tabs += tabs.filter { !isShieldedPage(title: $0.title, browser: browser) }.map { WebWork.Tab(browser: browser, browserName: name, tab: $0) }
        }
        web.tabs = Array(web.tabs.prefix(Self.mostTabsShown))
        if let bound = web.bound, !web.tabs.contains(where: { $0.browser == bound.browser && $0.tab.tab == bound.tab }) { web.bound = nil }
        let front = frontTab(in: context)
        guard let tab = web.bound.flatMap({ bound in web.tabs.first { $0.browser == bound.browser && $0.tab.tab == bound.tab } }) ?? front else { return }
        web.page = await read(tab, isInFront: tab == front)
    }

    /// The tab in the front window. Nil when it is not certain which one that is.
    private func frontTab(in context: WindowContextSnapshot) -> WebWork.Tab? {
        guard !isShieldedForPages(context) else { return nil }
        let shown = web.tabs.filter { $0.browser == context.frontmostPID && $0.tab.isActive && !$0.tab.title.isEmpty && context.windowTitle.hasPrefix($0.tab.title) }
        if shown.count == 1 { return shown[0] }
        let focused = shown.filter(\.tab.isFront)
        return focused.count == 1 ? focused[0] : nil
    }

    private func read(_ tab: WebWork.Tab, isInFront: Bool) async -> WebPage? {
        let answer = await browserLink.ask(BrowserRequest(op: .read, tab: tab.tab.tab), browser: tab.browser)
        guard answer.ok, let documents = answer.documents, !documents.isEmpty else { return nil }
        let title = answer.title ?? tab.tab.title
        guard !isShieldedPage(title: title, browser: tab.browser) else { return nil }
        return WebPage(browser: tab.browser, browserName: tab.browserName, tab: tab.tab.tab, title: title,
                       documents: documents.sorted { $0.frame < $1.frame }, unreadableFrames: answer.unreadableFrames ?? 0, isInFront: isInFront)
    }

    /// Reads the same tab again after it was changed.
    func refreshWebPage() async {
        guard let page = web.page, let tab = web.tabs.first(where: { $0.browser == page.browser && $0.tab.tab == page.tab }) else { return }
        web.page = await read(tab, isInFront: page.isInFront)
        web.isOutdated = false
    }

    private func isShieldedPage(title: String, browser: Int32) -> Bool {
        isShieldedForPages(WindowContextSnapshot(frontmostAppName: "", frontmostBundleID: browserLink.bundleID(of: browser), windowTitle: title))
    }

    private static func browserName(_ bundleID: String) -> String {
        BrowserSetup.browsers.first { $0.bundleID.caseInsensitiveCompare(bundleID) == .orderedSame }?.name ?? "the browser"
    }

    /// What the planner is told about web pages in this step.
    func webSection(frontmostPID: Int32) -> String? {
        // With another page of the same browser in front, the tabs say how to get there.
        let vaultSlots = effectiveAllowVaultAutofill ? (blindVault?.availableSlots() ?? []) : []
        let sections = [web.page?.section(availableVaultSlots: vaultSlots), WebWork.section(tabs: web.tabs, page: web.page)].compactMap { $0 }
        return sections.isEmpty ? nil : sections.joined(separator: "\n\n")
    }

    // MARK: - Acting

    /// Finds the control on the page as it is known now.
    func resolvePage(_ command: PageCommand) async -> PageResolution {
        if command.operation == .use {
            guard let number = Int(command.target.dropFirst()), web.tabs.indices.contains(number - 1) else { return .refused("There is no tab \(command.target) in the list.") }
            let tab = web.tabs[number - 1]
            web.bound = (tab.browser, tab.tab.tab)
            return .moved("Zeus works in the tab \"\(tab.tab.title)\" from now on.")
        }
        // Pressing a button counts with what the page holds at that moment.
        if web.isOutdated, command.operation == .click { await refreshWebPage() }
        guard let page = web.page else {
            return .refused("The page cannot be reached through the browser now, so nothing was done with \(command.target). Use the controls on the screen instead.")
        }
        let isWholePage = command.operation == .scroll && ["up", "down"].contains(command.target)
        let target = page.target(command.target)
        guard isWholePage || target != nil else { return .refused("\(command.target) is not on the page any more. Look at the list again.") }
        // An earlier step of this turn may have made another control of it.
        if let target, let shown = web.shown?.target(command.target),
           shown.document.document != target.document.document || shown.control.signature != target.control.signature {
            return .refused("\(command.target) was \"\(shown.control.label)\" and is \"\(target.control.label)\" now, so nothing was done with it. Look at the list again.")
        }
        if command.operation == .fillVault {
            guard effectiveAllowVaultAutofill else {
                return .refused("Blind vault autofill is turned off in Settings.")
            }
            // The value of any other field is shown to the AI.
            guard let control = target?.control, control.protected == true || control.vaultHint != nil else {
                return .refused("\(command.target) is no field for a password, code or card. Use page fill with ordinary text there.")
            }
            guard let slot = command.value, blindVault?.value(forSlot: slot) != nil else {
                return .refused("Vault slot \"\(command.value ?? "")\" is not configured. Add it with \"zeus vault set \(command.value ?? "<slot>")\".")
            }
        }
        if target?.control.protected == true, command.operation != .click, command.operation != .fillVault {
            return .refused("\"\(target?.control.label ?? "")\" is a password, code or card number. Leave it to the person or use page fill_vault with a configured slot.")
        }
        let step = PageStep(command: command, page: page, target: target)
        if web.uncertain.contains(where: { $0.step.command.operation == command.operation && $0.step.page.tab == page.tab && $0.step.page.browser == page.browser
            && $0.step.target?.control.signature == target?.control.signature && $0.words == page.words }) {
            return .refused("\"\(step.label ?? "")\" was already pressed, nobody knows with what result, and the page is still the same. Do not press it again. Wait and look, or say that it is not confirmed.")
        }
        return .step(step)
    }

    /// Hands the step to the browser, once. Throws `PageStepUncertain` when it may have been carried out.
    /// Returns nil when nothing was done, with the reason in `refusal`.
    func carryOut(_ step: PageStep) async throws -> (note: String?, refusal: String?) {
        web.bound = (step.page.browser, step.page.tab)
        web.workedIn = step.page.browser
        let secretValue: String?
        if step.command.operation == .fillVault {
            guard effectiveAllowVaultAutofill, let slot = step.command.value, let resolved = blindVault?.value(forSlot: slot) else {
                return (nil, "Vault slot \"\(step.command.value ?? "")\" is unavailable.")
            }
            secretValue = resolved
        } else {
            secretValue = nil
        }
        let answer = await browserLink.ask(step.request(secretValue: secretValue), browser: step.page.browser)
        if step.command.changesPage { web.isOutdated = true }
        if answer.ok {
            if let target = step.target {
                if step.command.operation == .fillVault {
                    web.page = web.page?.holding("(filled from vault)", in: target)
                } else if let value = answer.value {
                    web.page = web.page?.holding(value, in: target)
                }
            }
            var notes: [String] = []
            if let problem = answer.problem { notes.append("The page says about \"\(step.label ?? "")\": \(problem)") }
            if step.command.operation == .scroll, step.target == nil, answer.moved == 0 { notes.append("The page did not move, as it ends there.") }
            if let opened = answer.opened, !opened.isEmpty { notes.append("A new tab was opened. Choose it from the list with page use.") }
            if answer.isOpen == false { notes.append("The tab was closed.") }
            return (notes.isEmpty ? nil : notes.joined(separator: " "), nil)
        }
        let reason = answer.message ?? answer.code ?? "The browser gave no reason."
        if answer.sent == true, step.command.changesPage {
            if step.command.operation == .click { web.uncertain.append((step, step.page.words)) }
            throw PageStepUncertain(reason: reason)
        }
        return (nil, reason)
    }
}
