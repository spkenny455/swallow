import AppKit
import SwiftUI

private final class CanvasPanel:NSPanel {
    override var canBecomeKey:Bool { true }
    override var canBecomeMain:Bool { false }
    override func resignKey() {
        finishTitle()
        board?.resetGestures()
        super.resignKey()
    }
    weak var board: CanvasView?
    private var titleEditor:NSTextView? {
        guard let editor = firstResponder as? NSTextView, editor.isFieldEditor else { return nil }
        return editor
    }
    private func finishTitle() {
        if titleEditor != nil { makeFirstResponder(board) }
    }
    override func sendEvent(_ event:NSEvent) {
        if event.type == .leftMouseDown, let editor = titleEditor,
           !editor.bounds.contains(editor.convert(event.locationInWindow,from:nil)) {
            finishTitle()
        }
        super.sendEvent(event)
    }
    override func performKeyEquivalent(with event:NSEvent) -> Bool {
        if let editor = titleEditor {
            guard event.modifierFlags.contains(.command) else { return super.performKeyEquivalent(with:event) }
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "a": editor.selectAll(nil)
            case "x": editor.cut(nil)
            case "c": editor.copy(nil)
            case "v": editor.pasteAsPlainText(nil)
            case "z":
                if event.modifierFlags.contains(.shift) { editor.undoManager?.redo() }
                else { editor.undoManager?.undo() }
            case "[","]","n": finishTitle(); return board?.shortcut(event) == true
            default: return super.performKeyEquivalent(with:event)
            }
            return true
        }
        if board?.shortcut(event) == true { return true }
        return super.performKeyEquivalent(with:event)
    }
}

private struct CanvasControl: View {
    let symbol:String
    let hint:String
    var active = false
    var action:() -> Void
    @State private var hovered = false
    var body:some View {
        Button(action:action) {
            Image(systemName:symbol).font(.system(size:16,weight:.medium))
                .foregroundStyle(active ? Color.white : Color.primary)
                .frame(width:36,height:36)
                .background(active ? Color.accentColor : Color.primary.opacity(hovered ? 0.075 : 0),in:Circle())
                .contentShape(Circle())
        }.buttonStyle(.plain).help(hint).accessibilityLabel(hint).onHover { hovered = $0 }
    }
}

private struct CanvasTools:View {
    @ObservedObject var s:CanvasSession
    let view:CanvasView
    let toggle:() -> Void
    private var rule:some View { Divider().frame(height:20).padding(.horizontal,4) }
    var body: some View {
        HStack(spacing:3) {
            ForEach(CanvasView.colors.indices,id:\.self) { i in
                Button {
                    view.setEraser(false)
                    s.color = i
                } label: {
                    Circle().fill(Color(nsColor:CanvasView.colors[i])).frame(width:16,height:16)
                        .padding(3).overlay(Circle().stroke(Color(nsColor:CanvasView.colors[i]).opacity(!s.erasing && i == s.color ? 1 : 0),lineWidth:1.5))
                        .frame(width:25,height:34).contentShape(Rectangle())
                }.buttonStyle(.plain).help(["Graphite","Blue","Vermilion","Green"][i])
                    .accessibilityLabel(["Graphite","Blue","Vermilion","Green"][i])
            }
            CanvasControl(symbol:"eraser",hint:"Erase strokes and notes  E",active:s.erasing) {
                view.setEraser(!s.erasing)
            }
            rule
            CanvasControl(symbol:"square.on.square",hint:s.transparent ? "Show paper" : "Draw over screen",active:s.transparent,action:toggle)
            rule
            CanvasControl(symbol:"arrow.uturn.backward",hint:"Undo  ⌘Z") { view.history() }.disabled(!view.canStep())
            CanvasControl(symbol:"arrow.uturn.forward",hint:"Redo  ⇧⌘Z") { view.history(redo:true) }.disabled(!view.canStep(redo:true))
        }.padding(7).glass(26).fixedSize()
    }
}

