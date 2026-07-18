import AppKit
import Foundation

public enum UsageFormatter {
    public static func roundedPercent(_ percent: Double) -> Int {
        guard percent.isFinite else { return 0 }
        return Int(min(max(percent, 0), 100).rounded())
    }

    public static func bar(percent: Double, cells: Int = 10) -> String {
        let safeCells = max(0, cells)
        let value = percent.isFinite ? min(max(percent, 0), 100) : 0
        let filled = min(safeCells, max(0, Int((value / 100 * Double(safeCells)).rounded())))
        return String(repeating: "▓", count: filled) + String(repeating: "░", count: safeCells - filled)
    }

    public static func relativeTime(until date: Date, now: Date = Date()) -> String {
        let seconds = date.timeIntervalSince(now)
        guard seconds > 0 else { return "now" }
        guard seconds >= 60 else { return "in <1m" }
        let minutes = Int(seconds / 60)
        let days = minutes / (24 * 60)
        if days > 0 {
            let hours = (minutes % (24 * 60)) / 60
            return hours == 0 ? "in \(days)d" : "in \(days)d \(hours)h"
        }
        let hours = minutes / 60
        let remainder = minutes % 60
        if hours == 0 { return "in \(minutes)m" }
        if remainder == 0 { return "in \(hours)h" }
        return "in \(hours)h \(remainder)m"
    }

    public static func resetDescription(
        _ date: Date?,
        now: Date = Date(),
        calendar: Calendar = .current,
        locale: Locale = .current
    ) -> String? {
        guard let date else { return nil }
        return "resets \(clockTime(date, calendar: calendar, locale: locale)) (\(relativeTime(until: date, now: now)))"
    }

    static func updatedDescription(date: Date?, now: Date = Date()) -> String {
        guard let date else { return "Not updated yet" }
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        return seconds < 60 ? "Updated \(seconds)s ago" : "Updated \(seconds / 60)m ago"
    }

    public static func statusItemTitle(claude: ProviderSnapshot, codex: ProviderSnapshot) -> String {
        segment(symbol: "✳", snapshot: claude, preferSession: true) + " "
            + segment(symbol: "⬡", snapshot: codex, preferSession: false)
    }

    @MainActor
    static func attributedStatusItemTitle(claude: ProviderSnapshot, codex: ProviderSnapshot) -> NSAttributedString {
        let result = NSMutableAttributedString()
        appendStatusSegment(to: result, snapshot: claude, preferSession: true)
        result.append(NSAttributedString(string: "  "))
        appendStatusSegment(to: result, snapshot: codex, preferSession: false)
        return result
    }

    static func statusItemTooltip(claude: ProviderSnapshot, codex: ProviderSnapshot) -> String {
        [tooltipLine(for: claude), tooltipLine(for: codex)].joined(separator: "\n")
    }

    static func attributedLimitTitle(window: LimitWindow, now: Date = Date()) -> NSAttributedString {
        let percent = roundedPercent(window.percent)
        let prefix = "\(window.label)   "
        let bar = "\(bar(percent: window.percent)) \(percent)%"
        let reset = resetDescription(window.resetsAt, now: now).map { "  · \($0)" } ?? ""
        let result = NSMutableAttributedString(string: prefix + bar + reset)
        let barRange = NSRange(location: (prefix as NSString).length, length: (bar as NSString).length)
        result.addAttribute(.foregroundColor, value: severityColor(window.percent), range: barRange)
        return result
    }

    static func severityColor(_ percent: Double) -> NSColor {
        if percent >= 90 { return .systemRed }
        if percent >= 70 { return .systemOrange }
        return .systemBlue
    }

    static func statusText(for snapshot: ProviderSnapshot) -> String? {
        switch snapshot.status {
        case .ok: return nil
        case .notLoggedIn(let hint): return "Not logged in — \(hint)"
        case .expired(let hint): return "Session expired — \(hint)"
        case .apiKeyMode: return "Signed in with API key — no plan limits to show"
        case .keychainDenied: return "Keychain access denied — click to retry"
        case .offline(let lastGood):
            if let lastGood {
                return "⚠ offline — data from \(clockTime(lastGood))"
            }
            return "Can't reach \(snapshot.name)"
        case .rateLimited(let lastGood, let retryAt):
            let retry = retryAt.map { " — retrying \(relativeTime(until: $0))" } ?? " — retrying automatically"
            if let lastGood {
                return "Temporarily rate-limited — data from \(clockTime(lastGood))\(retry)"
            }
            return "\(snapshot.name) usage is temporarily rate-limited\(retry)"
        case .badResponse: return "Unexpected response from \(snapshot.name)"
        }
    }

    private static func segment(symbol: String, snapshot: ProviderSnapshot, preferSession: Bool) -> String {
        guard !snapshot.windows.isEmpty,
              snapshot.status == .ok || hasRetainedData(snapshot.status),
              let window = chosenWindow(snapshot.windows, preferSession: preferSession) else {
            return "\(symbol) –"
        }
        let percent = roundedPercent(window.percent)
        return "\(percent >= 90 ? "⚠" : "")\(symbol) \(percent)%"
    }

    private static func chosenWindow(_ windows: [LimitWindow], preferSession: Bool) -> LimitWindow? {
        let active = windows.filter { $0.isActive && $0.isReported }
        if preferSession, let session = active.first(where: { $0.label.hasPrefix("Session") }) { return session }
        return active.max(by: { $0.percent < $1.percent })
    }

    @MainActor
    private static func appendStatusSegment(
        to result: NSMutableAttributedString,
        snapshot: ProviderSnapshot,
        preferSession: Bool
    ) {
        if let icon = ProviderBrand.icon(for: snapshot.name, pointSize: 13) {
            let attachment = NSTextAttachment()
            attachment.image = icon
            attachment.bounds = NSRect(x: 0, y: -2, width: 13, height: 13)
            result.append(NSAttributedString(attachment: attachment))
        } else {
            let glyph = snapshot.name.hasPrefix("Claude") ? "✳" : "⬡"
            result.append(NSAttributedString(
                string: glyph,
                attributes: [
                    .font: NSFont.systemFont(ofSize: 13),
                    .foregroundColor: NSColor.labelColor
                ]
            ))
        }

        let available = !snapshot.windows.isEmpty
            && (snapshot.status == .ok || hasRetainedData(snapshot.status))
        let window = available ? chosenWindow(snapshot.windows, preferSession: preferSession) : nil
        let text = window.map { " \(roundedPercent($0.percent))%" } ?? " –"
        var attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular),
            .foregroundColor: NSColor.labelColor
        ]
        if let window, window.percent >= 90 {
            attributes[.foregroundColor] = NSColor.systemRed
        }
        result.append(NSAttributedString(string: text, attributes: attributes))
    }

    private static func hasRetainedData(_ status: ProviderStatus) -> Bool {
        if case .offline = status { return true }
        if case .rateLimited = status { return true }
        return false
    }

    private static func tooltipLine(for snapshot: ProviderSnapshot) -> String {
        if let status = statusText(for: snapshot) { return "\(snapshot.name): \(status)" }
        return "\(snapshot.name): usage available"
    }

    private static func clockTime(
        _ date: Date,
        calendar: Calendar = .current,
        locale: Locale = .current
    ) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter.string(from: date)
            .replacingOccurrences(of: "\u{202F}", with: " ")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
    }
}
