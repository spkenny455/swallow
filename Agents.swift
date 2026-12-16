import Foundation
import SQLite3

struct AgentData {
    var cursor: [AttentionItem] = []
    var grok = GrokStatus()
    var claude = ClaudeStatus()
    var attention: [AttentionItem]?
    static func read(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Self {
        var result = Self()
        let root = home.appendingPathComponent(".codex")
        result.cursor = AttentionItem.cursorChats(home:home)
        result.grok = GrokStatus.read(home:home)
        result.claude = ClaudeStatus.read(home: home)
        result.attention = AttentionItem.read(root: root)
        return result
    }

    static func summary(_ periods:[UsageWindow]) -> String {
        guard let reported = periods.first?.reported else { return "No recent Codex limit reported" }
        return periods.map { "\($0.remaining)% of \($0.period) limit left" }.joined(separator:" · ")
            + "  ·  reported " + String(ISO8601DateFormatter().string(from:reported).prefix(10))
    }

    // Rollouts stay under their creation date, including old chats active today.
    // Read the same local index as the conversation picker, in read-only mode.
    private static func recentRollouts(root:URL) -> [URL] {
        let base = root.appendingPathComponent("sessions")
        var db:OpaquePointer?, statement:OpaquePointer?
        defer { sqlite3_finalize(statement); sqlite3_close(db) }
        guard sqlite3_open_v2(root.appendingPathComponent("state_5.sqlite").path,&db,SQLITE_OPEN_READONLY,nil) == SQLITE_OK,
              sqlite3_prepare_v2(db,"SELECT rollout_path FROM threads t WHERE \(AttentionItem.codexConversationPredicate) ORDER BY updated_at DESC LIMIT 12",-1,&statement,nil) == SQLITE_OK else { return [] }
        var urls:[URL] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let raw = sqlite3_column_text(statement,0) else { continue }
            let url = URL(fileURLWithPath:String(cString:raw))
            if let contained = PrivateInput.containedFile(url,in:base,type:"jsonl") { urls.append(contained) }
        }
        return urls
    }

    static func codexUsage(root:URL,now:Date = Date()) -> [UsageWindow] {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier:"en_US_POSIX")
        fmt.dateFormat = "yyyy/MM/dd"
        var files = Set(recentRollouts(root:root))
        for offset in 0..<7 {
            guard let day = Calendar.current.date(byAdding:.day,value:-offset,to:now) else { continue }
            let dir = root.appendingPathComponent("sessions/" + fmt.string(from:day))
            let logs = (try? FileManager.default.contentsOfDirectory(at:dir,includingPropertiesForKeys:[.contentModificationDateKey])) ?? []
            files.formUnion(logs.compactMap { PrivateInput.containedFile($0,in:root.appendingPathComponent("sessions"),type:"jsonl") })
        }
        let sorted = files.map {
            ($0,(try? $0.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate) ?? .distantPast)
        }.sorted { $0.1 > $1.1 }
        var latest:CodexReport?
        for (url,_) in sorted.prefix(84) {
            guard let report = CodexReport.read(url), report.timestamp > (latest?.timestamp ?? .distantPast),
                  report.periods.contains(where:{ ($0.resets ?? .distantPast) > now }) else { continue }
            latest = report
        }
        return latest?.periods.filter { ($0.resets ?? .distantPast) > now } ?? []
    }
}

// Cache derived limits only. Opening first binds the stamp and bytes to the
// same file even when an agent replaces its rollout during a refresh.
private struct CodexReport {
    let timestamp: Date
    let periods: [UsageWindow]

    private struct Stamp: Equatable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let seconds: Int
        let nanos: Int
        let changedSeconds: Int
        let changedNanos: Int
        init?(_ file:FileHandle) {
            var info = stat()
            guard fstat(file.fileDescriptor,&info) == 0, info.st_size >= 0 else { return nil }
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            seconds = info.st_mtimespec.tv_sec
            nanos = info.st_mtimespec.tv_nsec
            changedSeconds = info.st_ctimespec.tv_sec
            changedNanos = info.st_ctimespec.tv_nsec
        }
    }
    private final class Entry {
        let stamp: Stamp
        let report: CodexReport?
        init(_ stamp:Stamp,_ report:CodexReport?) { self.stamp = stamp; self.report = report }
    }
    private static let cache: NSCache<NSString,Entry> = {
        let cache = NSCache<NSString,Entry>()
        cache.countLimit = 96
        return cache
    }()
    static func read(_ url:URL) -> Self? {
        guard let file = try? PrivateInput.openRegularFile(url) else { return nil }
        defer { try? file.close() }
        guard let stamp = Stamp(file) else { return nil }
        let key = url.path as NSString
        if let hit = cache.object(forKey:key), hit.stamp == stamp { return hit.report }
        guard stamp.size > 0 else { return nil }
        let count = min(512_000,stamp.size)
        do {
            try file.seek(toOffset:UInt64(stamp.size-count))
            let bytes = try file.read(upToCount:Int(count)) ?? Data()
            let report = parse(bytes)
            if bytes.count == count, Stamp(file) == stamp {
                cache.setObject(Entry(stamp,report),forKey:key)
            }
            return report
        } catch { return nil }
    }

    // Work backwards in bytes. A log tail can begin inside a UTF-8 scalar.
    private static func parse(_ bytes:Data) -> Self? {
        let marker = Data("\"rate_limits\"".utf8)
        let newline = Data([10])
        var end = bytes.endIndex
        while let match = bytes.range(of:marker,options:.backwards,in:0..<end) {
            let start = bytes.range(of:newline,options:.backwards,in:0..<match.lowerBound)?.upperBound ?? 0
            let stop = bytes.range(of:newline,in:match.upperBound..<end)?.lowerBound ?? end
            end = start
            guard let event = try? JSONSerialization.jsonObject(with:bytes[start..<stop]) as? [String:Any],
                  let stamp = event["timestamp"] as? String, stamp.utf8.count <= 64,
                  let payload = event["payload"] as? [String:Any], payload["type"] as? String == "token_count",
                  let limits = payload["rate_limits"] as? [String:Any], (limits["limit_id"] as? String ?? "codex") == "codex" else { continue }
            guard let reported = ClaudeUsage.date(stamp) else { continue }
            let periods = UsageWindow.codex(limits, reported:reported)
            if !periods.isEmpty { return Self(timestamp:reported,periods:periods) }
        }
        return nil
    }
}
