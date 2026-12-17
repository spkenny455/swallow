import Foundation

struct ClaudeStatus {
    var chats: [AttentionItem] = []
    var destinations: [AttentionItem] = []
    static func read(home: URL, forRouting: Bool = false) -> Self {
        let base = home.appendingPathComponent("Library/Application Support/Claude")
        var result = Self()
        let fm = FileManager.default
        func children(_ dir: URL) -> [URL] {
            (try? fm.contentsOfDirectory(at:dir,includingPropertiesForKeys:[.contentModificationDateKey],options:.skipsHiddenFiles)) ?? []
        }
        let sessions = base.appendingPathComponent("claude-code-sessions")
        let files = children(sessions).flatMap(children).flatMap(children)
            .compactMap { PrivateInput.containedFile($0,in:sessions,type:"json") }
            .filter { $0.lastPathComponent.hasPrefix("local_") && $0.pathExtension == "json" }
            .map { url in
                (url, (try? url.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate) ?? .distantPast)
            }.sorted { $0.1 > $1.1 }
        for (file,_) in files.prefix(forRouting ? files.count : 64) {
            autoreleasepool {
                guard let data = try? PrivateInput.read(file,limit:8 * 1024 * 1024), let row = try? JSONSerialization.jsonObject(with:data) as? [String:Any],
                      row["isArchived"] as? Bool != true, let name = row["title"] as? String,
                      let id = row["sessionId"] as? String, id.hasPrefix("local_"), UUID(uuidString:String(id.dropFirst(6))) != nil else { return }
                if forRouting {
                    result.destinations.append(.init(id:id,name:name,status:"",activity:(row["lastActivityAt"] as? Double ?? 0)/1000,claudeRecord:file))
                    return
                }
                if row["interruptedAwaitingPerson"] as? Bool == true {
                    result.chats.append(.init(id:id,name:name,status:"Needs input",activity:(row["lastActivityAt"] as? Double ?? 0)/1000,request:row["interruptedAtPermissionsCard"] as? Bool == true ? "Review permissions" : nil))
                } else if let last = row["lastTurnEdgeAt"] as? Double, let focus = row["lastFocusedAt"] as? Double,
                          last > focus, last >= (row["latestUserFrameAt"] as? Double ?? 0),
                          row["lastAssistantUuid"] as? String != nil, (row["completedTurns"] as? Int ?? 0) > 0 {
                    result.chats.append(.init(id:id,name:name,status:"Replied since last focus",activity:last/1000))
                }
            }
        }
        return result
    }
}
