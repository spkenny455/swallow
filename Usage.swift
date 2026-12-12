import Foundation

enum BudgetProvider: String, CaseIterable {
    case openAI = "OpenAI", claude = "Claude", grok = "Grok", gemini = "Gemini"

    var appIDs: [String] {
        switch self {
        case .openAI: return ["com.openai.codex","com.openai.chat"]
        case .claude: return ["com.anthropic.claudefordesktop"]
        case .grok: return ["com.anysphere.sand"]
        case .gemini: return ["com.google.GeminiMacOS"]
        }
    }

    var reportSource: String {
        switch self {
        case .openAI: return "Codex usage report"
        case .claude: return "Claude account report"
        case .grok: return "Grok Bot usage report"
        case .gemini: return "Gemini"
        }
    }

    func detected(home:URL, installed:(String)->Bool) -> Bool {
        if appIDs.contains(where:installed) { return true }
        let paths: [String]
        switch self {
        case .openAI: paths = [".codex/config.toml"]
        case .claude: paths = [".claude/settings.json",".claude.json"]
        case .grok: paths = []
        case .gemini: paths = [".gemini/settings.json",".gemini/google_accounts.json"]
        }
        return paths.contains { FileManager.default.fileExists(atPath:home.appendingPathComponent($0).path) }
    }
}

struct UsageWindow: Equatable {
    let period: String
    let remaining: Int
    let reported: Date?
    var resets: Date? = nil
    var scope: String? = nil
    var historical = false

    static func overview(_ windows: [Self], now: Date = Date()) -> Self? {
        let current = windows.filter { $0.scope == nil && ($0.resets ?? .distantFuture) > now }
        return current.min { $0.remaining < $1.remaining }
    }

    var exactReset: String {
        resets.map { $0.formatted(date:.complete,time:.standard) + " " + (TimeZone.current.abbreviation(for:$0) ?? TimeZone.current.identifier) } ?? "Reset time unavailable"
    }

    func compactReset(now: Date) -> String? {
        guard let resets else { return nil }
        let seconds = resets.timeIntervalSince(now)
        guard seconds > 0 else { return nil }
        if seconds >= 86_400 { return "\(Int(seconds / 86_400))d" }
        if seconds >= 3_600 { return "\(Int(seconds / 3_600))h" }
        return "<1h"
    }

    func resetCaption(now: Date) -> String {
        guard let resets else { return "Reset time unavailable" }
        guard resets > now else { return "Reset " + resets.formatted(date:.abbreviated,time:.shortened) }
        let minutes = max(1,Int(ceil(resets.timeIntervalSince(now)/60)))
        let hours = minutes/60
        let interval = hours >= 24 ? "\(hours/24)d \(hours%24)h" : hours > 0 ? "\(hours)h \(minutes%60)m" : "\(minutes)m"
        return "Resets in " + interval
    }
}

extension UsageWindow {
    func isLastKnown(at now:Date) -> Bool {
        historical || now.timeIntervalSince(reported ?? .distantPast) >= 3600 || (resets ?? .distantFuture) <= now
    }

    // Rollout files use snake_case. The CLI account response uses camelCase.
    static func codex(_ limits:[String:Any], reported:Date) -> [Self] {
        ["primary","secondary"].compactMap { key in
            guard let w = limits[key] as? [String:Any],
                  let used = (w["usedPercent"] ?? w["used_percent"]) as? Double, (0...100).contains(used),
                  let reset = (w["resetsAt"] ?? w["resets_at"]) as? Double, reset.isFinite else { return nil }
            let minutes = (w["windowDurationMins"] ?? w["window_minutes"]) as? Int ?? 0
            let label = minutes == 10080 ? "weekly" : minutes > 0 ? "\(minutes / 60)h" : key
            return Self(period:label,remaining:Int((100-used).rounded()),reported:reported,resets:Date(timeIntervalSince1970:reset))
        }
    }

    static func accountLimits(_ response:[String:Any], now:Date) -> [Self] {
        let byID = response["rateLimitsByLimitId"] as? [String:Any]
        guard let limits = (byID?["codex"] ?? response["rateLimits"]) as? [String:Any],
              (limits["limitId"] as? String ?? "codex") == "codex" else { return [] }
        return codex(limits, reported:now).filter { ($0.resets ?? .distantPast) > now }
    }
}

struct CodexRefresh {
    private var account: [UsageWindow] = []
    private var nextCheck = Date.distantPast
    private var delay = 60.0
    private var checking = false

    func readings(local:[UsageWindow], now:Date) -> [UsageWindow] {
        let active = account.filter { ($0.resets ?? .distantPast) > now }
        if (active.first?.reported ?? .distantPast) > (local.first?.reported ?? .distantPast) { return active }
        return local
    }

    mutating func begin(local:[UsageWindow], now:Date) -> Bool {
        guard !checking, now >= nextCheck,
              now.timeIntervalSince(readings(local:local,now:now).first?.reported ?? .distantPast) > 60 else { return false }
        checking = true
        return true
    }

    mutating func finish(_ result:[UsageWindow], now:Date) {
        checking = false
        if result.isEmpty {
            nextCheck = now.addingTimeInterval(delay)
            delay = min(delay * 2, 900)
        } else {
            account = result
            delay = 60
            nextCheck = now.addingTimeInterval(delay)
        }
    }
}
