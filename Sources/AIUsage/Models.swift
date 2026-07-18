import Foundation

public enum ProviderStatus: Sendable, Equatable {
    case ok
    case notLoggedIn(hint: String)
    case expired(hint: String)
    case apiKeyMode
    case keychainDenied
    case offline(lastGood: Date?)
    case rateLimited(lastGood: Date?, retryAt: Date?)
    case badResponse
}

public struct LimitWindow: Sendable, Equatable {
    public let label: String
    public let percent: Double
    public let resetsAt: Date?
    public let isActive: Bool
    public let detail: String?
    public let isReported: Bool

    public init(
        label: String,
        percent: Double,
        resetsAt: Date?,
        isActive: Bool = true,
        detail: String? = nil,
        isReported: Bool = true
    ) {
        self.label = label
        self.percent = percent.isFinite ? min(max(percent, 0), 100) : 0
        self.resetsAt = resetsAt
        self.isActive = isActive
        self.detail = detail
        self.isReported = isReported
    }
}

public struct ProviderSnapshot: Sendable, Equatable {
    public let name: String
    public let planLabel: String?
    public let windows: [LimitWindow]
    public let creditsLabel: String?
    public let status: ProviderStatus
    public let fetchedAt: Date?

    public init(
        name: String,
        planLabel: String?,
        windows: [LimitWindow],
        creditsLabel: String?,
        status: ProviderStatus,
        fetchedAt: Date?
    ) {
        self.name = name
        self.planLabel = planLabel
        self.windows = windows
        self.creditsLabel = creditsLabel
        self.status = status
        self.fetchedAt = fetchedAt
    }
}

public protocol UsageProvider: Sendable {
    var name: String { get }
    func fetch() async -> ProviderSnapshot
}

public enum ProviderConstants {
    public static let claudeLoginHint = "run `claude`"
    public static let claudeExpiredHint = "open Claude Code to re-login"
    public static let codexLoginHint = "run `codex login`"
    public static let codexExpiredHint = "open Codex to re-login"
}

public enum DateParsing {
    public static func iso8601(_ string: String?) -> Date? {
        guard let string else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: string) { return date }
        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]
        return standard.date(from: string)
    }
}

struct FlexibleDouble: Decodable, Sendable {
    let value: Double?

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            value = nil
        } else if let number = try? container.decode(Double.self) {
            value = number.isFinite ? number : nil
        } else if let string = try? container.decode(String.self), let number = Double(string), number.isFinite {
            value = number
        } else {
            value = nil
        }
    }
}

struct FlexibleInt: Decodable, Sendable {
    let value: Int?

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            value = nil
        } else if let number = try? container.decode(Int.self) {
            value = number
        } else if let number = try? container.decode(Double.self),
                  number.isFinite,
                  number >= Double(Int.min),
                  number <= Double(Int.max) {
            value = Int(number)
        } else if let string = try? container.decode(String.self) {
            value = Int(string)
        } else {
            value = nil
        }
    }
}

extension String {
    var planCapitalized: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed.prefix(1).uppercased() + trimmed.dropFirst()
    }
}
