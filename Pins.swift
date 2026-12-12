import AppKit
import ApplicationServices

struct Pin: Codable, Equatable {
    let bundle: String
    let appName: String
    var title: String?
    var document: String?
    var preferredSlot: Int? = nil
    var overflowIndex: Int? = nil
    var companionKey: Int? = nil
    var companionOnly: Bool? = nil
    var appPath: String? = nil
    var label: String { title.flatMap { $0.isEmpty ? nil : $0 } ?? appName }
}

extension State {
    static let slotOrder = [1,2,3,4,5,6,7,8,9,0]

    typealias WindowRow = (slot:Int?, entry:Entry, pinKey:Int?)

    // A pin keeps its place in the same ordering while its app or window is closed.
    private var pinOrder: [Int] {
        Self.slotOrder.filter { pins[$0] != nil } + pins.keys.filter { $0 >= 10 }.sorted()
    }

    // Reserve all live identities before attempting saved matches or app-level handoffs.
    private func resolvedPins() -> [Int:Entry] {
        let keys = pinOrder.filter { pins[$0]?.bundle != Bundle.main.bundleIdentifier }
        var available = Dictionary(grouping:windows.filter { $0.pin != nil },by:{ $0.pin!.bundle })
        var resolved: [Int:Entry] = [:]
        func claim(_ keys:[Int], choose:(Int,Pin,[Entry]) -> Entry?) {
            for key in keys where resolved[key] == nil {
                guard let pin = pins[key], let candidates = available[pin.bundle],
                      let entry = choose(key,pin,candidates) else { continue }
                resolved[key] = entry
                available[pin.bundle]?.removeAll { $0.id == entry.id }
            }
        }
        claim(keys) { key,_,candidates in
            guard let element = livePins[key] else { return nil }
            return candidates.first { $0.element.map { CFEqual($0,element) } == true }
        }
        claim(keys) { _,pin,candidates in
            guard let document = pin.document, !document.isEmpty else { return nil }
            let matches = candidates.filter { $0.pin?.document == document }
            return matches.count == 1 ? matches.first : nil
        }
        claim(keys) { _,pin,candidates in
            guard let title = pin.title, !title.isEmpty else { return nil }
            let matches = candidates.filter { $0.pin?.title == title }
            return matches.count == 1 ? matches.first : nil
        }
        // A window created by clicking a sleeping pin should fill that slot first.
        let now = Date()
        claim(keys.filter { reopeningPins[$0].map { $0 > now } == true }) { _,_,candidates in candidates.first }
        claim(keys) { _,_,candidates in candidates.first }
        return resolved
    }

    var numbered: [WindowRow] {
        var occupied: [Int:WindowRow] = [:]
        var pending: [WindowRow] = []
        var overflow: [(index:Int,row:WindowRow)] = []
        let resolved = resolvedPins()
        let taken = Set(resolved.compactMap { pins[$0.key]?.companionOnly == true ? nil : $0.value.id })
        for key in pinOrder {
            guard let pin = pins[key], pin.companionOnly != true, pin.bundle != Bundle.main.bundleIdentifier else { continue }
            let row: Entry
            if let partner = pin.companionKey, let other = pins[partner] {
                let left = resolved[key], right = resolved[partner]
                let title = (left?.name ?? pin.label) + "  |  " + (right?.name ?? other.label)
                row = Entry(id:left?.id ?? "pin-\(key)",name:title,detail:"Saved window pair",symbol:"rectangle.split.2x1",
                            icon:left?.icon,pin:pin,element:left?.element,
                            pairLabels:[(left?.name ?? pin.label,left?.icon),(right?.name ?? other.label,right?.icon)]) { [weak self] in self?.openPin(key) }
            } else if let live = resolved[key] {
                row = live
            } else {
                row = Entry(id:"pin-\(key)",name:pin.label,detail:"Closed · Open " + pin.appName,symbol:"moon.zzz",
                            pin:pin) { [weak self] in self?.openPin(key) }
            }
            if let slot = pin.preferredSlot, Self.slotOrder.contains(slot), occupied[slot] == nil {
                occupied[slot] = (slot,row,key)
            } else if let index = pin.overflowIndex, index >= Self.slotOrder.count {
                overflow.append((index,(nil,row,key)))
            } else {
                pending.append((nil,row,key))
            }
        }
        pending += windows.filter { !taken.contains($0.id) }.map { (nil,$0,nil) }
        for item in overflow.sorted(by:{ $0.index < $1.index }) {
            pending.insert(item.row,at:min(pending.count,item.index-occupied.count))
        }
        var rest = pending[...]
        for slot in Self.slotOrder where occupied[slot] == nil {
            if let next = rest.popFirst() { occupied[slot] = (slot,next.entry,next.pinKey) }
        }
        return Self.slotOrder.compactMap { occupied[$0] } + rest
    }

