import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public actor CodexProvider: UsageProvider {
    public nonisolated let name = "Codex"

    private let authPath: String
    private let sessionsRoot: String
    private let usageURL: URL
    private let session: URLSession
    private let cacheEnabled: Bool
    private var lastGood: ProviderSnapshot?
    private var retryNotBefore: Date?
    private var consecutiveRateLimits = 0
    private var rolloutCache: [String: (mtime: Date, size: Int, parsed: RolloutUsage?)] = [:]

    public init(
        authPath: String? = ProcessInfo.processInfo.environment["AIUSAGE_CODEX_AUTH_PATH"],
        sessionsRoot: String? = ProcessInfo.processInfo.environment["AIUSAGE_CODEX_SESSIONS_PATH"],
        usageURL: URL? = ProcessInfo.processInfo.environment["AIUSAGE_CODEX_USAGE_URL"].flatMap(URL.init(string:)),
        session: URLSession = CodexProvider.makeSession(),
        cacheEnabled: Bool = true
    ) {
        self.authPath = authPath ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex/auth.json").path
        self.sessionsRoot = sessionsRoot ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex/sessions").path
        self.usageURL = usageURL ?? URL(string: "https://chatgpt.com/backend-api/wham/usage")!
        self.session = session
        self.cacheEnabled = cacheEnabled
        self.lastGood = cacheEnabled ? SnapshotCache.load(key: "codex", providerName: name) : nil
    }

    public nonisolated static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 15
        return URLSession(configuration: configuration)
    }

    public func fetch() async -> ProviderSnapshot {
        guard FileManager.default.isReadableFile(atPath: authPath),
              let data = try? Data(contentsOf: URL(fileURLWithPath: authPath)) else {
            return empty(status: .notLoggedIn(hint: ProviderConstants.codexLoginHint))
        }
        guard let auth = try? JSONDecoder().decode(CodexAuth.self, from: data) else {
            return empty(status: .badResponse)
        }
        guard auth.authMode == "chatgpt", let tokens = auth.tokens else {
            return empty(status: .apiKeyMode)
        }
        guard let accessToken = tokens.accessToken, !accessToken.isEmpty else {
            return empty(status: .apiKeyMode)
        }

        let jwtPlan = Self.planFromJWT(accessToken)
        if let retryNotBefore, retryNotBefore > Date() {
            return rateLimitedSnapshot(plan: jwtPlan, retryAt: retryNotBefore)
        }
        let rollout = loadRolloutUsage(root: sessionsRoot)
        return await fetchUsage(
            token: accessToken,
            accountID: tokens.accountID,
            jwtPlan: jwtPlan,
            rollout: rollout
        )
    }

    private func fetchUsage(
        token: String,
        accountID: String?,
        jwtPlan: String?,
        rollout: RolloutUsage?
    ) async -> ProviderSnapshot {
        do {
            let data: Data
            let statusCode: Int
            if usageURL.isFileURL {
                data = try Data(contentsOf: usageURL)
                statusCode = 200
            } else {
                var request = URLRequest(url: usageURL)
                request.httpMethod = "GET"
                request.timeoutInterval = 15
                request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                if let accountID, !accountID.isEmpty {
                    request.setValue(accountID, forHTTPHeaderField: "chatgpt-account-id")
                }
                request.setValue("ai-usage-macos/1.0", forHTTPHeaderField: "User-Agent")
                let result = try await session.data(for: request)
                data = result.0
                statusCode = (result.1 as? HTTPURLResponse)?.statusCode ?? 0
            }
            return handleUsageResponse(data: data, statusCode: statusCode, jwtPlan: jwtPlan, rollout: rollout)
        } catch {
            return offlineSnapshot(plan: jwtPlan)
        }
    }

    public func handleUsageResponse(
        data: Data,
        statusCode: Int,
        jwtPlan: String?,
        rollout: RolloutUsage? = nil
    ) -> ProviderSnapshot {
        if statusCode == 401 || statusCode == 403 {
            return empty(plan: jwtPlan, status: .expired(hint: ProviderConstants.codexExpiredHint))
        }
        if statusCode == 429 {
            consecutiveRateLimits += 1
            let exponent = min(consecutiveRateLimits - 1, 4)
            retryNotBefore = Date().addingTimeInterval(60 * pow(2, Double(exponent)))
            return rateLimitedSnapshot(plan: jwtPlan, retryAt: retryNotBefore)
        }
        if statusCode == 408 || statusCode >= 500 || statusCode == 0 {
            return offlineSnapshot(plan: jwtPlan)
        }
        guard (200..<300).contains(statusCode), let parsed = Self.parseUsage(data), !parsed.windows.isEmpty else {
            return empty(plan: jwtPlan, status: .badResponse)
        }
        let plan = parsed.plan?.planCapitalized ?? rollout?.plan?.planCapitalized ?? jwtPlan
        let windows = Self.mergedWindows(live: parsed.windows, rollout: rollout)
        let snapshot = ProviderSnapshot(
            name: name,
            planLabel: plan,
            windows: windows,
            creditsLabel: parsed.credits,
            status: .ok,
            fetchedAt: Date()
        )
        consecutiveRateLimits = 0
        retryNotBefore = nil
        lastGood = snapshot
        if cacheEnabled { SnapshotCache.save(snapshot, key: "codex") }
        return snapshot
    }

    private func offlineSnapshot(plan: String?) -> ProviderSnapshot {
        guard let lastGood else { return empty(plan: plan, status: .offline(lastGood: nil)) }
        return ProviderSnapshot(
            name: name,
            planLabel: plan ?? lastGood.planLabel,
            windows: lastGood.windows,
            creditsLabel: lastGood.creditsLabel,
            status: .offline(lastGood: lastGood.fetchedAt),
            fetchedAt: lastGood.fetchedAt
        )
    }

    private func rateLimitedSnapshot(plan: String?, retryAt: Date?) -> ProviderSnapshot {
        guard let lastGood else {
            return empty(plan: plan, status: .rateLimited(lastGood: nil, retryAt: retryAt))
        }
        return ProviderSnapshot(
            name: name,
            planLabel: plan ?? lastGood.planLabel,
            windows: lastGood.windows,
            creditsLabel: lastGood.creditsLabel,
            status: .rateLimited(lastGood: lastGood.fetchedAt, retryAt: retryAt),
            fetchedAt: lastGood.fetchedAt
        )
    }

    private func empty(plan: String? = nil, status: ProviderStatus) -> ProviderSnapshot {
        ProviderSnapshot(name: name, planLabel: plan, windows: [], creditsLabel: nil, status: status, fetchedAt: nil)
    }

    public static func parseUsage(_ data: Data) -> (plan: String?, windows: [LimitWindow], credits: String?)? {
        guard let response = try? JSONDecoder().decode(CodexUsageResponse.self, from: data) else { return nil }
        var windows = Self.windows(from: response.rateLimit, labelPrefix: nil)
        for additional in response.additionalRateLimits ?? [] {
            let prefix = additional.limitName?.trimmingCharacters(in: .whitespacesAndNewlines)
            windows.append(contentsOf: Self.windows(from: additional.rateLimit, labelPrefix: prefix))
        }

        // Some WHAM responses omit the rolling five-hour bucket entirely. Keep
        // its place visible, but never invent a percentage or reset time.
        let hasSession = windows.contains { $0.label.contains("5h") }
        let hasWeekly = windows.contains { $0.label == "Weekly" || $0.label.hasSuffix("· Weekly") }
        if hasWeekly && !hasSession {
            windows.insert(
                LimitWindow(
                    label: "Session (5h)",
                    percent: 0,
                    resetsAt: nil,
                    detail: "Not reported by Codex",
                    isReported: false
                ),
                at: 0
            )
        }
        let credits: String?
        if response.credits?.hasCredits == true {
            credits = "Credits: \(response.credits?.balance ?? "—")"
        } else {
            credits = nil
        }
        return (response.planType, windows, credits)
    }

    /// Merges the API response with Codex's own `token_count.rate_limits`
    /// session snapshots. The latter are the source already used by the local
    /// Infra Cost Analyser and expose the rolling 300-minute window whenever
    /// Codex reports it.
    public static func mergedWindows(live: [LimitWindow], rollout: RolloutUsage?) -> [LimitWindow] {
        var result = live
        guard let rollout else { return result }

        for local in rollout.windows where local.isReported {
            if let index = result.firstIndex(where: { $0.label == local.label }) {
                if !result[index].isReported { result[index] = local }
            } else {
                result.append(local)
            }
        }

        if rollout.hasSessionHistory,
           let index = result.firstIndex(where: { $0.label == "Session (5h)" }),
           !result[index].isReported {
            result[index] = LimitWindow(
                label: "Session (5h)",
                percent: 0,
                resetsAt: nil,
                detail: "No active usage in this window"
            )
        }
        return result.sorted { windowRank($0.label) < windowRank($1.label) }
    }

    public static func parseRolloutEvents(_ data: Data, now: Date = Date()) -> RolloutUsage? {
        var candidates: [(timestamp: Date, window: LimitWindow)] = []
        var plan: String?
        var hasSessionHistory = false

        for line in data.split(separator: 0x0A) {
            guard let event = try? JSONDecoder().decode(RolloutEvent.self, from: Data(line)),
                  event.payload?.type == "token_count",
                  let limits = event.payload?.rateLimits else { continue }
            if let reportedPlan = limits.planType { plan = reportedPlan }
            let timestamp = DateParsing.iso8601(event.timestamp) ?? .distantPast
            for source in [limits.primary, limits.secondary].compactMap({ $0 }) {
                let minutes = source.windowMinutes?.value
                if minutes == 300 { hasSessionHistory = true }
                guard let percent = source.usedPercent?.value else { continue }
                let reset = source.resetsAt?.value.map { Date(timeIntervalSince1970: Double($0)) }
                guard reset.map({ $0 > now }) ?? true else { continue }
                candidates.append((
                    timestamp,
                    LimitWindow(
                        label: rolloutWindowLabel(minutes: minutes),
                        percent: percent,
                        resetsAt: reset
                    )
                ))
            }
        }

        var newestByLabel: [String: (Date, LimitWindow)] = [:]
        for candidate in candidates {
            if newestByLabel[candidate.window.label]?.0 ?? .distantPast <= candidate.timestamp {
                newestByLabel[candidate.window.label] = (candidate.timestamp, candidate.window)
            }
        }
        guard hasSessionHistory || !newestByLabel.isEmpty else { return nil }
        return RolloutUsage(
            plan: plan,
            windows: newestByLabel.values.map(\.1),
            hasSessionHistory: hasSessionHistory
        )
    }

    private func loadRolloutUsage(root: String) -> RolloutUsage? {
        let manager = FileManager.default
        guard let enumerator = manager.enumerator(
            at: URL(fileURLWithPath: root),
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            rolloutCache.removeAll()
            return nil
        }

        let now = Date()
        let cutoff = now.addingTimeInterval(-31 * 24 * 60 * 60)
        var files: [(url: URL, mtime: Date, size: Int)] = []
        for case let url as URL in enumerator where url.pathExtension == "jsonl" && url.lastPathComponent.hasPrefix("rollout-") {
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey])
            guard values?.isRegularFile == true,
                  let modified = values?.contentModificationDate,
                  let size = values?.fileSize,
                  modified >= cutoff else { continue }
            files.append((url, modified, size))
        }

        let selected = files.sorted(by: { $0.mtime > $1.mtime }).prefix(64)
        let listedPaths = Set(selected.map(\.url.path))
        rolloutCache = rolloutCache.filter { listedPaths.contains($0.key) }

        var combinedPlan: String?
        var combinedWindows: [String: (Date, LimitWindow)] = [:]
        var hasSessionHistory = false
        for file in selected {
            let path = file.url.path
            let parsed: RolloutUsage?
            if let cached = rolloutCache[path], cached.mtime == file.mtime, cached.size == file.size {
                parsed = cached.parsed
            } else {
                parsed = (try? Data(contentsOf: file.url)).flatMap { Self.parseRolloutEvents($0, now: now) }
                rolloutCache[path] = (file.mtime, file.size, parsed)
            }
            guard let parsed else { continue }
            if combinedPlan == nil { combinedPlan = parsed.plan }
            hasSessionHistory = hasSessionHistory || parsed.hasSessionHistory
            for window in parsed.windows
            where (window.resetsAt.map { $0 > now } ?? true)
                && (combinedWindows[window.label]?.0 ?? .distantPast) < file.mtime {
                combinedWindows[window.label] = (file.mtime, window)
            }
        }
        guard hasSessionHistory || !combinedWindows.isEmpty else { return nil }
        return RolloutUsage(
            plan: combinedPlan,
            windows: combinedWindows.values.map(\.1),
            hasSessionHistory: hasSessionHistory
        )
    }

    private static func rolloutWindowLabel(minutes: Int?) -> String {
        switch minutes {
        case 300: return "Session (5h)"
        case 10_080: return "Weekly"
        case let minutes? where minutes > 0: return "~\(max(1, Int((Double(minutes) / 60).rounded())))h window"
        default: return "Limit"
        }
    }

    private static func windowRank(_ label: String) -> Int {
        if label == "Session (5h)" { return 0 }
        if label == "Weekly" { return 1 }
        return 2
    }

    private static func windows(from rateLimit: CodexRateLimit?, labelPrefix: String?) -> [LimitWindow] {
        [rateLimit?.primaryWindow, rateLimit?.secondaryWindow].compactMap { window -> LimitWindow? in
            guard let window, let percent = window.usedPercent?.value else { return nil }
            let reset = window.resetAt?.value.map { Date(timeIntervalSince1970: Double($0)) }
            let baseLabel = windowLabel(seconds: window.limitWindowSeconds?.value)
            let label = labelPrefix.flatMap { $0.isEmpty ? nil : "\($0) · \(baseLabel)" } ?? baseLabel
            return LimitWindow(label: label, percent: percent, resetsAt: reset)
        }
    }

    private static func windowLabel(seconds: Int?) -> String {
        switch seconds {
        case 18_000: return "Session (5h)"
        case 604_800: return "Weekly"
        case let seconds? where seconds > 0:
            let hours = max(1, Int((Double(seconds) / 3_600).rounded()))
            return "~\(hours)h window"
        default: return "Limit"
        }
    }

    public static func planFromJWT(_ token: String) -> String? {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count > 1 else { return nil }
        var payload = String(parts[1]).replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let padding = (4 - payload.count % 4) % 4
        payload.append(String(repeating: "=", count: padding))
        guard let data = Data(base64Encoded: payload),
              let claims = try? JSONDecoder().decode(JWTClaims.self, from: data) else { return nil }
        return claims.auth?.chatgptPlanType?.planCapitalized
    }
}

