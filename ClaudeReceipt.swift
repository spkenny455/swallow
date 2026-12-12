import Foundation

// Retain only the unfinished JSONL record across reads. Claude can append
// several records at once or split a large attachment across many reads.
struct ClaudeReceipt {
    private var partial = Data()
    mutating func accept(_ chunk:Data,text:String,imageCount:Int) -> Bool {
        let previousCount = partial.count
        partial.append(chunk)
        if let newline = partial[previousCount...].lastIndex(of:10) {
            let start = partial.index(after:newline)
            if Self.accepted(partial[..<start],text:text,imageCount:imageCount) { return true }
            partial = Data(partial[start...])
        }
        // Some versions leave the final record without a newline.
        guard let last = partial.last(where:{ ![9,13,32].contains($0) }), last == 125 else { return false }
        return Self.accepted(partial,text:text,imageCount:imageCount)
    }

    private static func matchesPastedText(_ value:String,_ expected:String) -> Bool {
        if value == expected { return true }
        let wrapper = value.trimmingCharacters(in:.newlines)
        guard let newline = wrapper.firstIndex(of:"\n") else { return false }
        let opening = wrapper[..<newline]
        guard opening.hasPrefix("<pasted_content id=\""), opening.hasSuffix("\">") else { return false }
        let closing = "\n</" + opening.dropFirst()
        return wrapper.hasSuffix(closing) && wrapper.dropFirst(opening.count + 1).dropLast(closing.count) == expected
    }

    static func accepted(_ data:Data,text:String,imageCount:Int) -> Bool {
        for line in data.split(separator:10) {
            guard let row = try? JSONSerialization.jsonObject(with:line) as? [String:Any],
                  row["type"] as? String == "user", let msg = row["message"] as? [String:Any] else { continue }
            if let value = msg["content"] as? String, value == text && imageCount == 0 { return true }
            guard let parts = msg["content"] as? [[String:Any]] else { continue }
            let strings = parts.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
            if strings.contains(where:{ matchesPastedText($0,text) }), parts.filter({ $0["type"] as? String == "image" }).count == imageCount { return true }
        }
        return false
    }
}