private final class SheetTitleField:NSTextField, NSTextFieldDelegate {
    weak var board:CanvasView?
    override func mouseDown(with event:NSEvent) {
        board?.finishEditing()
        selectText(nil)
        currentEditor()?.selectAll(nil)
    }

    func control(_ control:NSControl, textView:NSTextView, doCommandBy command:Selector) -> Bool {
        if command == #selector(cancelOperation(_:)) {
            abortEditing()
            stringValue = board?.session.sheetName ?? ""
        } else if command != #selector(insertNewline(_:)) { return false }
        window?.makeFirstResponder(board)
        return true
    }

    func controlTextDidEndEditing(_ notification:Notification) {
        guard let board else { return }
        board.session.renameSheet(stringValue)
        stringValue = board.session.sheetName
    }
}

private struct SheetTitle:NSViewRepresentable {
    let board:CanvasView
    let name:String
    func makeNSView(context:Context) -> SheetTitleField {
        let field = SheetTitleField()
        field.board = board
        field.delegate = field
        field.font = .monospacedDigitSystemFont(ofSize:14,weight:.semibold)
        field.isBordered = false
        field.drawsBackground = false
        field.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingTail
        field.alignment = .center
        field.setAccessibilityLabel("Sheet name")
        return field
    }
    func updateNSView(_ field:SheetTitleField,context:Context) {
        if field.currentEditor() == nil { field.stringValue = name }
    }
}

private struct CanvasPages:View {
    @ObservedObject var s:CanvasSession
    let view:CanvasView
    var body:some View {
        HStack(spacing:2) {
            CanvasControl(symbol:"chevron.left",hint:"Previous sheet  ⌘[") { view.changePage(-1) }.disabled(s.book.page == 0)
            Text(verbatim:s.sheetName).font(.system(size:14,weight:.semibold)).monospacedDigit()
                .lineLimit(1).padding(.horizontal,5).frame(minWidth:62,maxWidth:220).hidden()
                .overlay(SheetTitle(board:view,name:s.sheetName)).help("Rename sheet")
            CanvasControl(symbol:"chevron.right",hint:"Next sheet  ⌘]") { view.changePage(1) }.disabled(s.book.page+1 == s.book.sheets.count)
            Divider().frame(height:17)
            CanvasControl(symbol:"plus",hint:"New sheet  ⌘N") { view.finishEditing(); s.addSheet() }
        }.padding(4).glass(22).fixedSize()
    }
}

private struct CanvasActions:View {
    @ObservedObject var s:CanvasSession
    let view:CanvasView
    var body:some View {
        HStack(spacing:5) {
            if !s.selection.isEmpty {
                CanvasControl(symbol:"trash",hint:"Delete selection  ⌫") { view.deleteItems() }
                Divider().frame(height:17)
            }
            CanvasControl(symbol:"xmark",hint:"Close Canvas  esc",action:view.close)
        }.padding(4).glass(22).fixedSize()
    }
}

private struct CanvasZoom:View {
    @ObservedObject var s:CanvasSession
    let view:CanvasView
    var body:some View {
        HStack(spacing:0) {
            CanvasControl(symbol:"minus",hint:"Zoom out  ⌘−") { zoom(0.8) }
            Button { zoom(1/s.sheet.scale) } label: {
                Text("\(Int((100*s.sheet.scale).rounded()))%").font(.system(size:12,weight:.medium)).monospacedDigit().frame(width:48)
            }.buttonStyle(.plain).help("Actual size  ⌘0")
            CanvasControl(symbol:"plus",hint:"Zoom in  ⌘+") { zoom(1.25) }
        }.padding(4).glass(22).fixedSize()
    }
    private func zoom(_ factor:CGFloat) { view.finishEditing(); s.zoom(factor,around:view.center) }
}

private struct CanvasMessage:View {
    @ObservedObject var s:CanvasSession
    var body:some View {
        if !s.message.isEmpty {
            Button { s.message = "" } label: {
                Label(s.message,systemImage:"xmark.circle.fill").lineLimit(2).padding(10).glass(16)
            }.buttonStyle(.plain)
        }
    }
}

