import Foundation
import Combine
import CoreGraphics

struct CanvasItem: Codable, Identifiable {
    enum Kind: String, Codable { case note, ink, picture, file, link }
    var id = UUID()
    var kind: Kind
    var frame: CGRect
    var text = ""
    var points = [CGPoint]()
    var bitmap: Data?
    var color = 0

    func intersects(_ box:CGRect) -> Bool {
        guard frame.intersects(box) else { return false }
        guard kind == .ink else { return true }
        let region = box.offsetBy(dx:-frame.minX,dy:-frame.minY).insetBy(dx:-1.5,dy:-1.5)
        // Empty space inside a curved line's bounding box must not select it.
        for (a,b) in zip(points,points.dropFirst()) {
            var lo:CGFloat = 0, hi:CGFloat = 1
            for (p,d,minEdge,maxEdge) in [(a.x,b.x-a.x,region.minX,region.maxX),(a.y,b.y-a.y,region.minY,region.maxY)] {
                if d == 0 {
                    if p < minEdge || p > maxEdge { hi = -1 }
                } else {
                    let t = (minEdge-p)/d, u = (maxEdge-p)/d
                    lo = max(lo,min(t,u))
                    hi = min(hi,max(t,u))
                }
            }
            if lo <= hi { return true }
        }
        return false
    }

    func hit(_ p: CGPoint, padding: CGFloat) -> Bool {
        guard frame.insetBy(dx:-padding,dy:-padding).contains(p) else { return false }
        guard kind == .ink else { return true }
        let x = p.x-frame.minX, y = p.y-frame.minY
        guard var a = points.first else { return false }
        for b in points {
            let dx = b.x-a.x, dy = b.y-a.y
            let dot = (x-a.x)*dx + (y-a.y)*dy
            let t = min(1,max(0,dot/max(dx*dx+dy*dy,0.0001)))
            if hypot(x-a.x-t*dx,y-a.y-t*dy) <= padding+2 { return true }
            a = b
        }
        return false
    }
}

struct CanvasSheet: Codable {
    var items = [CanvasItem]()
    var origin = CGPoint.zero
    var scale: CGFloat = 1
}

struct CanvasBook: Codable {
    var sheets = [CanvasSheet()]
    var page = 0
    var sheet: CanvasSheet {
        get { sheets[page] }
        set { sheets[page] = newValue }
    }
}

// One atomic local archive. Images travel with the sheet, file references never read file contents.
final class CanvasStore {
    let url: URL
    private let queue = DispatchQueue(label:"local.aside.canvas.save",qos:.utility)
    // Access only on queue. A synchronous close may race a completed write
    // whose callback is still waiting for the main thread.
    private var written: UUID?
    init(url:URL) { self.url = url }
    func read() throws -> CanvasBook {
        guard FileManager.default.fileExists(atPath:url.path) else { return CanvasBook() }
        let book = try PropertyListDecoder().decode(CanvasBook.self,from:Data(contentsOf:url,options:.mappedIfSafe))
        guard book.sheets.indices.contains(book.page), book.sheets.allSatisfy({ sheet in
            (0.1...6).contains(sheet.scale) && sheet.origin.x.isFinite && sheet.origin.y.isFinite &&
            sheet.items.allSatisfy { item in
                (0..<4).contains(item.color) && item.frame.minX.isFinite && item.frame.maxX.isFinite &&
                item.frame.minY.isFinite && item.frame.maxY.isFinite &&
                item.points.allSatisfy { $0.x.isFinite && $0.y.isFinite }
            }
        }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return book
    }
    private func write(_ book:CanvasBook, revision:UUID) throws {
        guard written != revision else { return }
        try FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true,
                                                attributes:[.posixPermissions:0o700])
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try encoder.encode(book).write(to:url,options:.atomic)
        written = revision
    }
    func save(_ book:CanvasBook, revision:UUID, completion:@escaping (Error?) -> Void) {
        queue.async {
            let result = Result { try self.write(book,revision:revision) }
            DispatchQueue.main.async {
                if case .failure(let error) = result { completion(error) } else { completion(nil) }
            }
        }
    }
    func flush(_ book:CanvasBook, revision:UUID) throws { try queue.sync { try write(book,revision:revision) } }
}

