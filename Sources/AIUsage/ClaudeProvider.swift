import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public actor ClaudeProvider: UsageProvider {
    public nonisolated let name = "Claude Code"

    private let credentialsPath: String?
    private let usageCachePath: String
    private let usageURL: URL
    private let session: URLSession
    private let cacheEnabled: Bool
    private var lastGood: ProviderSnapshot?
    private var retryNotBefore: Date?
    private var consecutiveRateLimits = 0
    private var usageCacheFileSignature: (mtime: Date, size: Int)?

    public init(
        credentialsPath: String? = ProcessInfo.processInfo.environment["AIUSAGE_CLAUDE_KEYCHAIN_JSON_PATH"],
        usageCachePath: String? = ProcessInfo.processInfo.environment["AIUSAGE_CLAUDE_CONFIG_PATH"],
        usageURL: URL? = ProcessInfo.processInfo.environment["AIUSAGE_CLAUDE_USAGE_URL"].flatMap(URL.init(string:)),
        session: URLSession = ClaudeProvider.makeSession(),
        cacheEnabled: Bool = true
    ) {
        self.credentialsPath = credentialsPath
        self.usageCachePath = usageCachePath ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude.json").path
        self.usageURL = usageURL ?? URL(string: "https://api.anthropic.com/api/oauth/usage")!
        self.session = session
        self.cacheEnabled = cacheEnabled
        self.lastGood = cacheEnabled ? SnapshotCache.load(key: "claude", providerName: name) : nil
    }

    public nonisolated static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 15
        return URLSession(configuration: configuration)
    }

    public func fetch() async -> ProviderSnapshot {
        refreshLastGoodFromClaudeCodeCache()
        let credentialResult = await Self.loadCredentials(path: credentialsPath)
        switch credentialResult {
        case .missing:
            return empty(status: .notLoggedIn(hint: ProviderConstants.claudeLoginHint))
        case .denied:
            return empty(status: .keychainDenied)
        case .malformed:
            return empty(status: .badResponse)
        case .credentials(let credentials):
            if let expiration = credentials.expiresAt,
               Date(timeIntervalSince1970: expiration / 1_000) <= Date() {
                return empty(
                    plan: credentials.subscriptionType?.planCapitalized,
                    status: .expired(hint: ProviderConstants.claudeExpiredHint)
                )
            }
            guard let token = credentials.accessToken, !token.isEmpty else {
                return empty(status: .notLoggedIn(hint: ProviderConstants.claudeLoginHint))
            }
            if let retryNotBefore, retryNotBefore > Date() {
                return rateLimitedSnapshot(
                    plan: credentials.subscriptionType?.planCapitalized,
                    retryAt: retryNotBefore
                )
            }
            return await fetchUsage(token: token, plan: credentials.subscriptionType?.planCapitalized)
        }
    }

    private func fetchUsage(token: String, plan: String?) async -> ProviderSnapshot {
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
                request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
                let result = try await session.data(for: request)
                data = result.0
                statusCode = (result.1 as? HTTPURLResponse)?.statusCode ?? 0
            }
            return handleUsageResponse(data: data, statusCode: statusCode, plan: plan)
        } catch {
            return offlineSnapshot(plan: plan)
        }
    }

    public func handleUsageResponse(data: Data, statusCode: Int, plan: String?) -> ProviderSnapshot {
        if statusCode == 401 || statusCode == 403 {
            return empty(plan: plan, status: .expired(hint: ProviderConstants.claudeExpiredHint))
        }
        if statusCode == 429 {
            consecutiveRateLimits += 1
            let exponent = min(consecutiveRateLimits - 1, 4)
            retryNotBefore = Date().addingTimeInterval(60 * pow(2, Double(exponent)))
            return rateLimitedSnapshot(plan: plan, retryAt: retryNotBefore)
        }
        if statusCode == 408 || statusCode >= 500 || statusCode == 0 {
            return offlineSnapshot(plan: plan)
        }
        guard (200..<300).contains(statusCode), let windows = Self.parseUsage(data), !windows.isEmpty else {
            return empty(plan: plan, status: .badResponse)
        }
        let snapshot = ProviderSnapshot(
            name: name,
            planLabel: plan,
            windows: windows,
            creditsLabel: nil,
            status: .ok,
            fetchedAt: Date()
        )
        consecutiveRateLimits = 0
        retryNotBefore = nil
        lastGood = snapshot
        if cacheEnabled { SnapshotCache.save(snapshot, key: "claude") }
        return snapshot
    }

    private func offlineSnapshot(plan: String?) -> ProviderSnapshot {
        guard let lastGood else { return empty(plan: plan, status: .offline(lastGood: nil)) }
        return ProviderSnapshot(
            name: name,
            planLabel: plan ?? lastGood.planLabel,
            windows: lastGood.windows,
            creditsLabel: nil,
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
            creditsLabel: nil,
            status: .rateLimited(lastGood: lastGood.fetchedAt, retryAt: retryAt),
            fetchedAt: lastGood.fetchedAt
        )
    }

    /// Claude Code persists the same values rendered by `/usage` in its user
    /// configuration. This remains available when the usage endpoint applies
    /// a temporary request throttle, so prefer it over hiding real readings.
    private func refreshLastGoodFromClaudeCodeCache() {
        let url = URL(fileURLWithPath: usageCachePath)
        guard FileManager.default.isReadableFile(atPath: usageCachePath),
              let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
              let mtime = values.contentModificationDate,
              let size = values.fileSize else {
            usageCacheFileSignature = nil
            return
        }
        if let signature = usageCacheFileSignature,
           signature.mtime == mtime, signature.size == size { return }
        usageCacheFileSignature = (mtime, size)
        guard let data = try? Data(contentsOf: url),
              let cached = Self.parseLocalUsageCache(data) else { return }
        if let currentDate = lastGood?.fetchedAt, currentDate >= cached.fetchedAt { return }
        let snapshot = ProviderSnapshot(
            name: name,
            planLabel: lastGood?.planLabel,
            windows: cached.windows,
            creditsLabel: nil,
            status: .ok,
            fetchedAt: cached.fetchedAt
        )
        lastGood = snapshot
        if cacheEnabled { SnapshotCache.save(snapshot, key: "claude") }
    }

    private func empty(plan: String? = nil, status: ProviderStatus) -> ProviderSnapshot {
        ProviderSnapshot(name: name, planLabel: plan, windows: [], creditsLabel: nil, status: status, fetchedAt: nil)
    }

    public static func parseUsage(_ data: Data) -> [LimitWindow]? {
        guard let response = try? JSONDecoder().decode(UsageResponse.self, from: data) else { return nil }
        return windows(from: response)
    }

    public static func parseLocalUsageCache(_ data: Data) -> (windows: [LimitWindow], fetchedAt: Date)? {
        guard let cache = try? JSONDecoder().decode(ClaudeConfig.self, from: data),
              let entry = cache.cachedUsageUtilization,
              let fetchedAtMs = entry.fetchedAtMs?.value,
              let utilization = entry.utilization,
              let windows = windows(from: utilization),
              !windows.isEmpty else { return nil }
        return (windows, Date(timeIntervalSince1970: fetchedAtMs / 1_000))
    }

    private static func windows(from response: UsageResponse) -> [LimitWindow]? {
        if let limits = response.limits, !limits.isEmpty {
            return limits.compactMap { limit in
                guard let percent = limit.percent?.value else { return nil }
                let label: String
                switch limit.kind {
                case "session": label = "Session (5h)"
                case "weekly_all": label = "Weekly (all)"
                case "weekly_scoped":
                    let scope = limit.scope?.model?.displayName?.trimmingCharacters(in: .whitespacesAndNewlines)
                    label = "Weekly (\((scope?.isEmpty == false ? scope : nil) ?? "scoped"))"
                case let kind?: label = kind.replacingOccurrences(of: "_", with: " ").capitalized
                case nil: label = "Limit"
                }
                return LimitWindow(
                    label: label,
                    percent: percent,
                    resetsAt: DateParsing.iso8601(limit.resetsAt),
                    isActive: limit.isActive ?? true
                )
            }
        }

        var windows: [LimitWindow] = []
        if let value = response.fiveHour?.utilization?.value {
            windows.append(LimitWindow(label: "Session (5h)", percent: value, resetsAt: DateParsing.iso8601(response.fiveHour?.resetsAt)))
        }
        if let value = response.sevenDay?.utilization?.value {
            windows.append(LimitWindow(label: "Weekly (all)", percent: value, resetsAt: DateParsing.iso8601(response.sevenDay?.resetsAt)))
        }
        return windows
    }

    private static func loadCredentials(path: String?) async -> CredentialResult {
        await Task.detached(priority: .utility) {
            if let path {
                guard FileManager.default.isReadableFile(atPath: path) else { return .missing }
                guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return .missing }
                return decodeCredentials(data)
            }

            let process = Process()
            let output = Pipe()
            let errors = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
            process.arguments = ["find-generic-password", "-s", "Claude Code-credentials", "-w"]
            process.standardOutput = output
            process.standardError = errors
            do {
                try process.run()
                process.waitUntilExit()
                let data = output.fileHandleForReading.readDataToEndOfFile()
                if process.terminationStatus == 0 { return decodeCredentials(data) }
                let errorData = errors.fileHandleForReading.readDataToEndOfFile()
                let message = String(decoding: errorData, as: UTF8.self).lowercased()
                if process.terminationStatus == 44 || message.contains("could not be found") {
                    return .missing
                }
                return .denied
            } catch {
                return .denied
            }
        }.value
    }

    private static func decodeCredentials(_ data: Data) -> CredentialResult {
        guard let container = try? JSONDecoder().decode(CredentialContainer.self, from: data),
              let oauth = container.claudeAiOauth else { return .malformed }
        return .credentials(oauth)
    }
}