@MainActor final class SwallowCanvas {
    private let panel:CanvasPanel
    let board:CanvasView
    let session:CanvasSession
    private let blur = NSVisualEffectView()
    private var previous:NSRunningApplication?
    var onClose:() -> Void = {}
    var visible:Bool { panel.isVisible }
    var frame:NSRect { panel.frame }
    init(url:URL) throws {
        let session = try CanvasSession(store:CanvasStore(url:url))
        self.session = session
        board = CanvasView(session)
        board.setAccessibilityHelp("Drag objects to move. Drag empty space to draw. Double-click to type. Shift-drag to select. Space-drag to pan.")
        panel = CanvasPanel(contentRect:NSRect(x:0,y:0,width:1050,height:700),styleMask:[.borderless],backing:.buffered,defer:false)
        panel.title = "Swallow Canvas"
        panel.board = board
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.isReleasedWhenClosed = false
        panel.hasShadow = false
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary,.ignoresCycle]
        panel.appearance = NSAppearance(named:.aqua)
        let root = NSView(frame:NSRect(origin:.zero,size:panel.frame.size))
        panel.contentView = root
        blur.blendingMode = .behindWindow
        blur.state = .active
        blur.material = .underPageBackground
        for view in [blur,board] {
            view.frame = root.bounds
            view.autoresizingMask = [.width,.height]
            root.addSubview(view)
        }
        board.close = { [weak self] in self?.dismiss() }
        func add<V:View>(_ view:V,_ constraints:(NSView)->[NSLayoutConstraint]) {
            let host = NSHostingView(rootView:view.environment(\.colorScheme,.light))
            host.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(host)
            NSLayoutConstraint.activate(constraints(host))
        }
        add(CanvasPages(s:session,view:board)) { [$0.leadingAnchor.constraint(equalTo:root.leadingAnchor,constant:20),$0.topAnchor.constraint(equalTo:root.topAnchor,constant:18)] }
        add(CanvasActions(s:session,view:board)) { [$0.trailingAnchor.constraint(equalTo:root.trailingAnchor,constant:-20),$0.topAnchor.constraint(equalTo:root.topAnchor,constant:18)] }
        add(CanvasTools(s:session,view:board,toggle:{ [weak self] in self?.togglePaper() })) {
            [$0.centerXAnchor.constraint(equalTo:root.centerXAnchor),$0.bottomAnchor.constraint(equalTo:root.bottomAnchor,constant:-22)]
        }
        add(CanvasZoom(s:session,view:board)) { [$0.trailingAnchor.constraint(equalTo:root.trailingAnchor,constant:-20),$0.bottomAnchor.constraint(equalTo:root.bottomAnchor,constant:-25)] }
        add(CanvasMessage(s:session)) { [$0.centerXAnchor.constraint(equalTo:root.centerXAnchor),$0.bottomAnchor.constraint(equalTo:root.bottomAnchor,constant:-87),$0.widthAnchor.constraint(lessThanOrEqualToConstant:560)] }
    }
    func togglePaper() {
        session.transparent.toggle()
        blur.isHidden = session.transparent
        board.needsDisplay = true
    }
    func show(on screen:NSScreen) {
        previous = NSWorkspace.shared.frontmostApplication
        panel.setFrame(screen.visibleFrame,display:true)
        session.resumeLastEdit()
        NSApp.activate(ignoringOtherApps:true)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(board)
    }
    // An inactive Canvas must never consume another app's Tab.
    func handleTab() -> Bool {
        guard visible, !board.agentBusy else { return false }
        let focused = panel.isKeyWindow
        DispatchQueue.main.async { [weak self] in
            guard let self, visible, !board.agentBusy else { return }
            dismiss(restoreFocus:focused)
        }
        return focused
    }
    func dismiss(restoreFocus:Bool = true) {
        board.finishEditing()
        let version = session.version
        session.saveForClose { [weak self] in
            guard let self, self.visible, self.session.version == version else { return }
            self.panel.orderOut(nil)
            self.board.releaseImages()
            if restoreFocus && NSApp.isActive { self.previous?.activate(options:[]) }
            self.onClose()
        }
    }
}
