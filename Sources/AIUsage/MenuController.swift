import AppKit
import Foundation

@MainActor
final class MenuController: NSObject, NSMenuDelegate {
    let menu = NSMenu()
    /// `true` for an explicit user refresh; `false` for the stale-on-open check.
    var onRefresh: ((Bool) -> Void)?

    private var claude = ProviderSnapshot(
        name: "Claude Code", planLabel: nil, windows: [], creditsLabel: nil,
        status: .notLoggedIn(hint: ProviderConstants.claudeLoginHint), fetchedAt: nil
    )
    private var codex = ProviderSnapshot(
        name: "Codex", planLabel: nil, windows: [], creditsLabel: nil,
        status: .notLoggedIn(hint: ProviderConstants.codexLoginHint), fetchedAt: nil
    )

    override init() {
        super.init()
        menu.delegate = self
        rebuild()
    }

    func update(claude: ProviderSnapshot, codex: ProviderSnapshot) {
        self.claude = claude
        self.codex = codex
        rebuild()
    }

    func menuWillOpen(_ menu: NSMenu) {
        onRefresh?(false)
        rebuild()
    }

    private func rebuild() {
        menu.removeAllItems()
        appendProvider(claude)
        menu.addItem(.separator())
        appendProvider(codex)
        menu.addItem(.separator())

        let newest = [claude.fetchedAt, codex.fetchedAt].compactMap { $0 }.max()
        let statusTitle = UsageFormatter.updatedDescription(date: newest)
        let status = NSMenuItem(title: statusTitle, action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)
        menu.addItem(.separator())

        let refresh = NSMenuItem(title: "Refresh Now", action: #selector(refreshNow), keyEquivalent: "r")
        refresh.target = self
        menu.addItem(refresh)

        let login = NSMenuItem(title: "Launch at Login", action: #selector(toggleLoginItem), keyEquivalent: "")
        login.target = self
        login.state = LoginItem.isEnabled ? .on : .off
        menu.addItem(login)

        let quit = NSMenuItem(title: "Quit AI Usage", action: #selector(quitApp), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
    }

    private func appendProvider(_ snapshot: ProviderSnapshot) {
        let header = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        header.view = ProviderHeaderView(snapshot: snapshot)
        menu.addItem(header)

        if !snapshot.windows.isEmpty, snapshot.status == .ok || hasRetainedData(snapshot.status) {
            for window in snapshot.windows {
                let item = NSMenuItem(title: "", action: nil, keyEquivalent: "")
                item.view = UsageRowView(window: window)
                menu.addItem(item)
            }
            if let credits = snapshot.creditsLabel {
                let item = NSMenuItem(title: credits, action: nil, keyEquivalent: "")
                item.isEnabled = false
                menu.addItem(item)
            }
            if let status = UsageFormatter.statusText(for: snapshot) {
                let item = NSMenuItem(title: status, action: nil, keyEquivalent: "")
                item.isEnabled = false
                menu.addItem(item)
            }
        } else if let text = UsageFormatter.statusText(for: snapshot) {
            let retry = snapshot.status == .keychainDenied
            let item = NSMenuItem(title: text, action: retry ? #selector(refreshNow) : nil, keyEquivalent: "")
            item.target = retry ? self : nil
            item.isEnabled = retry
            menu.addItem(item)
        }
    }

    private func hasRetainedData(_ status: ProviderStatus) -> Bool {
        if case .offline = status { return true }
        if case .rateLimited = status { return true }
        return false
    }

    @objc private func refreshNow() { onRefresh?(true) }

    @objc private func toggleLoginItem() {
        LoginItem.toggle()
        rebuild()
    }

    @objc private func quitApp() { NSApplication.shared.terminate(nil) }
}
