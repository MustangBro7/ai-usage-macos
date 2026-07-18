import Foundation

/// Persists usage values and timestamps only. Authentication material is never cached.
enum SnapshotCache {
    private static let suiteName = "com.abhinav.aiusage.snapshots"

    static func load(key: String, providerName: String) -> ProviderSnapshot? {
        guard let data = UserDefaults(suiteName: suiteName)?.data(forKey: "last-good.\(key)"),
              let cached = try? JSONDecoder().decode(CachedSnapshot.self, from: data) else { return nil }
        return ProviderSnapshot(
            name: providerName,
            planLabel: cached.planLabel,
            windows: cached.windows.map(\.model),
            creditsLabel: cached.creditsLabel,
            status: .ok,
            fetchedAt: cached.fetchedAt
        )
    }

    static func save(_ snapshot: ProviderSnapshot, key: String) {
        let cached = CachedSnapshot(
            planLabel: snapshot.planLabel,
            windows: snapshot.windows.map(CachedWindow.init),
            creditsLabel: snapshot.creditsLabel,
            fetchedAt: snapshot.fetchedAt
        )
        guard let data = try? JSONEncoder().encode(cached) else { return }
        UserDefaults(suiteName: suiteName)?.set(data, forKey: "last-good.\(key)")
    }
}

private struct CachedSnapshot: Codable {
    let planLabel: String?
    let windows: [CachedWindow]
    let creditsLabel: String?
    let fetchedAt: Date?
}

private struct CachedWindow: Codable {
    let label: String
    let percent: Double
    let resetsAt: Date?
    let isActive: Bool
    let detail: String?
    let isReported: Bool

    init(_ window: LimitWindow) {
        label = window.label
        percent = window.percent
        resetsAt = window.resetsAt
        isActive = window.isActive
        detail = window.detail
        isReported = window.isReported
    }

    var model: LimitWindow {
        LimitWindow(
            label: label,
            percent: percent,
            resetsAt: resetsAt,
            isActive: isActive,
            detail: detail,
            isReported: isReported
        )
    }
}
