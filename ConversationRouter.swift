import AppKit
import SQLite3

struct ConversationDestination: Identifiable {
    let chat: AttentionItem
    var folder: String = ""
    var id: String { chat.id }
    var provider: String { chat.agent.name }
    var title: String { chat.name }
    var queues: Bool { UUID(uuidString:id) != nil }
    var action: String { queues ? "Queue in Codex" : chat.claudeRecord != nil ? "Send to Claude" : "Copy message & open" }

    func matches(_ query: String) -> Bool {
        let label = [title, provider, folder].joined(separator:" ")
        return query.split(whereSeparator:{ $0.isWhitespace }).allSatisfy {
            label.localizedStandardContains(String($0))
        }
    }
}

enum ConversationRouter {
    static func recent(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [ConversationDestination] {
        let codexHome = ProcessInfo.processInfo.environment["CODEX_HOME"].map { URL(fileURLWithPath:$0) } ?? home.appendingPathComponent(".codex")
        let native = ClaudeStatus.read(home:home,forRouting:true).destinations + GrokStatus.read(home:home).destinations
        var seen = Set<String>()
        return (codex(at:codexHome) + native.map { ConversationDestination(chat:$0) })
            .sorted { $0.chat.activity == $1.chat.activity ? $0.id < $1.id : $0.chat.activity > $1.chat.activity }
            .filter { seen.insert($0.id).inserted }
    }

    static func codex(at root: URL) -> [ConversationDestination] {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(root.appendingPathComponent("state_5.sqlite").path,&db,SQLITE_OPEN_READONLY,nil) == SQLITE_OK else { return [] }
        let sql = """
        SELECT id,COALESCE(NULLIF(name,''),title),cwd,updated_at
        FROM threads t WHERE \(AttentionItem.codexConversationPredicate)
        ORDER BY updated_at DESC
        """
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db,sql,-1,&stmt,nil) == SQLITE_OK else { return [] }
        func column(_ i:Int32) -> String { sqlite3_column_text(stmt,i).map { String(cString:$0) } ?? "" }
        var rows: [ConversationDestination] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard UUID(uuidString:column(0)) != nil else { continue }
            let title = column(1)
            rows.append(.init(chat:.init(id:column(0),name:title.isEmpty ? "Untitled conversation" : title,status:"",activity:sqlite3_column_double(stmt,3)),folder:URL(fileURLWithPath:column(2)).lastPathComponent))
        }
        return rows
    }

    static func message(_ input: String, _ captures: [SelectionAttachment]) -> String {
        input + captures.enumerated().map { index,capture in
            if let fileName = capture.fileName {
                return "\n\n— File: " + fileName + " —" + (capture.fileText.map { "\n" + $0 } ?? "")
            }
            let label = captures.count == 1 ? "Captured selection" : "Selection " + String(index+1)
            return "\n\n— " + label + " —\n" + description(capture)
        }.joined()
    }

    private static func description(_ capture:SelectionAttachment) -> String {
        var details = ["App: " + capture.app]
        if !capture.windowTitle.isEmpty { details.append("Window: " + capture.windowTitle) }
        details.append("Element: " + capture.role)
        details += capture.fields.map { $0.0 + ": " + $0.1 }
        return details.joined(separator:"\n")
    }

    static var codexExecutable: URL? {
        let paths = [
            "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
            "/Applications/Codex.app/Contents/Resources/codex", "/opt/homebrew/bin/codex", "/usr/local/bin/codex"
        ]
        return paths.first(where:FileManager.default.isExecutableFile(atPath:)).map { URL(fileURLWithPath:$0) }
    }

    struct RouteError: LocalizedError {
        let detail: String
        var errorDescription: String? { detail }
    }

    // One short-lived protocol client per explicit send. Queueing lets the provider
    // serialize input with any active turn in the selected conversation.
    static func queue(_ destination: ConversationDestination, input:String, captures:[SelectionAttachment],
                      executable: URL? = codexExecutable) throws {
        guard destination.queues, let executable else { throw RouteError(detail:"Codex CLI is unavailable.") }
        var items: [[String:Any]] = [["type":"text","text":message(input,captures),"text_elements":[]]]
        for image in captures.compactMap(\.image) {
            guard let png = NSBitmapImageRep(cgImage:image).representation(using:.png,properties:[:]) else {
                throw RouteError(detail:"Couldn’t prepare the selected image.")
            }
            items.append(["type":"image","url":"data:image/png;base64," + png.base64EncodedString()])
        }
        let receipt = UUID().uuidString.lowercased()
        let result = try request(["id":2,"method":"thread/queue/add",
                                  "params":["threadId":destination.id,"input":items,"clientUserMessageId":receipt]], executable:executable)
        guard let submission = result["queuedSubmission"] as? [String:Any],
              submission["clientUserMessageId"] as? String == receipt else {
            throw RouteError(detail:"No matching queue receipt. Check the conversation before retrying.")
        }
    }

    static func accountLimits(executable:URL) throws -> [UsageWindow] {
        let response = try request(["id":2,"method":"account/rateLimits/read"], executable:executable)
        return UsageWindow.accountLimits(response, now:Date())
    }

    private static func request(_ request:[String:Any], executable:URL) throws -> [String:Any] {
        let process = Process(), sink = Pipe(), source = Pipe()
        process.executableURL = executable
        process.arguments = ["app-server","--stdio"]
        process.standardInput = sink; process.standardOutput = source; process.standardError = FileHandle.nullDevice
        try process.run()
        let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline:.now()+20,execute:timeout)
        defer {
            timeout.cancel()
            try? sink.fileHandleForWriting.close()
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
        }
        var buffer = Data()
        func send(_ object:[String:Any]) throws {
            var data = try JSONSerialization.data(withJSONObject:object)
            data.append(10)
            try sink.fileHandleForWriting.write(contentsOf:data)
        }
        func response(_ id:Int) throws -> [String:Any] {
            while true {
                if let newline = buffer.firstIndex(of:10) {
                    let line = Data(buffer[..<newline]); buffer.removeSubrange(...newline)
                    guard let reply = try JSONSerialization.jsonObject(with:line) as? [String:Any],
                          reply["id"] as? Int == id else { continue }
                    guard let result = reply["result"] as? [String:Any] else {
                        throw RouteError(detail:"Codex declined the request. Your draft is still here.")
                    }
                    return result
                }
                let chunk = source.fileHandleForReading.availableData
                guard !chunk.isEmpty else { throw RouteError(detail:"No confirmation from Codex. Check the conversation before retrying.") }
                buffer.append(chunk)
            }
        }
        try send(["id":1,"method":"initialize","params":[
            "clientInfo":["name":"aside","title":"Aside","version":"0.1"],
            "capabilities":["experimentalApi":true]]])
        _ = try response(1)
        try send(["method":"initialized"])
        try send(request)
        return try response(2)
    }
}
