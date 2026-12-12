import SwiftUI

struct UsageRow: View {
    let name: String
    let icon: NSImage?
    let windows: [UsageWindow]
    @State private var details = false
    var body: some View {
        TimelineView(.periodic(from:.now,by:60)) { timeline in
            let now = timeline.date
            let sample = UsageWindow.overview(windows,now:now)
            Button { details.toggle() } label: {
                VStack(alignment:.leading,spacing:5) {
                    HStack(spacing:7) {
                        if let icon { Image(nsImage:icon).resizable().frame(width:22,height:22) }
                        Text(name).font(.body.weight(.medium)); Spacer()
                        if let sample { Text("\(sample.remaining)%").monospacedDigit().font(.body.weight(.semibold)) }
                    }
                    if let sample {
                        ProgressView(value:Double(sample.remaining),total:100).controlSize(.small)
                        Text((sample.isLastKnown(at:now) ? "Last known · " : "") + sample.period.capitalized + " · " + sample.resetCaption(now:now))
                            .font(.caption).foregroundStyle(.secondary)
                    } else { Text("No account usage report").font(.caption).foregroundStyle(.secondary) }
                }.contentShape(Rectangle())
            }
            .help(sample.map { "Reset: " + $0.exactReset } ?? "No reset time available")
            .popover(isPresented:$details) {
                BudgetDetails(name:name,windows:windows).padding(16)
            }
        }
    }
}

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