public struct RolloutUsage: Sendable, Equatable {
    public let plan: String?
    public let windows: [LimitWindow]
    public let hasSessionHistory: Bool

    public init(plan: String?, windows: [LimitWindow], hasSessionHistory: Bool) {
        self.plan = plan
        self.windows = windows
        self.hasSessionHistory = hasSessionHistory
    }
}

private struct CodexAuth: Decodable, Sendable {
    struct Tokens: Decodable, Sendable {
        let accessToken: String?
        let accountID: String?
        enum CodingKeys: String, CodingKey {
            case accessToken = "access_token"
            case accountID = "account_id"
        }
    }
    let authMode: String?
    let tokens: Tokens?
    enum CodingKeys: String, CodingKey { case authMode = "auth_mode"; case tokens }
}

private struct JWTClaims: Decodable, Sendable {
    struct AuthClaim: Decodable, Sendable {
        let chatgptPlanType: String?
        enum CodingKeys: String, CodingKey { case chatgptPlanType = "chatgpt_plan_type" }
    }
    let auth: AuthClaim?
    enum CodingKeys: String, CodingKey { case auth = "https://api.openai.com/auth" }
}

private struct CodexWindow: Decodable, Sendable {
    let usedPercent: FlexibleDouble?
    let limitWindowSeconds: FlexibleInt?
    let resetAt: FlexibleInt?
    enum CodingKeys: String, CodingKey {
        case usedPercent = "used_percent"
        case limitWindowSeconds = "limit_window_seconds"
        case resetAt = "reset_at"
    }
}

