import SwiftUI

struct BudgetDetails: View {
    let name: String
    let windows: [UsageWindow]
    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            Text(name).font(.headline)
            if windows.isEmpty {
                Text("No local usage report").font(.callout).foregroundStyle(.secondary)
            } else {
                if let source = BudgetProvider(rawValue:name)?.reportSource {
                    Text(source).font(.caption).foregroundStyle(.secondary)
                }
                ForEach(Array(windows.enumerated()),id:\.offset) { _,w in
                    VStack(alignment:.leading,spacing:2) {
                        Text([w.scope,w.period.capitalized].compactMap{$0}.joined(separator:" · ") + " · \(w.remaining)% left").font(.callout.weight(.medium))
                        Text(w.exactReset).font(.caption)
                        if let time = w.reported { Text("Reported " + time.formatted()).font(.caption).foregroundStyle(.secondary) }
                    }
                }
            }
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
}

struct RailBudgetDetails: View {
    @ObservedObject var state: State
    let provider: BudgetProvider

    var body: some View {
        BudgetDetails(name:provider.rawValue,windows:state.usage[provider.rawValue] ?? [])
    }
}
