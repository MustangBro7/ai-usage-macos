import AppKit
import Foundation
import ServiceManagement

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate {
    private let claudeProvider: any UsageProvider
    private let codexProvider: any UsageProvider
    private let menuController = MenuController()
    private var statusItem: NSStatusItem?
    private var timer: Timer?
    private var refreshTask: Task<Void, Never>?
    private var claudeSnapshot = ProviderSnapshot(
        name: "Claude Code", planLabel: nil, windows: [], creditsLabel: nil,
        status: .notLoggedIn(hint: ProviderConstants.claudeLoginHint), fetchedAt: nil
    )
    private var codexSnapshot = ProviderSnapshot(
        name: "Codex", planLabel: nil, windows: [], creditsLabel: nil,
        status: .notLoggedIn(hint: ProviderConstants.codexLoginHint), fetchedAt: nil
    )

    public init(claudeProvider: any UsageProvider = ClaudeProvider(), codexProvider: any UsageProvider = CodexProvider()) {
        self.claudeProvider = claudeProvider
        self.codexProvider = codexProvider
        super.init()
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        let defaults = UserDefaults.standard
        if Bundle.main.bundlePath.hasSuffix(".app"), !defaults.bool(forKey: "didAttemptAutoLoginItem") {
            try? SMAppService.mainApp.register()
            defaults.set(true, forKey: "didAttemptAutoLoginItem")
        }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.menu = menuController.menu
        if let button = item.button {
            button.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        }
        statusItem = item
        menuController.onRefresh = { [weak self] force in
            if force {
                self?.refresh()
            } else {
                self?.refreshIfStale()
            }
        }
        render()
        refresh()

        let refreshTimer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        RunLoop.main.add(refreshTimer, forMode: .common)
        timer = refreshTimer
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(didWake),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )
    }

    public func applicationWillTerminate(_ notification: Notification) {
        timer?.invalidate()
        refreshTask?.cancel()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    private func refreshIfStale() {
        let now = Date()
        let claudeIsStale = claudeSnapshot.fetchedAt.map { now.timeIntervalSince($0) > 10 } ?? true
        let codexIsStale = codexSnapshot.fetchedAt.map { now.timeIntervalSince($0) > 10 } ?? true
        if claudeIsStale || codexIsStale {
            refresh()
        }
    }

    private func refresh() {
        guard refreshTask == nil else { return }
        refreshTask = Task { [weak self, claudeProvider, codexProvider] in
            async let claude = claudeProvider.fetch()
            async let codex = codexProvider.fetch()
            let results = await (claude, codex)
            let wasCancelled = Task.isCancelled
            self?.refreshTask = nil
            guard !wasCancelled, let self else { return }
            self.claudeSnapshot = results.0
            self.codexSnapshot = results.1
            self.render()
        }
    }

    private func render() {
        menuController.update(claude: claudeSnapshot, codex: codexSnapshot)
        statusItem?.button?.attributedTitle = UsageFormatter.attributedStatusItemTitle(
            claude: claudeSnapshot,
            codex: codexSnapshot
        )
        statusItem?.button?.toolTip = UsageFormatter.statusItemTooltip(claude: claudeSnapshot, codex: codexSnapshot)
    }

    @objc private func didWake() { refresh() }
}
