import AIUsageCore
import Darwin
import Foundation

nonisolated(unsafe) private var failureMessages: [String] = []
nonisolated(unsafe) private var checkCount = 0

private func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    checkCount += 1
    guard !condition() else { return }
    failureMessages.append(message)
    print("CHECK FAILED: \(message)")
}

private func require<T>(_ value: T?, _ message: String) -> T? {
    check(value != nil, message)
    return value
}

private func testProgressBarsCoverEverySeverityBoundary() {
    check(UsageFormatter.bar(percent: 0) == "░░░░░░░░░░", "0% progress bar")
    check(UsageFormatter.bar(percent: 69) == "▓▓▓▓▓▓▓░░░", "69% progress bar")
    check(UsageFormatter.bar(percent: 70) == "▓▓▓▓▓▓▓░░░", "70% progress bar")
    check(UsageFormatter.bar(percent: 89) == "▓▓▓▓▓▓▓▓▓░", "89% progress bar")
    check(UsageFormatter.bar(percent: 90) == "▓▓▓▓▓▓▓▓▓░", "90% progress bar")
    check(UsageFormatter.bar(percent: 100) == "▓▓▓▓▓▓▓▓▓▓", "100% progress bar")
    check(UsageFormatter.bar(percent: .nan) == "░░░░░░░░░░", "NaN progress bar")
    check(UsageFormatter.roundedPercent(.infinity) == 0, "infinite percentage clamps to zero")
}

private func testRelativeTimeChoosesConciseUnits() {
    let now = Date(timeIntervalSince1970: 1_000_000)
    check(UsageFormatter.relativeTime(until: now.addingTimeInterval(-1), now: now) == "now", "past reset is now")
    check(UsageFormatter.relativeTime(until: now, now: now) == "now", "current reset is now")
    check(UsageFormatter.relativeTime(until: now.addingTimeInterval(30), now: now) == "in <1m", "sub-minute reset")
    check(UsageFormatter.relativeTime(until: now.addingTimeInterval(45 * 60), now: now) == "in 45m", "minute reset")
    check(UsageFormatter.relativeTime(until: now.addingTimeInterval((2 * 60 + 58) * 60), now: now) == "in 2h 58m", "hour and minute reset")
    check(UsageFormatter.relativeTime(until: now.addingTimeInterval(8 * 3_600), now: now) == "in 8h", "whole-hour reset")
    check(UsageFormatter.relativeTime(until: now.addingTimeInterval((6 * 24 + 21) * 3_600), now: now) == "in 6d 21h", "day and hour reset")
}

private func testResetDescriptionUsesInjectedLocaleAndHandlesPastDate() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    let now = Date(timeIntervalSince1970: 1_000_000)
    let reset = now.addingTimeInterval(-60)
    check(
        UsageFormatter.resetDescription(
            reset,
            now: now,
            calendar: calendar,
            locale: Locale(identifier: "en_US")
        ) == "resets 1:45 PM (now)",
        "reset description uses the injected locale and marks past dates as now"
    )
}

private func testStatusItemChoosesClaudeSessionAndCodexHighestActiveLimit() {
    let claude = ProviderSnapshot(
        name: "Claude Code", planLabel: "Pro",
        windows: [
            LimitWindow(label: "Session (5h)", percent: 83, resetsAt: nil),
            LimitWindow(label: "Weekly (all)", percent: 95, resetsAt: nil)
        ], creditsLabel: nil, status: .ok, fetchedAt: Date()
    )
    let codex = ProviderSnapshot(
        name: "Codex", planLabel: "Plus",
        windows: [
            LimitWindow(label: "Session (5h)", percent: 2, resetsAt: nil),
            LimitWindow(label: "Weekly", percent: 91, resetsAt: nil, isActive: false)
        ], creditsLabel: nil, status: .ok, fetchedAt: Date()
    )
    check(UsageFormatter.statusItemTitle(claude: claude, codex: codex) == "✳ 83% ⬡ 2%", "status item limit selection")
}

private func testWarningMarkerAndUnavailableProviderRenderCorrectly() {
    let claude = ProviderSnapshot(
        name: "Claude Code", planLabel: nil,
        windows: [LimitWindow(label: "Session (5h)", percent: 90, resetsAt: nil)],
        creditsLabel: nil, status: .ok, fetchedAt: Date()
    )
    let codex = ProviderSnapshot(
        name: "Codex", planLabel: nil, windows: [], creditsLabel: nil,
        status: .notLoggedIn(hint: "run `codex login`"), fetchedAt: nil
    )
    check(UsageFormatter.statusItemTitle(claude: claude, codex: codex) == "⚠✳ 90% ⬡ –", "warning and unavailable status item segments")
}

