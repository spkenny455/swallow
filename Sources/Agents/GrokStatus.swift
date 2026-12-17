import Foundation

struct GrokStatus {
    var usage: [UsageWindow] = []
    var chats: [AttentionItem] = []
    var destinations: [AttentionItem] = []

    // Grok stores small JSON slices under base32-encoded names. Read just
    // the active account's roster and usage cache; conversation blobs are unnecessary.
    static func read(home: URL, usageOnly:Bool = false) -> Self {
        let directory = home.appendingPathComponent("Library/Application Support/Grok Bot/sand-client-persistence")
        func value(_ key: String) -> Any? {
            let alphabet = Array("abcdefghijklmnopqrstuvwxyz234567".utf8)
            var buffer = 0, bits = 0, name: [UInt8] = []
            for byte in key.utf8 {
                buffer = ((buffer << 8) | Int(byte)) & 65535
                bits += 8
                while bits >= 5 { bits -= 5; name.append(alphabet[(buffer >> bits) & 31]) }
            }
            if bits > 0 { name.append(alphabet[(buffer << (5-bits)) & 31]) }
            let url = directory.appendingPathComponent(String(decoding:name,as:UTF8.self)+".blob")
            guard let data = try? PrivateInput.read(url,limit:8 * 1024 * 1024), let row = try? JSONSerialization.jsonObject(with:data) as? [String:Any] else { return nil }
            return row["value"]
        }
        var result = Self()
        guard let slot = value("sand.client.slice.client-meta.account-slot") as? String,
              let account = slot.addingPercentEncoding(withAllowedCharacters:.alphanumerics.union(CharacterSet(charactersIn:"-._~!~*'()"))) else { return result }
        let prefix = "sand.client.slice.account." + account
        if let cache = value(prefix + ".weekly-usage.cache") as? [String:Any],
           let reading = cache["reading"] as? [String:Any], let usage = reading["usage"] as? [String:Any],
           let used = usage["percentUsed"] as? Double, (0...100).contains(used),
           usage["hasNonZeroIncludedLimit"] as? Bool == true,
           let stamp = reading["readAtMs"] as? Double {
            result.usage = [UsageWindow(period:"weekly",remaining:Int((100-used).rounded()),reported:Date(timeIntervalSince1970:stamp/1000),resets:(usage["nextResetMs"] as? Double).map { Date(timeIntervalSince1970:$0/1000) })]
        }
        if usageOnly { return result }
        if let roster = value(prefix + ".roster.last-roster") as? [String:Any], let rows = roster["rows"] as? [[String:Any]] {
            result.chats = chats(from:rows)
            result.destinations = chats(from:rows, includeRead:true)
        }
        return result
    }

    static func chats(from rows:[[String:Any]], includeRead:Bool = false) -> [AttentionItem] {
        rows.compactMap { row in
            guard row["isHiddenFromSidebar"] as? Bool != true, row["isRemovedFromSidebar"] as? Bool != true,
                  let id = row["id"] as? String, let updated = row["lastActivityAt"] as? Double else { return nil }
            let waiting = row["awaitingUserResponse"] as? [String:Any]
            let unread = row["hasUnread"] as? Bool == true || (row["unreadCount"] as? Int ?? 0) > 0
                || (row["unreadThreadCount"] as? Int ?? 0) > 0
            guard includeRead || waiting != nil || unread else { return nil }
            let name = (row["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? row["name"] as? String ?? "Grok conversation"
            return AttentionItem(id:"grok-"+id,name:name,status:waiting == nil ? "Unread reply" : "Needs input",
                                 activity:(waiting?["since"] as? Double ?? updated)/1000,request:waiting?["reasonCopy"] as? String,
                                 allowsBanner:row["notificationsEnabled"] as? Bool != false)
        }
    }
}
