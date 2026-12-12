import Foundation

struct Turn: Identifiable {
    let id = UUID()
    let role: String
    let content: String
}

enum LocalCommand: Equatable {
    case apps, displays, agents, limits, help, switchTo(String), unknown

    static func parse(_ raw: String, aliases: String) -> Self {
        func normalize(_ input: String) -> String {
            input.lowercased().split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
                .trimmingCharacters(in: CharacterSet(charactersIn: "/?"))
        }
        var input = normalize(raw)
        for line in aliases.split(separator: "\n") {
            let pair = line.split(separator: "=", maxSplits: 1).map { normalize(String($0)) }
            if pair.count == 2, !pair[0].isEmpty, pair[0] == input { input = pair[1]; break }
        }
        switch input {
        case "apps", "list apps", "show apps": return .apps
        case "displays", "screens", "list displays": return .displays
        case "agents", "list agents": return .agents
        case "limits", "usage", "show limits": return .limits
        case "help", "commands": return .help
        default:
            for prefix in ["switch to ", "switch ", "open "] where input.hasPrefix(prefix) {
                return .switchTo(String(input.dropFirst(prefix.count)))
            }
            return .unknown
        }
    }
}