    func moveWindow(_ id:String, before nextID:String?) {
        var order = numbered
        guard id != nextID, let from = order.firstIndex(where:{ $0.entry.id == id }) else { return }
        let moved = order.remove(at:from)
        let to: Int
        if let nextID {
            guard let index = order.firstIndex(where:{ $0.entry.id == nextID }) else { return }
            to = index
        } else { to = order.count }
        guard to != from else { return }
        order.insert(moved,at:to)

        var revised = pins
        for (index,row) in order.enumerated() {
            guard let key = row.pinKey else { continue }
            revised[key]?.preferredSlot = Self.slotOrder.indices.contains(index) ? Self.slotOrder[index] : nil
            revised[key]?.overflowIndex = index >= Self.slotOrder.count ? index : nil
        }
        let live = Dictionary(uniqueKeysWithValues:windows.map { ($0.id,$0) })
        windows = order.compactMap { live[$0.entry.id] }
        if pins != revised { pins = revised }
    }

    func open(_ entry: Entry) {
        entry.run()
        guard entry.pairLabels == nil, let window = entry.element,
              let frame = splitFrames[window], frame.restore(window) else { return }
        splitFrames.removeValue(forKey:window)
    }

    func openNumber(_ slot: Int) {
        if let row = numbered.first(where:{ $0.slot == slot }) { open(row.entry) }
    }

    func refreshPinIdentities() {
        let matches = resolvedPins()
        let now = Date()
        reopeningPins = reopeningPins.filter { $0.value > now && matches[$0.key] == nil && pins[$0.key] != nil }
        livePins = matches.compactMapValues(\.element)
        for (key,entry) in matches {
            guard var pin = pins[key], let current = entry.pin,
                  pin.title != current.title || pin.document != current.document else { continue }
            pin.title = current.title
            pin.document = current.document
            pins[key] = pin
        }
    }

    private func applySplit(_ left:Entry,_ right:Entry,leftAlreadyRaised:Bool = false) -> Bool {
        guard let a = left.element, let b = right.element, let frames = WindowSplit.apply(left,right) else { return false }
        splitFrames[a] = frames.left.preservingOriginal(from:splitFrames[a])
        splitFrames[b] = frames.right.preservingOriginal(from:splitFrames[b])
        if !leftAlreadyRaised { left.run() }
        right.run()
        return true
    }

    func tile(_ left:Entry,_ right:Entry,leftAlreadyRaised:Bool = false) {
        if !applySplit(left,right,leftAlreadyRaised:leftAlreadyRaised) {
            reveal()
            notice = "These windows couldn’t fit side by side. Both must support resizing outside full screen."
        }
    }

    /// The target owns the shortcut. A companion without its own pin stays an ordinary window row.
    func savePair(targetID:String,sourceID:String) {
        let listing = numbered
        guard targetID != sourceID,
              let targetRow = listing.first(where:{ $0.entry.id == targetID }),
              let sourceRow = listing.first(where:{ $0.entry.id == sourceID }),
              let left = windows.first(where:{ $0.id == targetID }), var primary = left.pin,
              let right = windows.first(where:{ $0.id == sourceID }), var companion = right.pin,
              targetRow.pinKey.flatMap({ pins[$0]?.companionKey }) == nil,
              sourceRow.pinKey.flatMap({ pins[$0]?.companionKey }) == nil else { return }
        guard applySplit(left,right) else {
            reveal()
            notice = "Both windows must support half-screen sizing to save a pair."
            return
        }
        let resolved = resolvedPins()
        let next = max(9,pins.keys.max() ?? 9)+1
        let owner = resolved.first(where:{ $0.value.id == targetID })?.key ?? next
        let member = resolved.first(where:{ $0.value.id == sourceID })?.key ?? (owner == next ? next+1 : next)
        var revised = pins
        if let existing = pins[owner] { primary = existing }
        primary.companionOnly = nil
        primary.companionKey = member
        primary.preferredSlot = targetRow.slot
        primary.overflowIndex = targetRow.slot == nil ? listing.firstIndex(where:{ $0.entry.id == targetID }) : nil
        if revised[member] == nil { companion.companionOnly = true; revised[member] = companion }
        revised[owner] = primary
        livePins[owner] = left.element
        livePins[member] = right.element
        pins = revised
    }