private struct ClaudeConfig: Decodable, Sendable {
    struct CachedUsage: Decodable, Sendable {
        let fetchedAtMs: FlexibleDouble?
        let utilization: UsageResponse?
    }

    let cachedUsageUtilization: CachedUsage?
}

private enum CredentialResult: Sendable {
    case credentials(ClaudeCredentials)
    case missing
    case denied
    case malformed
}

private struct CredentialContainer: Decodable, Sendable {
    let claudeAiOauth: ClaudeCredentials?
}

private struct ClaudeCredentials: Decodable, Sendable {
    let accessToken: String?
    let expiresAt: Double?
    let subscriptionType: String?
}

private struct ClaudeLimitWindow: Decodable, Sendable {
    let utilization: FlexibleDouble?
    let resetsAt: String?

    enum CodingKeys: String, CodingKey { case utilization; case resetsAt = "resets_at" }
}

private struct ClaudeLimit: Decodable, Sendable {
    struct Scope: Decodable, Sendable {
        struct Model: Decodable, Sendable {
            let displayName: String?
            enum CodingKeys: String, CodingKey { case displayName = "display_name" }
        }
        let model: Model?
    }

    let kind: String?
    let percent: FlexibleDouble?
    let resetsAt: String?
    let scope: Scope?
    let isActive: Bool?

    enum CodingKeys: String, CodingKey {
        case kind, percent, scope
        case resetsAt = "resets_at"
        case isActive = "is_active"
    }
}

private struct UsageResponse: Decodable, Sendable {
    let fiveHour: ClaudeLimitWindow?
    let sevenDay: ClaudeLimitWindow?
    let limits: [ClaudeLimit]?

    enum CodingKeys: String, CodingKey {
        case fiveHour = "five_hour"
        case sevenDay = "seven_day"
        case limits
    }
}
