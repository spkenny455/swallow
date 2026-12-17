import Foundation
import SQLite3

struct AttentionItem: Equatable {
    let id: String
    let name: String
    let status: String
    let activity: Double

    var request: String? = nil
    var allowsBanner = true
    var claudeRecord: URL?

    var agent: (name:String, bundle:String, url:URL?) {
        var link = URLComponents()
        let name: String, bundle: String
        if id.hasPrefix("local_") {
            name = "Claude"; bundle = "com.anthropic.claudefordesktop"
            link.scheme = "claude"; link.host = "code"; link.path = "/continue"
            link.queryItems = [URLQueryItem(name:"session",value:id)]
        } else if id.hasPrefix("grok-") || id.hasPrefix("cursor-") {
            let grok = id.hasPrefix("grok-")
            name = grok ? "Grok Bot" : "Cursor"
            bundle = grok ? "com.anysphere.sand" : "com.todesktop.230313mzl4w4u92"
            link.scheme = grok ? "grokbot" : "cursor"
            link.host = grok ? "app" : "anysphere.cursor-deeplink"
            link.path = grok ? "/v1/agent" : "/agent"
            link.queryItems = [URLQueryItem(name:"id",value:String(id.dropFirst(grok ? 5 : 7)))]
        } else {
            name = "Codex"; bundle = "com.openai.codex"
            guard UUID(uuidString:id) != nil else { return (name,bundle,nil) }
            link.scheme = "codex"; link.host = "threads"; link.path = "/" + id
        }
        return (name,bundle,link.url)
    }

    var requestLabel: String {
        guard status == "Needs input" else { return "New reply" }
        let prompt = request?.split(whereSeparator:{ $0.isWhitespace }).joined(separator:" ") ?? ""
        return prompt.isEmpty ? "Input requested" : prompt
    }

    var eventID: String { "\(status):\(activity)" }

    static func notifications(_ candidates: [Self], since start: Double, acknowledged: [String:String], keepOpenRequests:Bool = false) -> [Self] {
        let eligible = candidates.filter { item in
            if item.status == "Needs input" { return keepOpenRequests || acknowledged[item.id] != item.eventID }
            return item.activity >= start && acknowledged[item.id] != item.eventID
        }
        var seen = Set<String>()
        return eligible.sorted { a,b in
            if (a.status == "Needs input") != (b.status == "Needs input") { return a.status == "Needs input" }
            return a.activity == b.activity ? a.id < b.id : a.activity > b.activity
        }.filter { seen.insert($0.id).inserted }
    }

    // Internal approval reviews can have a null agent_path, just like a user's chats.
    static let codexConversationPredicate = """
        t.archived=0 AND t.agent_path IS NULL
        AND COALESCE(t.thread_source,'') <> 'guardian_review'
        AND CASE WHEN json_valid(t.source) THEN json_type(t.source,'$.subagent') IS NULL ELSE 1 END
        """

    static func read(root: URL) -> [Self]? {
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_URI
        guard sqlite3_open_v2(root.appendingPathComponent("state_5.sqlite").path, &handle, flags, nil) == SQLITE_OK else {
            sqlite3_close(handle); return nil
        }
        defer { sqlite3_close(handle) }
        var attach: OpaquePointer?
        guard sqlite3_prepare_v2(handle, "ATTACH DATABASE ? AS history", -1, &attach, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(attach) }
        let history = root.appendingPathComponent("thread_history_1.sqlite").absoluteString + "?mode=ro"
        sqlite3_bind_text(attach, 1, history, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        guard sqlite3_step(attach) == SQLITE_DONE else { return nil }

        let sql = """
        SELECT t.id, COALESCE(NULLIF(t.name,''),t.title), t.rollout_path, u.status, u.turn_id, COALESCE(u.completed_at,u.started_at)
        FROM threads t
        JOIN history.thread_turns u ON u.thread_id=t.id AND u.rollout_ordinal=(
          SELECT max(rollout_ordinal) FROM history.thread_turns WHERE thread_id=t.id)
        LEFT JOIN thread_read_receipts r ON r.thread_id=t.id
        WHERE \(codexConversationPredicate) AND
          (u.status='inProgress' OR (r.first_unread_turn IS NOT NULL AND
           r.last_published_turn=u.turn_id AND u.status='completed' AND u.final_agent_item_id IS NOT NULL))
        ORDER BY u.started_at DESC
        """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle,sql,-1,&statement,nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(statement) }
        func column(_ i: Int32) -> String { sqlite3_column_text(statement,i).map { String(cString: $0) } ?? "" }
        var pending: [Self] = [], replies: [Self] = []
        var step = sqlite3_step(statement)
        while step == SQLITE_ROW {
            let id = column(0), title = column(1)
            if UUID(uuidString: id) != nil {
                if column(3) == "inProgress" {
                    if let path = PrivateInput.containedFile(URL(fileURLWithPath:column(2)),in:root.appendingPathComponent("sessions"),type:"jsonl"),
                       let prompt = pendingQuestion(at:path,turn:column(4)) {
                        pending.append(Self(id:id,name:title,status:"Needs input",activity:sqlite3_column_double(statement,5),request:prompt))
                    }
                } else { replies.append(Self(id:id,name:title,status:"Unread reply",activity:sqlite3_column_double(statement,5))) }
            }
            step = sqlite3_step(statement)
        }
        return step == SQLITE_DONE ? pending + replies : nil
    }

