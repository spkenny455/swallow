import Foundation
import Combine
import CoreGraphics
import Darwin

// The archive keeps ordinary text for search and handoff. Only non-default
// formatting is extra, in UTF-16 ranges like the AppKit editor.
struct NoteRun: Codable, Equatable {
    var start:Int
    var length:Int
    var size:Int
    var bold:Bool
    var italic:Bool
    var underline:Bool
}

struct CanvasItem: Codable, Identifiable {
    enum Kind: String, Codable { case note, ink, picture, file, link }
    var diagram:DiagramTag?
    var id = UUID()
    var kind: Kind
    var frame: CGRect
    var text = ""
    var styles:[NoteRun]?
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
    var name: String?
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
    private let queue = DispatchQueue(label:"local.swallow.canvas.save",qos:.utility)
    // Access only on queue. A synchronous close may race a completed write
    // whose callback is still waiting for the main thread.
    private var written: UUID?
    init(url:URL) { self.url = url }
    private static let archiveLimit = 256 * 1024 * 1024

    private func openDirectory(create:Bool) throws -> Int32? {
        let directory = url.deletingLastPathComponent()
        if create {
            try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true,
                                                    attributes:[.posixPermissions:0o700])
        }
        let fd = open(directory.path,O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 && errno == ENOENT && !create { return nil }
        guard fd >= 0 else { throw CocoaError(.fileReadNoPermission) }
        var info = stat()
        guard fstat(fd,&info) == 0, info.st_uid == geteuid(),
              (info.st_mode & 0o777) == 0o700 else {
            close(fd)
            throw CocoaError(.fileReadNoPermission)
        }
        return fd
    }

    private func existingArchive(_ directory:Int32) throws -> FileHandle? {
        let fd = openat(directory,url.lastPathComponent,O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 && errno == ENOENT { return nil }
        guard fd >= 0 else { throw CocoaError(.fileReadNoPermission) }
        var info = stat()
        guard fstat(fd,&info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_uid == geteuid(), info.st_nlink == 1,
              (info.st_mode & 0o777) == 0o600 || fchmod(fd,0o600) == 0 else {
            close(fd)
            throw CocoaError(.fileReadNoPermission)
        }
        return FileHandle(fileDescriptor:fd,closeOnDealloc:true)
    }

    func read() throws -> CanvasBook {
        guard let directory = try openDirectory(create:false) else { return CanvasBook() }
        defer { close(directory) }
        guard let file = try existingArchive(directory) else { return CanvasBook() }
        defer { try? file.close() }
        let data = try PrivateInput.read(file,limit:Self.archiveLimit)
        let book = try PropertyListDecoder().decode(CanvasBook.self,from:data)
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
        guard let directory = try openDirectory(create:true) else { throw CocoaError(.fileWriteNoPermission) }
        defer { close(directory) }
        try existingArchive(directory)?.close()
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let data = try encoder.encode(book)
        guard data.count <= Self.archiveLimit else { throw CocoaError(.fileWriteOutOfSpace) }
        let name = ".canvas-" + UUID().uuidString
        let fd = openat(directory,name,O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC,0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
        let file = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        defer { unlinkat(directory,name,0) }
        try file.write(contentsOf:data)
        try file.synchronize()
        try file.close()
        guard renameat(directory,name,directory,url.lastPathComponent) == 0 else {
            throw CocoaError(.fileWriteUnknown)
        }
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
    #if SWALLOW_UI_TESTS
    var testArchiveURL:URL { store.url }
    #endif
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
    var sheetName:String { sheet.name ?? "Sheet \(book.page+1)" }

    func renameSheet(_ text:String) {
        let name = text.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !name.isEmpty, name != sheetName else { return }
        book.sheets[book.page].name = name
        lastEdit = book.page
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
        let page=book.page
        let previous=book.sheets[page].items
        edit(&book.sheets[page].items)
        if previous.contains(where: { $0.isNode }) {
            CanvasLayout.repair(previous,&book.sheets[page].items)
        }
        lastEdit = book.page
        changed()
    }
    // A CLI operation is committed to disk before we publish the new state.
    // Updating a different sheet leaves the person's selection and viewport alone.
    func commitAgent(_ items:[CanvasItem],page:Int) throws {
        var next=book
        next.sheets[page].items=items
        next.page=page
        try store.flush(next,revision:UUID())
        saves?.cancel()
        saves=nil
        dirty=nil
        lastEdit=page
        past[page,default:[]].append(book.sheets[page].items)
        if past[page]!.count>60 { past[page]!.removeFirst() }
        future[page]=nil
        book.sheets[page].items=items
        if book.page==page { selection.formIntersection(items.map(\.id)) }
        version += 1
        redraw()
    }

    func createAgentSheet(_ name:String) throws -> Int {
        var next=book
        next.sheets.append(CanvasSheet(name:name))
        next.page=next.sheets.count-1
        try store.flush(next,revision:UUID())
        saves?.cancel()
        saves=nil
        dirty=nil
        lastEdit=next.page
        book.sheets=next.sheets
        version += 1
        redraw()
        return next.page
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
    // Keep the panel available if the save fails or editing continues.
    func saveForClose(_ completion: @escaping () -> Void) {
        saves?.cancel()
        saves = nil
        guard let revision = dirty else { completion(); return }
        store.save(snapshot, revision:revision) { [weak self] error in
            guard let self, self.dirty == revision || self.dirty == nil else { return }
            if let error { self.message = "Couldn’t save. " + error.localizedDescription; return }
            self.dirty = nil
            completion()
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