private func testFullClaudeSampleUsesLimitsAndScopedLabels() {
    let data = Data(#"""
    {
      "five_hour":{"utilization":83.0,"resets_at":"2026-07-18T17:09:59.76+00:00"},
      "seven_day":{"utilization":7.0,"resets_at":"2026-07-19T00:00:00+00:00"},
      "limits":[
        {"kind":"session","percent":83,"resets_at":"2026-07-18T17:09:59.76+00:00","is_active":true},
        {"kind":"weekly_all","percent":7,"resets_at":"2026-07-19T00:00:00+00:00"},
        {"kind":"weekly_scoped","percent":11,"resets_at":"2026-07-19T00:00:00+00:00","scope":{"model":{"display_name":"Fable"}}}
      ]
    }
    """#.utf8)
    guard let windows = require(ClaudeProvider.parseUsage(data), "full Claude response parses") else { return }
    check(windows.map(\.label) == ["Session (5h)", "Weekly (all)", "Weekly (Fable)"], "Claude scoped labels")
    check(windows.map(\.percent) == [83, 7, 11], "Claude limit percentages")
    check(windows[0].resetsAt != nil, "Claude reset timestamp")
}

private func testClaudeFallsBackToLegacyWindows() {
    let data = Data(#"""
    {
      "five_hour":{"utilization":42.5,"resets_at":"2026-07-18T17:09:59Z"},
      "seven_day":{"utilization":9,"resets_at":null}
    }
    """#.utf8)
    guard let windows = require(ClaudeProvider.parseUsage(data), "legacy Claude response parses") else { return }
    check(windows.map(\.label) == ["Session (5h)", "Weekly (all)"], "legacy Claude labels")
    check(windows[0].percent == 42.5, "legacy Claude percentage")
    check(windows[1].resetsAt == nil, "legacy Claude missing reset")
}

private func testClaudeCodeLocalUsageCacheIsParsed() {
    let data = Data(#"""
    {
      "cachedUsageUtilization": {
        "fetchedAtMs": 1784394052196,
        "utilization": {
          "limits": [
            {"kind":"session","percent":100,"resets_at":"2026-07-18T17:10:00Z","is_active":true},
            {"kind":"weekly_all","percent":8,"resets_at":"2026-07-18T23:00:00Z","is_active":false},
            {"kind":"weekly_scoped","percent":14,"resets_at":"2026-07-18T23:00:00Z","scope":{"model":{"display_name":"Fable"}}}
          ]
        }
      }
    }
    """#.utf8)
    guard let cached = require(ClaudeProvider.parseLocalUsageCache(data), "Claude local cache parses") else { return }
    check(cached.windows.map(\.label) == ["Session (5h)", "Weekly (all)", "Weekly (Fable)"], "Claude cache labels")
    check(cached.windows.map(\.percent) == [100, 8, 14], "Claude cache percentages")
    check(cached.fetchedAt.timeIntervalSince1970 == 1_784_394_052.196, "Claude cache timestamp")
}

private func testFullCodexResponseAcceptsNumericPercentages() {
    let data = Data(#"""
    {
      "plan_type":"plus",
      "rate_limit":{"primary_window":{"used_percent":2,"limit_window_seconds":604800,"reset_at":1784988408},"secondary_window":null},
      "credits":{"has_credits":false,"balance":"0"}
    }
    """#.utf8)
    guard let parsed = require(CodexProvider.parseUsage(data), "full Codex response parses") else { return }
    check(parsed.plan == "plus", "Codex plan")
    check(parsed.windows.count == 2, "Codex synthesized session window count")
    check(parsed.windows.map(\.label) == ["Session (5h)", "Weekly"], "Codex numeric response labels")
    check(parsed.windows.map(\.percent) == [0, 2], "Codex numeric percentages")
    check(parsed.windows[0].detail == "Not reported by Codex", "Codex missing session detail")
    check(parsed.windows[0].isReported == false, "Codex missing session report flag")
    check(parsed.credits == nil, "Codex absent credits")
}

private func testCodexIncludesSecondaryWindowsAndCredits() {
    let data = Data(#"""
    {
      "rate_limit":{
        "primary_window":{"used_percent":2.5,"limit_window_seconds":18000,"reset_at":1784988408},
        "secondary_window":{"used_percent":"12","limit_window_seconds":7200,"reset_at":1784990000}
      },
      "credits":{"has_credits":true,"balance":"4.25"}
    }
    """#.utf8)
    guard let parsed = require(CodexProvider.parseUsage(data), "Codex secondary-window response parses") else { return }
    check(parsed.windows.map(\.label) == ["Session (5h)", "~2h window"], "Codex secondary labels")
    check(parsed.windows.map(\.percent) == [2.5, 12], "Codex secondary percentages")
    check(parsed.credits == "Credits: 4.25", "Codex credits")
}

private func testCodexIncludesAdditionalMeteredLimits() {
    let data = Data(#"""
    {
      "rate_limit": {
        "primary_window": {"used_percent": 3, "limit_window_seconds": 18000}
      },
      "additional_rate_limits": [{
        "limit_name": "Code review",
        "rate_limit": {
          "primary_window": {"used_percent": 21, "limit_window_seconds": 604800}
        }
      }]
    }
    """#.utf8)
    guard let parsed = require(CodexProvider.parseUsage(data), "Codex additional-limit response parses") else { return }
    check(parsed.windows.map(\.label) == ["Session (5h)", "Code review · Weekly"], "Codex additional limit labels")
    check(parsed.windows.map(\.percent) == [3, 21], "Codex additional limit percentages")
}

private func testCodexRolloutEventsRestoreFiveHourWindow() {
    let now = Date(timeIntervalSince1970: 1_784_400_000)
    let data = Data(#"""
    {"timestamp":"2026-07-18T14:10:00Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":3,"window_minutes":300,"resets_at":1784407200},"secondary":{"used_percent":15,"window_minutes":10080,"resets_at":1784988407},"plan_type":"plus"}}}
    """#.utf8)
    guard let rollout = require(CodexProvider.parseRolloutEvents(data, now: now), "Codex rollout parses") else { return }
    check(rollout.plan == "plus", "Codex rollout plan")
    check(rollout.windows.map(\.label).sorted() == ["Session (5h)", "Weekly"], "Codex rollout labels")
    check(rollout.hasSessionHistory, "Codex rollout session history")
    let live = [
        LimitWindow(label: "Session (5h)", percent: 0, resetsAt: nil, detail: "Not reported by Codex", isReported: false),
        LimitWindow(label: "Weekly", percent: 15, resetsAt: Date(timeIntervalSince1970: 1_784_988_407))
    ]
    let merged = CodexProvider.mergedWindows(live: live, rollout: rollout)
    check(merged.map(\.percent) == [3, 15], "Codex rollout merged percentages")
    check(merged.map(\.isReported) == [true, true], "Codex rollout merged report flags")
}

private func testExpiredCodexSessionBecomesInactiveZeroInsteadOfUnknown() {
    let now = Date(timeIntervalSince1970: 1_784_500_000)
    let data = Data(#"""
    {"timestamp":"2026-07-11T16:55:32Z","payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":100,"window_minutes":300,"resets_at":1784400000},"plan_type":"plus"}}}
    """#.utf8)
    guard let rollout = require(CodexProvider.parseRolloutEvents(data, now: now), "expired Codex rollout parses") else { return }
    let live = [LimitWindow(label: "Session (5h)", percent: 0, resetsAt: nil, detail: "Not reported by Codex", isReported: false)]
    let merged = CodexProvider.mergedWindows(live: live, rollout: rollout)
    check(merged[0].percent == 0, "expired Codex session percentage")
    check(merged[0].isReported, "expired Codex session report flag")
    check(merged[0].detail == "No active usage in this window", "expired Codex session detail")
}

private func testMalformedAndEmptyObjectsAreHarmless() async {
    check(ClaudeProvider.parseUsage(Data("not json".utf8)) == nil, "malformed Claude response")
    check(CodexProvider.parseUsage(Data("not json".utf8)) == nil, "malformed Codex response")
    check(ClaudeProvider.parseUsage(Data("{}".utf8))?.isEmpty == true, "empty Claude response")
    check(CodexProvider.parseUsage(Data("{}".utf8))?.windows.isEmpty == true, "empty Codex response")
    let claude = ClaudeProvider(credentialsPath: "/path/that/does/not/exist", cacheEnabled: false)
    let response = await claude.handleUsageResponse(data: Data("{}".utf8), statusCode: 200, plan: nil)
    check(response.status == .badResponse, "empty successful Claude response maps to bad response")
}

private func testUnauthorizedResponsesMapToExpiredIndependently() async {
    let claude = ClaudeProvider(credentialsPath: "/missing", cacheEnabled: false)
    let codex = CodexProvider(authPath: "/missing", cacheEnabled: false)
    let claudeSnapshot = await claude.handleUsageResponse(data: Data(), statusCode: 401, plan: "Pro")
    let codexSnapshot = await codex.handleUsageResponse(data: Data(), statusCode: 403, jwtPlan: "Plus")
    check(claudeSnapshot.status == .expired(hint: ProviderConstants.claudeExpiredHint), "Claude unauthorized response")
    check(codexSnapshot.status == .expired(hint: ProviderConstants.codexExpiredHint), "Codex unauthorized response")
}

private func testRateLimitedResponsesMapToRateLimitedState() async {
    let claude = ClaudeProvider(credentialsPath: "/missing", cacheEnabled: false)
    let codex = CodexProvider(authPath: "/missing", cacheEnabled: false)
    let claudeSnapshot = await claude.handleUsageResponse(data: Data(), statusCode: 429, plan: "Pro")
    let codexSnapshot = await codex.handleUsageResponse(data: Data(), statusCode: 429, jwtPlan: "Plus")
    if case .rateLimited(lastGood: nil, retryAt: let retryAt) = claudeSnapshot.status {
        check(retryAt != nil, "Claude rate limit retry time")
    } else {
        check(false, "Claude exposes rate-limited state")
    }
    if case .rateLimited(lastGood: nil, retryAt: let retryAt) = codexSnapshot.status {
        check(retryAt != nil, "Codex rate limit retry time")
    } else {
        check(false, "Codex exposes rate-limited state")
    }
}

private func testMissingAuthFileMapsToNotLoggedIn() async {
    let provider = CodexProvider(authPath: "/definitely/missing/aiusage-auth.json", cacheEnabled: false)
    let snapshot = await provider.fetch()
    check(snapshot.status == .notLoggedIn(hint: ProviderConstants.codexLoginHint), "missing Codex auth file")
}

private func testISO8601ParsingSupportsFractionalAndWholeSeconds() {
    check(DateParsing.iso8601("2026-07-18T17:09:59.76+00:00") != nil, "fractional ISO-8601 timestamp")
    check(DateParsing.iso8601("2026-07-18T17:09:59Z") != nil, "whole-second ISO-8601 timestamp")
    check(DateParsing.iso8601("not-a-date") == nil, "malformed ISO-8601 timestamp")
}

private func testJWTPlanClaimIsDecodedWithoutValidSignature() {
    let json = #"{"https://api.openai.com/auth":{"chatgpt_plan_type":"plus"}}"#
    let payload = Data(json.utf8).base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
    check(CodexProvider.planFromJWT("header.\(payload).signature") == "Plus", "JWT plan claim")
    check(CodexProvider.planFromJWT("invalid") == nil, "malformed JWT")
}

testProgressBarsCoverEverySeverityBoundary()
testRelativeTimeChoosesConciseUnits()
testResetDescriptionUsesInjectedLocaleAndHandlesPastDate()
testStatusItemChoosesClaudeSessionAndCodexHighestActiveLimit()
testWarningMarkerAndUnavailableProviderRenderCorrectly()
testFullClaudeSampleUsesLimitsAndScopedLabels()
testClaudeFallsBackToLegacyWindows()
testClaudeCodeLocalUsageCacheIsParsed()
testFullCodexResponseAcceptsNumericPercentages()
testCodexIncludesSecondaryWindowsAndCredits()
testCodexIncludesAdditionalMeteredLimits()
testCodexRolloutEventsRestoreFiveHourWindow()
testExpiredCodexSessionBecomesInactiveZeroInsteadOfUnknown()
await testMalformedAndEmptyObjectsAreHarmless()
await testUnauthorizedResponsesMapToExpiredIndependently()
await testRateLimitedResponsesMapToRateLimitedState()
await testMissingAuthFileMapsToNotLoggedIn()
testISO8601ParsingSupportsFractionalAndWholeSeconds()
testJWTPlanClaimIsDecodedWithoutValidSignature()

if failureMessages.isEmpty {
    print("ALL CHECKS PASSED (\(checkCount))")
    exit(EXIT_SUCCESS)
}

print("\(failureMessages.count) OF \(checkCount) CHECKS FAILED")
exit(EXIT_FAILURE)
