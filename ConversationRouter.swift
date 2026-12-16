import AppKit
import SQLite3
import Darwin

struct ConversationDestination: Identifiable {
    let chat: AttentionItem
    var folder: String = ""
    var id: String { chat.id }
    var provider: String { chat.agent.name }
    var title: String { chat.name }
    var queues: Bool { UUID(uuidString:id) != nil }
    var action: String { queues ? "Queue in Codex" : chat.claudeRecord != nil ? "Send to Claude" : "Copy message & open" }

    var clipboardNotice: String? {
        if queues { return nil }
        if chat.claudeRecord != nil { return "Swallow uses your clipboard briefly to deliver attachments and text." }
        return "Text stays on your clipboard for pasting. Open an attachment to copy its image."
    }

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
        let allowed = captures.filter { !$0.protected }
        return input + allowed.enumerated().map { index,capture in
            if let fileName = capture.fileName {
                return "\n\n— File: " + fileName + " —" + (capture.fileText.map { "\n" + $0 } ?? "")
            }
            let label = allowed.count == 1 ? "Captured selection" : "Selection " + String(index+1)
            var details = capture.selectionText.map { [$0] } ?? []
            if capture.includeDetails {
                details.append("App: " + capture.app)
                if !capture.windowTitle.isEmpty { details.append("Window: " + capture.windowTitle) }
                details.append("Element: " + capture.role)
                details += capture.fields.filter { $0.0 != "Selected text" && $0.0 != "Clicked text" }
                    .map { $0.0 + ": " + $0.1 }
            }
            return "\n\n— " + label + " —" + (details.isEmpty ? "" : "\n" + details.joined(separator:"\n"))
        }.joined()
    }

    static func validate(_ input:String, _ captures:[SelectionAttachment]) throws {
        guard !captures.contains(where:\.protected) else { throw RouteError(detail:"Protected selections can’t be sent.") }
        guard !captures.contains(where: {
            $0.fileName == nil && $0.selectionText == nil && $0.outgoingImage == nil && !$0.includeDetails
        }) else { throw RouteError(detail:"Open the attachment to review extra context, or select a smaller area.") }
        guard input.utf8.count <= AttachmentLimits.textBytes,
              captures.allSatisfy({ ($0.fileText?.utf8.count ?? 0) <= AttachmentLimits.textBytes }) else {
            throw RouteError(detail:"Text and individual text files are limited to 8 MiB.")
        }
        let bytes = captures.reduce(input.utf8.count) { count,capture in
            let fieldBytes = capture.fields.reduce(0) { $0 + $1.0.utf8.count + $1.1.utf8.count }
            return count + fieldBytes + (capture.fileText?.utf8.count ?? 0)
        }
        guard bytes <= AttachmentLimits.messageBytes else { throw messageTooLarge }
    }

    static var messageTooLarge: RouteError { RouteError(detail:"This message exceeds the 64 MiB limit.") }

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
        try validate(input,captures)
        let text = message(input,captures)
        var estimatedBytes = text.utf8.count
        var items: [[String:Any]] = [["type":"text","text":text,"text_elements":[]]]
        for image in captures.compactMap(\.outgoingImage) {
            let png = try AttachmentLimits.png(image)
            estimatedBytes += 4 * ((png.count + 2) / 3)
            guard estimatedBytes <= AttachmentLimits.messageBytes else { throw messageTooLarge }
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

    private static var ioFailure: RouteError {
        RouteError(detail:"No confirmation from Codex. Check the conversation before retrying.")
    }

    private static func request(_ request:[String:Any], executable:URL) throws -> [String:Any] {
        let process = Process(), sink = Pipe(), source = Pipe()
        let resolved = executable.resolvingSymlinksInPath()
        #if SWALLOW_SECURITY_TESTS
        let fixture = resolved.lastPathComponent == "sink.py" && ["Tests/evidence/sink.py","Tests/evidence/closed/sink.py"].contains { resolved.path == URL(fileURLWithPath:FileManager.default.currentDirectoryPath).appendingPathComponent($0).resolvingSymlinksInPath().path }
        #else
        let fixture = false
        #endif
        guard fixture || TrustedProviders.valid(resolved,id:"codex") else {
            throw RouteError(detail:"Couldn’t verify the Codex helper. Nothing was sent.")
        }
        process.executableURL = resolved
        process.arguments = ["app-server","--stdio"]
        process.standardInput = sink; process.standardOutput = source; process.standardError = FileHandle.nullDevice
        try process.run()
        let input = sink.fileHandleForWriting
        let output = source.fileHandleForReading
        defer {
            try? input.close()
            try? output.close()
            if process.isRunning { process.terminate() }
        }
        let deadline = ProcessInfo.processInfo.systemUptime + 20
        let inFD = input.fileDescriptor, outFD = output.fileDescriptor
        guard fcntl(inFD,F_SETFL,O_NONBLOCK) != -1,
              fcntl(outFD,F_SETFL,O_NONBLOCK) != -1,
              fcntl(inFD,F_SETNOSIGPIPE,1) != -1 else { throw ioFailure }

        func wait(_ fd:Int32,_ events:Int16) throws {
            while true {
                let remaining = deadline - ProcessInfo.processInfo.systemUptime
                guard remaining > 0 else { throw ioFailure }
                var item = pollfd(fd:fd,events:events,revents:0)
                let result = poll(&item,1,Int32(ceil(remaining * 1000)))
                if result > 0 { return }
                if result == 0 || errno != EINTR { throw ioFailure }
            }
        }
        var buffer = Data()
        var received = 0
        func send(_ object:[String:Any]) throws {
            var data = try JSONSerialization.data(withJSONObject:object,options:[.withoutEscapingSlashes])
            guard data.count < AttachmentLimits.messageBytes else { throw messageTooLarge }
            data.append(10)
            try data.withUnsafeBytes { bytes in
                var offset = 0
                while offset < bytes.count {
                    try wait(inFD,Int16(POLLOUT))
                    let n = Darwin.write(inFD,bytes.baseAddress!.advanced(by:offset),bytes.count-offset)
                    if n > 0 { offset += n }
                    else if n == 0 || (errno != EAGAIN && errno != EINTR) { throw ioFailure }
                }
            }
        }
        var chunk = [UInt8](repeating:0,count:64 * 1024)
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
                try wait(outFD,Int16(POLLIN))
                let count = Darwin.read(outFD,&chunk,chunk.count)
                if count < 0 && (errno == EAGAIN || errno == EINTR) { continue }
                guard count > 0 else { throw ioFailure }
                received += count
                guard received <= AttachmentLimits.messageBytes else {
                    throw RouteError(detail:"Codex’s confirmation exceeds the response limit. Check the conversation before retrying.")
                }
                buffer.append(contentsOf:chunk.prefix(count))
            }
        }
        try send(["id":1,"method":"initialize","params":[
            "clientInfo":["name":"swallow","title":"Swallow","version":"0.1"],
            "capabilities":["experimentalApi":true]]])
        _ = try response(1)
        try send(["method":"initialized"])
        try send(request)
        return try response(2)
    }
}