    func separatePair(_ key:Int) {
        guard let member = pins[key]?.companionKey else { return }
        var revised = pins
        revised[key]?.companionKey = nil
        if revised[member]?.companionOnly == true && !revised.values.contains(where:{ $0.companionKey == member }) {
            revised.removeValue(forKey:member)
            livePins.removeValue(forKey:member)
        }
        pins = revised
    }

    func unpin(_ key: Int) {
        separatePair(key)
        if pins.values.contains(where:{ $0.companionKey == key }) {
            pins[key]?.companionOnly = true
            pins[key]?.preferredSlot = nil
            pins[key]?.overflowIndex = nil
            return
        }
        reopeningPins.removeValue(forKey:key)
        pins.removeValue(forKey:key)
        livePins.removeValue(forKey:key)
    }

    func assign(_ entry: Entry, slot: Int? = nil) {
        guard var pin = entry.pin, let element = entry.element else { return }
        let rows = numbered
        if let slot, let replaced = rows.first(where:{ $0.slot == slot && $0.entry.id != entry.id })?.pinKey {
            unpin(replaced)
        }
        if let slot {
            for key in pinOrder where pins[key]?.preferredSlot == slot {
                pins[key]?.preferredSlot = nil
            }
        }
        // Append in pin order, including for stores created by previous builds.
        let key = resolvedPins().first(where:{ $0.value.id == entry.id })?.key ?? (max(9,pins.keys.max() ?? 9) + 1)
        pin.preferredSlot = slot
        pin.companionKey = pins[key]?.companionKey
        livePins[key] = element
        pins[key] = pin
        notice = "Pinned " + pin.label
    }

    func openPin(_ slot: Int) {
        pairRecall?.cancel()
        guard let member = pins[slot]?.companionKey else { openSinglePin(slot); return }
        let matches = resolvedPins()
        if let left = matches[slot], let right = matches[member] { tile(left,right); return }
        for key in [slot,member] where matches[key] == nil { openSinglePin(key) }
        pairRecall = Task {
            for _ in 0..<48 {
                try? await Task.sleep(nanoseconds:250_000_000)
                guard !Task.isCancelled, pins[slot]?.companionKey == member else { return }
                let current = resolvedPins()
                if let left = current[slot], let right = current[member] { tile(left,right); return }
            }
            reveal()
            notice = "Open both windows to recall this pair."
        }
    }

    private func openSinglePin(_ slot:Int) {
        guard let pin = pins[slot] else { notice = "This pin was removed."; return }
        if let live = resolvedPins()[slot] { open(live); return }
        guard reopeningPins[slot].map({ $0 > Date() }) != true else { return }
        let workspace = NSWorkspace.shared
        let savedURL = pin.appPath.map { URL(fileURLWithPath:$0) }.flatMap { url in
            Bundle(url:url)?.bundleIdentifier == pin.bundle ? url : nil
        }
        guard let appURL = savedURL ?? workspace.urlForApplication(withBundleIdentifier:pin.bundle) else {
            reveal(); notice = pin.appName + " is unavailable on this Mac."; return
        }
        let deadline = Date().addingTimeInterval(12)
        reopeningPins[slot] = deadline
        let file = pin.document.flatMap(URL.init(string:)).flatMap { url in
            url.isFileURL && FileManager.default.fileExists(atPath:url.path) ? url : nil
        }
        hide()
        let completed: @Sendable (NSRunningApplication?,Error?) -> Void = { [weak self] _,error in
            Task { @MainActor in
                guard let self else { return }
                if let error {
                    self.reopeningPins.removeValue(forKey:slot)
                    self.reveal()
                    self.notice = error.localizedDescription
                } else {
                    // Launch Services can finish before the reopened app publishes its windows.
                    self.refresh()
                    for delay: UInt64 in [250,500,1000,2000,4000] {
                        try? await Task.sleep(nanoseconds:delay * 1_000_000)
                        guard self.reopeningPins[slot] == deadline else { return }
                        if !self.scanningWindows { self.refresh() }
                    }
                }
            }
        }
        if let folderOrFile = file ?? (pin.bundle == "com.apple.finder" ? FileManager.default.homeDirectoryForCurrentUser : nil) {
            workspace.open([folderOrFile],withApplicationAt:appURL,configuration:.init(),completionHandler:completed)
        } else {
            workspace.openApplication(at:appURL,configuration:.init(),completionHandler:completed)
        }
    }
}
