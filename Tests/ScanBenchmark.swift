import Foundation

// Same workload for before/after builds. Never use the account running this test.
@main struct ScanBenchmark {
    static func main() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let claude = home.appendingPathComponent("Library/Application Support/Claude/claude-code-sessions/a/b")
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier:"en_US_POSIX")
        fmt.dateFormat = "yyyy/MM/dd"
        let codex = home.appendingPathComponent(".codex/sessions/" + fmt.string(from:Date()))
        try fm.createDirectory(at:claude,withIntermediateDirectories:true)
        defer { try? fm.removeItem(at:home) }
        try fm.createDirectory(at:codex,withIntermediateDirectories:true)
        let pad = String(repeating:"x",count:2048)
        for i in 0..<256 {
            let id = "local_" + UUID().uuidString
            let row:[String:Any] = ["sessionId":id,"title":"Fixture \(i)","interruptedAwaitingPerson":true,"body":pad]
            try JSONSerialization.data(withJSONObject:row).write(to:claude.appendingPathComponent(id+".json"))
        }
        let noise = String(repeating:"{\"payload\":\"\(pad)\"}\n",count:250)
        let sample = #"{"timestamp":"2026-01-02T03:04:05Z","payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":37,"resets_at":4102444800,"window_minutes":300}}}}"#
        for i in 0..<12 {
            try Data((noise+sample+"\n").utf8).write(to:codex.appendingPathComponent("\(i).jsonl"))
        }
        for i in 0...10 {
            let t = DispatchTime.now()
            try autoreleasepool {
                let report = AgentData.read(home:home)
                guard AgentData.codexUsage(root:home.appendingPathComponent(".codex")).first?.remaining == 63, report.claude.chats.count == 64 else {
                    throw CocoaError(.fileReadCorruptFile)
                }
            }
            print(i,Double(DispatchTime.now().uptimeNanoseconds - t.uptimeNanoseconds)/1e6)
        }
    }
}