@MainActor final class CanvasSession: ObservableObject {
    @Published var color = 0
    @Published var erasing = false
    @Published var transparent = false
    @Published var selection = Set<UUID>()
    @Published var message = ""
    @Published private(set) var version = 0
    private(set) var book:CanvasBook
    var sheet:CanvasSheet { book.sheet }
    // Keep navigation transient. The archive's existing page field is the resume point.
    private var lastEdit:Int
    private var snapshot:CanvasBook {
        var copy = book
        copy.page = lastEdit
        return copy
    }
    func resumeLastEdit() {
        if book.page != lastEdit { switchSheet(lastEdit) }
    }
    private let store:CanvasStore
    private var saves:DispatchWorkItem?
    private var dirty: UUID?
    private var writing = false
    private var past = [Int:[[CanvasItem]]]()
    private var future = [Int:[[CanvasItem]]]()
    var canUndo:Bool { !(past[book.page]?.isEmpty ?? true) }
    var canRedo:Bool { !(future[book.page]?.isEmpty ?? true) }
    var redraw: () -> Void = {}
    init(store:CanvasStore) throws {
        self.store = store
        let saved = try store.read()
        book = saved
        lastEdit = saved.page
    }
    func checkpoint(_ before:[CanvasItem]? = nil) {
        let i = book.page
        past[i,default:[]].append(before ?? sheet.items)
        if past[i]!.count > 60 { past[i]!.removeFirst() }
        future[i] = nil
    }
    func undo(redo:Bool = false) {
        let i = book.page
        if redo {
            guard let items = future[i]?.popLast() else { return }
            past[i,default:[]].append(sheet.items)
            book.sheets[i].items = items
        } else {
            guard let items = past[i]?.popLast() else { return }
            future[i,default:[]].append(sheet.items)
            book.sheets[i].items = items
        }
        selection.removeAll()
        lastEdit = i
        changed()
    }
    func switchSheet(_ page:Int) {
        guard book.sheets.indices.contains(page), book.page != page else { return }
        book.page = page
        selection.removeAll()
        version += 1
        redraw()
    }
    func addSheet() {
        book.sheets.append(CanvasSheet())
        book.page = book.sheets.count-1
        selection.removeAll()
        changed()
    }
    func changeItems(record:Bool = true,_ edit:(inout [CanvasItem]) -> Void) {
        if record { checkpoint() }
        edit(&book.sheets[book.page].items)
        lastEdit = book.page
        changed()
    }
    func pan(_ dx:CGFloat,_ dy:CGFloat) {
        guard dx != 0 || dy != 0 else { return }
        guard (sheet.origin.x+dx).isFinite, (sheet.origin.y+dy).isFinite else { return }
        book.sheets[book.page].origin.x += dx
        book.sheets[book.page].origin.y += dy
        changed()
    }
    func zoom(_ factor:CGFloat,around p:CGPoint) {
        let old = sheet
        let scale = min(6,max(0.1,old.scale*factor))
        guard scale != old.scale, p.x.isFinite, p.y.isFinite else { return }
        book.sheets[book.page].scale = scale
        book.sheets[book.page].origin = CGPoint(x:p.x-(p.x-old.origin.x)*scale/old.scale,
                                               y:p.y-(p.y-old.origin.y)*scale/old.scale)
        changed()
    }
    private func changed() {
        version += 1
        dirty = UUID()
        redraw()
        saves?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.saves = nil
            self?.saveLatest()
        }
        saves = work
        DispatchQueue.main.asyncAfter(deadline:.now()+0.45,execute:work)
    }

    // Only one snapshot in flight. If another debounce elapsed while writing,
    // take the newest snapshot on completion, skipping intermediate copies.
    private func saveLatest() {
        guard !writing, let revision = dirty else { return }
        writing = true
        store.save(snapshot,revision:revision) { [weak self] error in
            guard let self else { return }
            self.writing = false
            if self.dirty == revision {
                if let error { self.message = error.localizedDescription }
                else { self.dirty = nil }
            } else if self.saves == nil { self.saveLatest() }
        }
    }
    func flush() throws {
        saves?.cancel()
        saves = nil
        guard let revision = dirty else { return }
        try store.flush(snapshot,revision:revision)
        dirty = nil
    }
}
