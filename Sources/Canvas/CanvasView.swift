import AppKit
import UniformTypeIdentifiers

@MainActor final class CanvasView: NSView, NSTextViewDelegate {
    static let colors = [NSColor(srgbRed:0.14,green:0.16,blue:0.21,alpha:1),
                         NSColor(srgbRed:0.17,green:0.36,blue:0.88,alpha:1),
                         NSColor(srgbRed:0.87,green:0.27,blue:0.16,alpha:1),
                         NSColor(srgbRed:0.02,green:0.52,blue:0.42,alpha:1)]
    static let paper = NSColor(srgbRed:0.994,green:0.988,blue:0.967,alpha:1)
    let session:CanvasSession
    var close: () -> Void = {}
    var onShortcut: (GuideAction) -> Void = { _ in }
    private var editor:NoteEditor?
    private var typingHistory = UndoManager()
    private var editing:CanvasItem?
    private var beforeEdit:[CanvasItem]?
    private var start:CGPoint?
    private var last:CGPoint = .zero
    private var mode:Drag?
    private var ink = [CGPoint]()
    private var box:CGRect?
    private var prior = Set<UUID>()
    private var swipeOrigin:CGPoint?
    private var lastSheetGesture:TimeInterval = -1
    private let images = NSCache<NSUUID,NSImage>()
    private enum Drag: Equatable { case draw, erase, pan, move(UUID, toggleOnClick:Bool), select }
    private var erased = Set<UUID>()
    private var noteTargets = [UUID:[CGRect]]()
    private static let eraserCursor:NSCursor = {
        let image = NSImage(size:NSSize(width:20,height:20),flipped:false) { _ in
            let circle = NSBezierPath(ovalIn:NSRect(x:2,y:2,width:16,height:16))
            NSColor.white.withAlphaComponent(0.55).setFill()
            circle.fill()
            NSColor.white.setStroke()
            circle.lineWidth = 3
            circle.stroke()
            NSColor.darkGray.setStroke()
            circle.lineWidth = 1
            circle.stroke()
            return true
        }
        return NSCursor(image:image,hotSpot:NSPoint(x:10,y:10))
    }()
    private var dragged = false
    private var spaceDown = false {
        didSet { if spaceDown != oldValue { window?.invalidateCursorRects(for:self) } }
    }
    private var rightDown = false
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event:NSEvent?) -> Bool { true }
    init(_ session:CanvasSession) {
        self.session = session
        super.init(frame:.zero)
        images.totalCostLimit = 96*1024*1024
        registerForDraggedTypes([.fileURL,.URL,.png,.tiff,.string])
        session.redraw = { [weak self] in self?.needsDisplay = true }
        allowedTouchTypes = [.indirect]
    }
    required init?(coder:NSCoder) { fatalError() }
    var center:CGPoint { CGPoint(x:bounds.midX,y:bounds.midY) }
    func world(_ p:CGPoint) -> CGPoint {
        let s = session.sheet
        return CGPoint(x:(p.x-s.origin.x)/s.scale,y:(p.y-s.origin.y)/s.scale)
    }
    private func local(_ event:NSEvent) -> CGPoint { convert(event.locationInWindow,from:nil) }
    private func inWorld(_ event:NSEvent) -> CGPoint { world(local(event)) }
    private func noteSize(_ item:CanvasItem) -> CGSize {
        let value = NoteStyle.render(item)
        value.append(NSAttributedString(string:"\u{200b}",attributes:NoteStyle.attributes(item.color,1)))
        let rect = value.boundingRect(with:CGSize(width:420,height:CGFloat.greatestFiniteMagnitude),
                                      options:[.usesLineFragmentOrigin,.usesFontLeading])
        return CGSize(width:min(420,max(16,ceil(rect.width)+2)),height:max(26,ceil(rect.height)+2))
    }
    func releaseImages() { images.removeAllObjects() }
    private func image(_ item:CanvasItem) -> NSImage? {
        if let img = images.object(forKey:item.id as NSUUID) { return img }
        guard let data = item.bitmap, let bitmap = try? AttachmentLimits.decodeImage(data) else { return nil }
        let img = NSImage(cgImage:bitmap,size:.zero)
        let pixels = Double(bitmap.width) * Double(bitmap.height)
        if pixels > 0, pixels <= Double(images.totalCostLimit)/4 {
            images.setObject(img,forKey:item.id as NSUUID,cost:Int(pixels)*4)
        }
        return img
    }
    private func strokePath(_ points:[CGPoint]) -> NSBezierPath? {
        guard let first = points.first, let end = points.last else { return nil }
        let path = NSBezierPath()
        path.lineWidth = 3
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        path.move(to:first)
        var a = first
        for b in points.dropFirst() {
            path.curve(to:CGPoint(x:(a.x+b.x)/2,y:(a.y+b.y)/2),controlPoint1:a,controlPoint2:a)
            a = b
        }
        path.line(to:CGPoint(x:end.x+0.001,y:end.y))
        return path
    }
    private func stroke(_ points:[CGPoint],_ color:NSColor) {
        color.setStroke()
        strokePath(points)?.stroke()
    }
    private func paint(_ item:CanvasItem) {
        let rect = item.frame
        switch item.kind {
        case .note:
            NoteStyle.render(item).draw(with:CGRect(origin:rect.origin,size:CGSize(width:420,height:rect.height+3)),
                                          options:[.usesLineFragmentOrigin,.usesFontLeading],context:nil)
        case .ink:
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current?.cgContext.translateBy(x:rect.minX,y:rect.minY)
            stroke(item.points,Self.colors[item.color])
            NSGraphicsContext.restoreGraphicsState()
        case .picture:
            image(item)?.draw(in:rect,from:.zero,operation:.sourceOver,fraction:1,respectFlipped:true,hints:nil)
        case .link,.file:
            let path = NSBezierPath(roundedRect:rect,xRadius:13,yRadius:13)
            NSColor.white.setFill(); path.fill()
            NSColor.black.withAlphaComponent(0.13).setStroke(); path.stroke()
            let file = item.kind == .file
            let name = file ? (item.text as NSString).lastPathComponent : item.text
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingMiddle
            let glyph = NSImage(systemSymbolName:file ? "doc" : "link",accessibilityDescription:nil)
            glyph?.draw(in:CGRect(x:rect.minX+13,y:rect.midY-9,width:18,height:18),from:.zero,
                        operation:.sourceOver,fraction:0.75,respectFlipped:true,hints:nil)
            (name as NSString).draw(in:CGRect(x:rect.minX+42,y:rect.midY-10,width:rect.width-53,height:21),
                                     withAttributes:[.font:NSFont.systemFont(ofSize:15,weight:.medium),
                                                     .foregroundColor:Self.colors[0],.paragraphStyle:style])
        }
    }
    override func draw(_ dirtyRect:NSRect) {
        let s = session.sheet
        let scale = s.scale
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.clear(dirtyRect)
        if !session.transparent {
            Self.paper.withAlphaComponent(0.94).setFill(); dirtyRect.fill()
            var pitch = 24*scale
            while pitch < 15 { pitch *= 2 }
            while pitch > 38 { pitch /= 2 }
            context.setFillColor(NSColor.black.withAlphaComponent(0.125).cgColor)
            let x0 = s.origin.x.truncatingRemainder(dividingBy:pitch)
            let y0 = s.origin.y.truncatingRemainder(dividingBy:pitch)
            let area = dirtyRect.insetBy(dx:-1,dy:-1)
            let firstX = x0 + max(0,ceil((area.minX-x0)/pitch))*pitch
            let firstY = y0 + max(0,ceil((area.minY-y0)/pitch))*pitch
            for x in stride(from:firstX,to:min(bounds.width,area.maxX),by:pitch) {
                for y in stride(from:firstY,to:min(bounds.height,area.maxY),by:pitch) {
                    context.fillEllipse(in:CGRect(x:x-0.8,y:y-0.8,width:1.6,height:1.6))
                }
            }
        } else {
            NSColor.white.withAlphaComponent(0.006).setFill(); dirtyRect.fill()
        }
        context.saveGState()
        context.translateBy(x:s.origin.x,y:s.origin.y)
        context.scaleBy(x:scale,y:scale)
        let visible = CGRect(origin:world(dirtyRect.origin),size:CGSize(width:dirtyRect.width/scale,height:dirtyRect.height/scale)).insetBy(dx:-7/scale,dy:-7/scale)
        for item in s.items where item.id != editing?.id && !erased.contains(item.id) && visible.intersects(item.frame.insetBy(dx:-10,dy:-10)) {
            paint(item)
            if session.selection.contains(item.id) {
                let outline = NSBezierPath(roundedRect:item.frame.insetBy(dx:-5/scale,dy:-5/scale),xRadius:6/scale,yRadius:6/scale)
                NSColor.controlAccentColor.setStroke(); outline.lineWidth = 1.5/scale; outline.stroke()
            }
        }
        stroke(ink,Self.colors[session.color])
        if let box {
            NSColor.controlAccentColor.withAlphaComponent(0.08).setFill(); box.fill()
            NSColor.controlAccentColor.setStroke()
            let path = NSBezierPath(rect:box); path.lineWidth = 1/scale; path.stroke()
        }
        context.restoreGState()
    }

    // Render only the selected objects into a separate bitmap. Never sample the overlay or desktop.
    var agentBusy:Bool {
        editor != nil || mode != nil || (window?.firstResponder as? NSTextView)?.isFieldEditor == true
    }
    func selectionImage() -> CGImage? {
        finishEditing()
        return renderItems(session.sheet.items.filter { session.selection.contains($0.id) })
    }

    func renderItems(_ items:[CanvasItem]) -> CGImage? {
        guard !items.isEmpty else { return nil }
        let rect = items.reduce(CGRect.null) { $0.union($1.frame) }.insetBy(dx:-18,dy:-18)
        guard rect.width.isFinite, rect.height.isFinite else { return nil }
        let scale = min(2,4096/max(rect.width,rect.height))
        let width = max(1,Int(ceil(rect.width*scale))), height = max(1,Int(ceil(rect.height*scale)))
        guard let cg = CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:0,
                                 space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext:cg,flipped:true)
        cg.translateBy(x:0,y:CGFloat(height))
        cg.scaleBy(x:scale,y:-scale)
        cg.translateBy(x:-rect.minX,y:-rect.minY)
        Self.paper.setFill(); rect.fill()
        for item in items { paint(item) }
        NSGraphicsContext.restoreGraphicsState()
        return cg.makeImage()
    }

    override func resetCursorRects() {
        addCursorRect(bounds,cursor:spaceDown ? .openHand : (session.erasing ? Self.eraserCursor : .arrow))
    }
    func setEraser(_ active:Bool) {
        finishEditing()
        endDrag()
        session.erasing = active
        if active { session.selection = [] }
        window?.makeFirstResponder(self)
        window?.invalidateCursorRects(for:self)
    }
    // Match the note's wrapping, skipping blank lines and spaces between words.
    // Only lay out notes near the cursor, at most once per drag.
    private func textTargets(_ item:CanvasItem) -> [CGRect] {
        if let cached = noteTargets[item.id] { return cached }
        let storage = NSTextStorage(attributedString:NoteStyle.render(item))
        let layout = NSLayoutManager()
        let container = NSTextContainer(size:CGSize(width:420,height:CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        layout.ensureLayout(for:container)
        var targets = [CGRect]()
        for part in item.text.split(whereSeparator: \.isWhitespace) {
            let range = NSRange(part.startIndex..<part.endIndex,in:item.text)
            let glyphs = layout.glyphRange(forCharacterRange:range,actualCharacterRange:nil)
            layout.enumerateEnclosingRects(forGlyphRange:glyphs,withinSelectedGlyphRange:NSRange(location:NSNotFound,length:0),in:container) { rect,_ in
                targets.append(rect.insetBy(dx:0,dy:3).offsetBy(dx:item.frame.minX,dy:item.frame.minY))
            }
        }
        noteTargets[item.id] = targets
        return targets
    }

    // Sweep the full distance between events against the same curves used for painting.
    // Preview until mouse-up so a two-button pan can cancel without changing history.
    private func erase(to p:CGPoint) {
        let radius = 8/session.sheet.scale
        func sweep(_ radius:CGFloat) -> CGPath {
            if last == p {
                return CGPath(ellipseIn:CGRect(x:p.x-radius,y:p.y-radius,width:2*radius,height:2*radius),transform:nil)
            }
            let segment = CGMutablePath()
            segment.move(to:last)
            segment.addLine(to:p)
            return segment.copy(strokingWithWidth:2*radius,lineCap:.round,lineJoin:.round,miterLimit:1)
        }
        let inkSweep = sweep(radius + 1.5) // Include half the stroke width.
        let bounds = inkSweep.boundingBoxOfPath
        var textSweep:CGPath?
        for item in session.sheet.items where !erased.contains(item.id) && item.frame.intersects(bounds) {
            if item.kind == .note {
                let path = textSweep ?? sweep(radius)
                textSweep = path
                if textTargets(item).contains(where:{ path.intersects(CGPath(rect:$0,transform:nil)) }) {
                    erased.insert(item.id)
                }
                continue
            }
            guard item.kind == .ink else { continue }
            var translation = CGAffineTransform(translationX:item.frame.minX,y:item.frame.minY)
            guard let curve = strokePath(item.points)?.cgPath.copy(using:&translation) else { continue }
            if !curve.lineIntersection(inkSweep).isEmpty { erased.insert(item.id) }
        }
        last = p
        needsDisplay = true
    }
    func undoManager(for view:NSTextView) -> UndoManager? { typingHistory }
    func canStep(redo:Bool = false) -> Bool {
        if let editing {
            if redo ? typingHistory.canRedo : typingHistory.canUndo { return true }
            let original = beforeEdit?.first { $0.id == editing.id }?.text ?? ""
            if editing.text != original { return !redo }
        }
        return redo ? session.canRedo : session.canUndo
    }
    func history(redo:Bool = false) {
        guard canStep(redo:redo) else { return }
        endDrag()
        if editor != nil, redo ? typingHistory.canRedo : typingHistory.canUndo {
            if redo { typingHistory.redo() } else { typingHistory.undo() }
            session.objectWillChange.send()
            return
        }
        finishEditing()
        session.undo(redo:redo)
    }
    func edit(_ p:CGPoint,existing:CanvasItem? = nil,initial:String = "") {
        finishEditing()
        if session.erasing { setEraser(false) }
        session.selection.removeAll()
        let item = existing ?? CanvasItem(kind:.note,frame:CGRect(origin:p,size:.zero),text:initial,color:session.color)
        beforeEdit = session.sheet.items
        editing = item
        let s = session.sheet
        let pos = CGPoint(x:item.frame.minX*s.scale+s.origin.x,y:item.frame.minY*s.scale+s.origin.y)
        let view = NoteEditor(frame:CGRect(origin:pos,size:CGSize(width:420*s.scale,height:max(item.frame.height,32)*s.scale)))
        view.drawsBackground = false
        view.isRichText = true
        view.importsGraphics = false
        view.isAutomaticTextReplacementEnabled = false
        view.scale = s.scale
        view.colorIndex = item.color
        view.allowsUndo = true
        view.isHorizontallyResizable = false
        view.isVerticallyResizable = true
        view.maxSize = CGSize(width:420*s.scale,height:CGFloat.greatestFiniteMagnitude)
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.font = NSFont.systemFont(ofSize:21*s.scale)
        view.textColor = Self.colors[item.color]
        view.insertionPointColor = NSColor.controlAccentColor
        view.textStorage?.setAttributedString(NoteStyle.render(item,s.scale))
        view.setSelectedRange(NSRange(location:(item.text as NSString).length,length:0))
        if item.text.isEmpty { view.typingAttributes = NoteStyle.attributes(item.color,s.scale) }
        typingHistory = UndoManager()
        view.delegate = self
        editor = view
        addSubview(view)
        window?.makeFirstResponder(view)
        if !initial.isEmpty { updateNote() }
        needsDisplay = true
    }
    func textDidChange(_ notification:Notification) { updateNote() }
    private func updateNote() {
        guard let editor, var item = editing else { return }
        let styles = NoteStyle.runs(editor.attributedString(),editor.scale)
        guard item.text != editor.string || item.styles != styles || item.frame.size == .zero else { return }
        item.styles = styles
        item.text = editor.string
        if item.text.isEmpty && item.frame.size == .zero { return }
        item.frame.size = noteSize(item)
        // AppKit can leave the live editor at its one-line height after a paste.
        // Resize it in the same edit, before the next display pass.
        let height = ceil(max(32,item.frame.height) * editor.scale)
        if editor.frame.height != height {
            editor.setFrameSize(CGSize(width:editor.frame.width,height:height))
            editor.needsDisplay = true
        }
        editing = item
        session.changeItems(record:false) { items in
            if let i = items.firstIndex(where:{ $0.id == item.id }) { items[i] = item }
            else { items.append(item) }
        }
    }
    func finishEditing() {
        if (window?.firstResponder as? NSTextView)?.isFieldEditor == true {
            window?.makeFirstResponder(self)
        }
        guard let editor, let id = editing?.id else { return }
        updateNote()
        self.editor = nil; editing = nil
        editor.delegate = nil
        editor.removeFromSuperview()
        window?.makeFirstResponder(self)
        if let beforeEdit {
            let item = session.sheet.items.first(where:{ $0.id == id })
            let empty = item?.text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty == true
            let original = beforeEdit.first(where:{ $0.id == id })
            if original?.text != (empty ? nil : item?.text) || original?.styles != item?.styles {
                session.checkpoint(beforeEdit)
            }
            if empty { session.changeItems(record:false) { $0.removeAll { $0.id == id } } }
        }
        beforeEdit = nil
        session.objectWillChange.send()
        needsDisplay = true
    }
    func textView(_ textView:NSTextView,doCommandBy commandSelector:Selector) -> Bool {
        if editor?.command(commandSelector) == true { return true }
        if commandSelector == #selector(cancelOperation(_:)) { finishEditing(); return true }
        return false
    }

    private func endDrag() {
        erased.removeAll()
        noteTargets.removeAll()
        start = nil; mode = nil; box = nil; ink = []; dragged = false
        needsDisplay = true
    }
    func resetGestures() {
        spaceDown = false
        rightDown = false
        endDrag()
    }
    private func beginPan(_ event:NSEvent) {
        erased.removeAll()
        noteTargets.removeAll()
        ink = []
        box = nil
        mode = .pan
        last = local(event)
        needsDisplay = true
    }
    override func rightMouseDown(with event:NSEvent) {
        rightDown = true
        if start != nil { beginPan(event) }
    }
    override func rightMouseUp(with event:NSEvent) { rightDown = false }
    override func rightMouseDragged(with event:NSEvent) {
        if mode == .pan { mouseDragged(with:event) }
    }
    private func item(at p:CGPoint) -> CanvasItem? {
        session.sheet.items.last { $0.hit(p,padding:5/session.sheet.scale) }
    }
    private func dragTarget(at p:CGPoint) -> CanvasItem? {
        session.sheet.items.last { item in
            // Leave unselected strokes alone so freehand lines can cross.
            if item.kind == .ink {
                return prior.contains(item.id) && item.hit(p,padding:5/session.sheet.scale)
            }
            return item.frame.contains(p)
        }
    }
    override func mouseDown(with event:NSEvent) {
        // AppKit can keep dispatching rapid clicks to the original view
        // after the first double-click has inserted the text view.
        if event.clickCount >= 2, let editor, editor.frame.contains(local(event)) {
            window?.makeFirstResponder(editor)
            editor.selectAll(nil)
            return
        }
        finishEditing()
        window?.makeFirstResponder(self)
        endDrag()
        let p = inWorld(event)
        start = p; last = p
        prior = session.selection
        if spaceDown || rightDown || NSEvent.pressedMouseButtons & 2 != 0 {
            beginPan(event)
        } else if event.modifierFlags.contains(.shift) {
            mode = item(at:p).map { .move($0.id,toggleOnClick:true) } ?? .select
        } else if session.erasing {
            mode = .erase
            erase(to:p)
        } else if event.clickCount >= 2 {
            start = nil
            let hit = item(at:p)
            if let hit, hit.kind == .file {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath:hit.text)])
            } else if let hit, hit.kind == .link {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(hit.text,forType:.string)
                session.message = "Link copied"
            } else {
                edit(p,existing:hit?.kind == .note ? hit : nil)
                if hit?.kind == .note { editor?.selectAll(nil) }
            }
        } else if let hit = dragTarget(at:p) {
            mode = .move(hit.id,toggleOnClick:false)
        } else {
            mode = .draw
        }
    }
    override func mouseDragged(with event:NSEvent) {
        guard let start, let mode else { return }
        if mode == .pan {
            let point = local(event)
            session.pan(point.x-last.x,point.y-last.y)
            last = point
            return
        }
        let p = inWorld(event)
        guard dragged || hypot(p.x-start.x,p.y-start.y)*session.sheet.scale >= 2 else { return }
        switch mode {
        case .erase: erase(to:p)
        case .draw:
            if !dragged {
                if !session.selection.isEmpty { session.selection = []; needsDisplay = true }
                ink = [start]
            }
            let sheet = session.sheet
            guard let previous = ink.last, hypot(p.x-previous.x,p.y-previous.y)*sheet.scale > 0.6 else { return }
            // Smoothing replaces the last half-segment as each point arrives.
            let a = ink.count > 1 ? ink[ink.count-2] : previous
            ink.append(p)
            let x = min(a.x,previous.x,p.x), y = min(a.y,previous.y,p.y)
            let affected = CGRect(x:x*sheet.scale+sheet.origin.x,y:y*sheet.scale+sheet.origin.y,
                                  width:(max(a.x,previous.x,p.x)-x)*sheet.scale,height:(max(a.y,previous.y,p.y)-y)*sheet.scale)
            let pad = 2*sheet.scale + 2
            setNeedsDisplay(affected.insetBy(dx:-pad,dy:-pad))
        case .move(let id,_):
            if !dragged, !prior.contains(id) { session.selection = [id] }
            let selection = session.selection
            session.changeItems(record:!dragged) { items in
                let moving=CanvasLayout.expand(selection,items)
                for i in items.indices where moving.contains(items[i].id) {
                    if items[i].isNode { items[i].diagram?.held=true }
                    items[i].frame.origin.x += p.x-last.x
                    items[i].frame.origin.y += p.y-last.y
                }
                if items.contains(where: { $0.isNode }) { CanvasLayout.refresh(&items) }
            }
        case .select:
            let rect = CGRect(x:min(start.x,p.x),y:min(start.y,p.y),width:abs(p.x-start.x),height:abs(p.y-start.y))
            box = rect
            session.selection = Set(session.sheet.items.filter { $0.intersects(rect) }.map(\.id))
        case .pan: break
        }
        dragged = true
        last = p
        if mode != .draw { needsDisplay = true }
    }
    override func mouseUp(with event:NSEvent) {
        defer { endDrag() }
        guard let start, let mode, mode != .pan else { return }
        if mode == .erase {
            erase(to:inWorld(event))
            guard !erased.isEmpty else { return }
            session.changeItems { items in items.removeAll { erased.contains($0.id) } }
            session.selection.subtract(erased)
            return
        }
        if !dragged {
            if case let .move(id,toggle) = mode {
                if toggle { session.selection.formSymmetricDifference([id]) }
                else { session.selection = [id] }
            } else if let hit = item(at:start) {
                session.selection = [hit.id]
            } else { session.selection = [] }
            return
        }
        guard mode == .draw else { return }
        ink.append(inWorld(event))
        let rect = ink.reduce(CGRect.null) { $0.union(CGRect(origin:$1,size:CGSize(width:0.01,height:0.01))) }.insetBy(dx:-1.5,dy:-1.5)
        let points = ink.map { CGPoint(x:$0.x-rect.minX,y:$0.y-rect.minY) }
        let item = CanvasItem(kind:.ink,frame:rect,points:points,color:session.color)
        session.changeItems { $0.append(item) }
    }
    override func scrollWheel(with event:NSEvent) {
        finishEditing()
        if event.modifierFlags.contains(.command) {
            session.zoom(exp(event.scrollingDeltaY*0.012),around:local(event))
        } else {
            let speed:CGFloat = event.hasPreciseScrollingDeltas ? 1 : 16
            session.pan(event.scrollingDeltaX*speed,event.scrollingDeltaY*speed)
        }
    }
    override func magnify(with event:NSEvent) {
        finishEditing()
        session.zoom(1+event.magnification,around:local(event))
    }
    override func swipe(with event:NSEvent) {
        guard abs(event.deltaX)>abs(event.deltaY) else { return }
        swipePage(event.deltaX < 0 ? 1 : -1,time:event.timestamp)
    }
    private func swipePage(_ step:Int,time:TimeInterval) {
        guard time-lastSheetGesture > 0.45 else { return }
        lastSheetGesture = time
        changePage(step)
    }
    private func threeFingerCenter(_ event:NSEvent) -> CGPoint? {
        let touches = event.touches(matching:.touching,in:self)
        guard touches.count == 3 else { return nil }
        return touches.reduce(CGPoint.zero) { point,touch in
            CGPoint(x:point.x+touch.normalizedPosition.x/3,y:point.y+touch.normalizedPosition.y/3)
        }
    }
    override func touchesBegan(with event:NSEvent) { swipeOrigin = threeFingerCenter(event) }
    override func touchesMoved(with event:NSEvent) {
        guard let start = swipeOrigin, let p = threeFingerCenter(event),
              abs(p.x-start.x)>0.18, abs(p.y-start.y)<abs(p.x-start.x)/2 else { return }
        swipeOrigin = nil
        swipePage(p.x < start.x ? 1 : -1,time:event.timestamp)
    }
    override func touchesEnded(with event:NSEvent) { swipeOrigin = nil }
    override func touchesCancelled(with event:NSEvent) { swipeOrigin = nil }
    func changePage(_ step:Int) {
        finishEditing()
        session.switchSheet(session.book.page+step)
        window?.makeFirstResponder(self)
    }
    func selectAllItems() {
        finishEditing()
        session.selection = Set(session.sheet.items.map(\.id))
        needsDisplay = true
    }
    func deleteItems() {
        let ids = session.selection
        guard !ids.isEmpty else { return }
        session.changeItems { $0.removeAll { ids.contains($0.id) } }
        session.selection = []
    }
    override func keyDown(with event:NSEvent) {
        if editor == nil, event.charactersIgnoringModifiers?.lowercased() == "e",
           event.modifierFlags.intersection([.command,.control,.option,.shift,.function]).isEmpty {
            if !event.isARepeat && mode == nil { onShortcut(.erase); setEraser(!session.erasing) }
            return
        }
        if event.keyCode == 48 {
            if event.modifierFlags.intersection([.command,.option,.control,.shift,.function]).isEmpty { close() }
            else { super.keyDown(with:event) }
        } else if event.keyCode == 49 {
            if !event.isARepeat && event.modifierFlags.intersection([.command,.option,.control]).isEmpty {
                spaceDown = true
            }
        } else if event.keyCode == 53 {
            if session.erasing { setEraser(false) }
            else if !session.selection.isEmpty { session.selection = []; needsDisplay = true }
            else { close() }
        } else if [51,117].contains(event.keyCode) { deleteItems() }
        else if event.modifierFlags.intersection([.command,.control,.function]).isEmpty,
                let text = event.characters, !text.isEmpty, !text.contains(where:{ $0.isNewline }) {
            edit(world(CGPoint(x:center.x-110,y:center.y-14)),initial:text)
        } else { super.keyDown(with:event) }
    }
    override func keyUp(with event:NSEvent) {
        if event.keyCode == 49 { spaceDown = false }
        else { super.keyUp(with:event) }
    }
    func shortcut(_ event:NSEvent) -> Bool {
        guard event.modifierFlags.contains(.command) else { return false }
        let shift = event.modifierFlags.contains(.shift)
        let key = event.charactersIgnoringModifiers?.lowercased()
        if key == "z" { onShortcut(shift ? .redo : .undo); history(redo:shift); return true }
        if let editor {
            switch key {
            case "b","i","u":
                guard event.modifierFlags.intersection([.shift,.option,.control]).isEmpty, let key else { return false }
                editor.toggle(key)
                onShortcut(key == "b" ? .bold : key == "u" ? .underline : .italic)
            case "a": editor.selectAll(nil)
            case "c": editor.copy(nil)
            case "x": editor.cut(nil)
            case "v":
                if NSPasteboard.general.availableType(from:[.fileURL,.png,.tiff]) != nil {
                    finishEditing(); _ = insert(.general,at:world(center))
                } else { editor.pasteAsPlainText(nil) }
            default: return false
            }
            return true
        }
        switch key {
        case "v": _ = insert(.general,at:world(center))
        case "a": selectAllItems()
        case "c","x":
            guard let image = selectionImage() else { return true }
            NSPasteboard.general.clearContents()
            if NSPasteboard.general.writeObjects([NSImage(cgImage:image,size:.zero)]), key == "x" { deleteItems() }
        case "+","=": session.zoom(1.25,around:center)
        case "-": session.zoom(0.8,around:center)
        case "0": session.zoom(1/session.sheet.scale,around:center)
        case "n": onShortcut(.sheet); session.addSheet()
        case "[","{": changePage(-1)
        case "]","}": changePage(1)
        default: return false
        }
        return true
    }

    override func draggingEntered(_ sender:NSDraggingInfo) -> NSDragOperation { .copy }
    override func performDragOperation(_ sender:NSDraggingInfo) -> Bool {
        insert(sender.draggingPasteboard,at:world(convert(sender.draggingLocation,from:nil)))
    }
    private func imageItem(_ cg:CGImage,at p:CGPoint) throws -> CanvasItem {
        let data = try AttachmentLimits.png(cg)
        let factor = min(1,510/CGFloat(cg.width),370/CGFloat(cg.height))
        let size = CGSize(width:CGFloat(cg.width)*factor,height:CGFloat(cg.height)*factor)
        let rect = CGRect(x:p.x-size.width/2,y:p.y-size.height/2,width:size.width,height:size.height)
        return CanvasItem(kind:.picture,frame:rect,bitmap:data)
    }
    private func append(_ items:[CanvasItem]) -> Bool {
        guard !items.isEmpty else { return false }
        finishEditing()
        session.changeItems { $0 += items }
        session.selection = Set(items.map(\.id))
        window?.makeFirstResponder(self)
        return true
    }
    @discardableResult func insert(_ board:NSPasteboard,at p:CGPoint) -> Bool {
        var items = [CanvasItem]()
        if let urls = board.readObjects(forClasses:[NSURL.self],options:[.urlReadingFileURLsOnly:true]) as? [URL], !urls.isEmpty {
            for (i,url) in urls.enumerated() {
                let point = CGPoint(x:p.x+CGFloat(i)*22,y:p.y+CGFloat(i)*56)
                if UTType(filenameExtension:url.pathExtension)?.conforms(to:.image) == true {
                    do {
                        let bitmap = try AttachmentLimits.decodeImage(PrivateInput.read(url,limit:AttachmentLimits.imageBytes))
                        items.append(try imageItem(bitmap,at:point))
                    } catch { session.message = error.localizedDescription }
                } else {
                    items.append(CanvasItem(kind:.file,frame:CGRect(x:point.x-142,y:point.y-23,width:284,height:46),text:url.path))
                }
            }
        } else if let type = board.availableType(from:[.png,.tiff]), let data = board.data(forType:type) {
            do {
                items.append(try imageItem(AttachmentLimits.decodeImage(data),at:p))
            } catch { session.message = error.localizedDescription }
        } else if let value = board.string(forType:.URL) ?? board.string(forType:.string), !value.isEmpty {
            guard value.utf8.count <= AttachmentLimits.textBytes else {
                session.message = "This text exceeds the 8 MiB size limit."
                return false
            }
            let link = !value.contains(where:\.isWhitespace) && ["https","http"].contains(URL(string:value)?.scheme?.lowercased() ?? "")
            let size = link ? CGSize(width:300,height:46) : noteSize(CanvasItem(kind:.note,frame:.zero,text:value,color:session.color))
            let rect = CGRect(x:p.x-size.width/2,y:p.y-min(size.height/2,120),width:size.width,height:size.height)
            items.append(CanvasItem(kind:link ? .link : .note,frame:rect,text:value,color:session.color))
        }
        return append(items)
    }
}