private struct CodexRateLimit: Decodable, Sendable {
    let primaryWindow: CodexWindow?
    let secondaryWindow: CodexWindow?
    enum CodingKeys: String, CodingKey {
        case primaryWindow = "primary_window"
        case secondaryWindow = "secondary_window"
    }
}

private struct CodexUsageResponse: Decodable, Sendable {
    struct AdditionalRateLimit: Decodable, Sendable {
        let limitName: String?
        let rateLimit: CodexRateLimit?
        enum CodingKeys: String, CodingKey {
            case limitName = "limit_name"
            case rateLimit = "rate_limit"
        }
    }
    struct Credits: Decodable, Sendable {
        let hasCredits: Bool?
        let balance: String?
        enum CodingKeys: String, CodingKey { case hasCredits = "has_credits"; case balance }
    }
    let planType: String?
    let rateLimit: CodexRateLimit?
    let additionalRateLimits: [AdditionalRateLimit]?
    let credits: Credits?
    enum CodingKeys: String, CodingKey {
        case planType = "plan_type"
        case rateLimit = "rate_limit"
        case additionalRateLimits = "additional_rate_limits"
        case credits
    }
}

private struct RolloutEvent: Decodable, Sendable {
    struct Payload: Decodable, Sendable {
        let type: String?
        let rateLimits: RolloutRateLimits?
        enum CodingKeys: String, CodingKey { case type; case rateLimits = "rate_limits" }
    }
    let timestamp: String?
    let payload: Payload?
}

private struct RolloutRateLimits: Decodable, Sendable {
    let primary: RolloutWindow?
    let secondary: RolloutWindow?
    let planType: String?
    enum CodingKeys: String, CodingKey { case primary, secondary; case planType = "plan_type" }
}

private struct RolloutWindow: Decodable, Sendable {
    let usedPercent: FlexibleDouble?
    let windowMinutes: FlexibleInt?
    let resetsAt: FlexibleInt?
    enum CodingKeys: String, CodingKey {
        case usedPercent = "used_percent"
        case windowMinutes = "window_minutes"
        case resetsAt = "resets_at"
    }
}
