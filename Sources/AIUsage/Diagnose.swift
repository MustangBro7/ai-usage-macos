import Foundation

public enum Diagnose {
    public static func run() async {
        async let claude = ClaudeProvider().fetch()
        async let codex = CodexProvider().fetch()
        let snapshots = await [claude, codex]
        print("AI Usage diagnosis")
        for snapshot in snapshots {
            let plan = snapshot.planLabel.map { " (\($0))" } ?? ""
            print("\(snapshot.name)\(plan): \(stateDescription(snapshot.status))")
            for window in snapshot.windows {
                let value = window.isReported ? "\(UsageFormatter.roundedPercent(window.percent))%" : "Not reported"
                print("  \(window.label): \(value)")
            }
            if let credits = snapshot.creditsLabel { print("  \(credits)") }
        }
    }

    private static func stateDescription(_ status: ProviderStatus) -> String {
        switch status {
        case .ok: return "OK"
        case .notLoggedIn(let hint): return "Not logged in — \(hint)"
        case .expired(let hint): return "Session expired — \(hint)"
        case .apiKeyMode: return "Signed in with API key — no plan limits to show"
        case .keychainDenied: return "Keychain access denied"
        case .offline(let date): return date == nil ? "Offline (no cached data)" : "Offline (showing last good data)"
        case .rateLimited(let date, _):
            return date == nil ? "Rate limited (no cached data)" : "Rate limited (showing last good data)"
        case .badResponse: return "Unexpected response"
        }
    }
}