    static func cursorChats(home: URL) -> [Self] {
        let path = home.appendingPathComponent("Library/Application Support/Cursor/User/globalStorage/state.vscdb")
        var handle: OpaquePointer?
        defer { sqlite3_close(handle) }
        guard sqlite3_open_v2(path.path,&handle,SQLITE_OPEN_READONLY,nil) == SQLITE_OK else { return [] }
        let sql = """
        SELECT composerId,value,lastUpdatedAt FROM composerHeaders
        WHERE COALESCE(isArchived,0)=0 AND COALESCE(isSubagent,0)=0 AND
          (json_extract(value,'$.hasUnreadMessages')=1 OR json_extract(value,'$.hasBlockingPendingActions')=1)
        ORDER BY lastUpdatedAt DESC
        """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle,sql,-1,&statement,nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(statement) }
        var result: [Self] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let raw = sqlite3_column_text(statement,1), let id = sqlite3_column_text(statement,0),
                  let row = try? JSONSerialization.jsonObject(with: Data(String(cString:raw).utf8)) as? [String:Any],
                  row["isDraft"] as? Bool != true else { continue }
            result.append(Self(id:"cursor-" + String(cString:id),name:row["name"] as? String ?? "Cursor chat",
                               status:row["hasBlockingPendingActions"] as? Bool == true ? "Needs input" : "Unread reply",activity:sqlite3_column_double(statement,2)/1000))
        }
        return result
    }

    static func pendingQuestion(at url:URL, turn:String) -> String? {
        guard let file = try? PrivateInput.openRegularFile(url) else { return nil }
        defer { try? file.close() }
        let end = (try? file.seekToEnd()) ?? 0
        try? file.seek(toOffset:end > 1_000_000 ? end - 1_000_000 : 0)
        guard let tail = try? file.read(upToCount:1_000_000) else { return nil }
        var completed = Set<String>(), answered = Set<String>()
        for line in tail.split(separator:10).reversed() {
            guard let event = try? JSONSerialization.jsonObject(with:line) as? [String:Any],
                  let p = event["payload"] as? [String:Any], let type = p["type"] as? String else { continue }
            if ["task_complete","turn_aborted","task_started"].contains(type) { return nil }
            if let other = p["turn_id"] as? String, other != turn { return nil }
            if type == "message", p["role"] as? String == "user", let parts = p["content"] as? [[String:Any]] {
                for part in parts {
                    guard let text = part["text"] as? String,
                          let start = text.range(of:"<send_user_message_question_reply>"),
                          let stop = text[start.upperBound...].range(of:"</send_user_message_question_reply>"),
                          let answers = try? JSONSerialization.jsonObject(with:Data(text[start.upperBound..<stop.lowerBound].utf8)) as? [[String:Any]] else { continue }
                    for answer in answers {
                        guard let key = answer["questionItemId"] as? String,
                              let fields = try? JSONSerialization.jsonObject(with:Data(key.utf8)) as? [Any],
                              fields.count == 3, let call = fields[1] as? String, let index = fields[2] as? Int else { continue }
                        answered.insert("\(call):\(index)")
                    }
                }
            }
            guard let call = p["call_id"] as? String else { continue }
            if type == "function_call_output" { completed.insert(call); continue }
            let name = (p["name"] as? String)?.components(separatedBy:".").last
            guard type == "function_call", name == "request_user_input_async" || (name == "request_user_input" && !completed.contains(call)) else { continue }
            let raw = p["arguments"] as? String ?? ""
            let args = try? JSONSerialization.jsonObject(with:Data(raw.utf8)) as? [String:Any]
            let questions = args?["questions"] as? [[String:Any]] ?? []
            if questions.isEmpty { continue }
            for (i,q) in questions.enumerated() where !answered.contains("\(call):\(i)") {
                return q["question"] as? String ?? q["title"] as? String ?? "Input requested"
            }
        }
        return nil
    }
}
