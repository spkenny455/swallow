import AppKit
import QuartzCore
import SwiftUI

enum RailEdge: String { case left, right, bottom }

private final class RailSurface: NSView {
    var hover: (Bool) -> Void = { _ in }
    private var area: NSTrackingArea?
    override var isFlipped: Bool { true }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard area == nil else { return }
        let tracking = NSTrackingArea(rect:.zero, options:[.activeAlways,.inVisibleRect,.mouseEnteredAndExited],owner:self)
        addTrackingArea(tracking)
        area = tracking
    }
    override func mouseEntered(with event: NSEvent) { hover(true) }
    override func mouseExited(with event: NSEvent) { hover(false) }
}

private final class FlippedList: NSView { override var isFlipped: Bool { true } }

private enum RailDrag { case panel, row(String), none }

private final class PassivePanel: NSPanel {
    let surface = RailSurface()
    var activity: () -> Void = {}
    var dragTarget: (NSPoint, NSButton?) -> RailDrag = { _,_ in .none }
    var reorder: (String,NSEvent,Bool) -> Void = { _,_,_ in }
    private var gesture = RailDrag.none
    var beganDrag: () -> Void = {}
    var moveDrag: (NSPoint) -> Void = { _ in }
    var endDrag: (NSPoint) -> Void = { _ in }
    private var down: NSPoint?
    private weak var pressed: NSButton?
    private var dragging = false
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(_ title: String, radius: CGFloat) {
        super.init(contentRect:.zero,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        self.title = title
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        acceptsMouseMovedEvents = true
        level = .floating
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary,.ignoresCycle]
        appearance = NSAppearance(named:.aqua)
        contentView = surface
        if #available(macOS 26, *) {
            let glass = NSGlassEffectView()
            glass.style = .regular
            glass.cornerRadius = radius
            backdrop = glass
        } else {
            let blur = NSVisualEffectView()
            blur.material = .popover
            blur.blendingMode = .behindWindow
            blur.state = .active
            blur.wantsLayer = true
            blur.layer?.cornerRadius = radius
            blur.layer?.masksToBounds = true
            backdrop = blur
        }
        surface.wantsLayer = true
        surface.layer?.backgroundColor = NSColor.clear.cgColor
    }

    private(set) var backdrop = NSView()

    private func button(at point: NSPoint) -> NSButton? {
        var view = contentView?.hitTest(point)
        while let current = view {
            if let button = current as? NSButton { return button }
            view = current.superview
        }
        return nil
    }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .mouseMoved,.scrollWheel,.leftMouseDown,.leftMouseDragged,.leftMouseUp,.rightMouseDown: activity()
        default: break
        }
        let local = event.locationInWindow
        let point = convertPoint(toScreen:local)
        switch event.type {
        case .leftMouseDown:
            var hit = contentView?.hitTest(local)
            while let view = hit {
                if view is NSScroller { super.sendEvent(event); return }
                hit = view.superview
            }
            down = point
            pressed = button(at:local)
            gesture = dragTarget(local,pressed)
            pressed?.highlight(true)
        case .leftMouseDragged where down != nil:
            guard let start = down else { return }
            let delta = NSPoint(x:point.x-start.x,y:point.y-start.y)
            if !dragging && hypot(delta.x,delta.y) >= 4 {
                dragging = true
                pressed?.highlight(false)
                if case .panel = gesture { beganDrag() }
                NSCursor.closedHand.push()
            }
            if dragging {
                switch gesture {
                case .panel: moveDrag(delta)
                case .row(let id): reorder(id,event,false)
                case .none: break
                }
            }
        case .leftMouseUp where down != nil:
            down = nil
            let click = pressed
            click?.highlight(false)
            pressed = nil
            if dragging {
                dragging = false
                NSCursor.pop()
                switch gesture {
                case .panel: endDrag(point)
                case .row(let id): reorder(id,event,true)
                case .none: break
                }
            } else if let click, click === button(at:local) { click.performClick(nil) }
        default: super.sendEvent(event)
        }
    }
}

private final class RailButton: NSButton {
    private let invoke: () -> Void
    var entered: (() -> Void)?
    var exited: (() -> Void)?
    private var tracking: NSTrackingArea?
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard tracking == nil else { return }
        let area = NSTrackingArea(rect:.zero,options:[.activeAlways,.inVisibleRect,.mouseEnteredAndExited],owner:self)
        addTrackingArea(area)
        tracking = area
    }
    override func mouseEntered(with event:NSEvent) { entered?() }
    override func mouseExited(with event:NSEvent) { exited?() }
    func mark(_ selected:Bool) {
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.backgroundColor = selected ? NSColor.controlAccentColor.withAlphaComponent(0.19).cgColor : nil
    }
    init(_ label: String, action: @escaping () -> Void) {
        invoke = action
        super.init(frame:.zero)
        title = ""
        isBordered = false
        setButtonType(.momentaryChange)
        focusRingType = .none
        setAccessibilityLabel(label)
        target = self
        self.action = #selector(run)
    }
    required init?(coder:NSCoder) { fatalError() }
    override func acceptsFirstMouse(for event:NSEvent?) -> Bool { true }
    @objc private func run() { invoke() }
}

private final class SlotMenuItem: NSMenuItem {
    private let choose: () -> Void
    init(_ title:String, choose:@escaping () -> Void) {
        self.choose = choose
        super.init(title:title,action:#selector(selectSlot),keyEquivalent:"")
        target = self
    }
    required init(coder:NSCoder) { fatalError() }
    @objc private func selectSlot() { choose() }
}

@MainActor final class EdgeRail: NSObject, NSPopoverDelegate {
    private let state: State
    private let window = PassivePanel("Swallow window rail",radius:13)
    private let handle = NSImageView()
    private var restingFrame = NSRect.zero
    private var expandedFrame = NSRect.zero
    private var pose = RailMotion.Pose(.zero)
    private var motion: RailMotion?
    private var began: CFTimeInterval = 0
    private var transition: CADisplayLink?
    private let contents = FlippedList()
    private let scroll = NSScrollView()
    private let rows = FlippedList()
    private let footer = FlippedList()
    private weak var agentAccess:CanvasAgentAccess?
    private var resetCopy:DispatchWorkItem?
    private lazy var copyPrompt:RailButton = {
        let button=RailButton("Copy agent setup prompt") { [weak self] in self?.copyAgentPrompt() }
        button.identifier=NSUserInterfaceItemIdentifier("rail-copy-agent-prompt")
        button.title="Copy agent setup prompt"
        button.font = .systemFont(ofSize:12,weight:.medium)
        button.image=NSImage(systemSymbolName:"doc.on.doc",accessibilityDescription:nil)?.withSymbolConfiguration(.init(pointSize:12,weight:.medium))
        button.imagePosition = .imageLeading
        button.toolTip="Paste into Codex, Claude Code or another local agent"
        button.entered={ [weak button] in button?.mark(true) }
        button.exited={ [weak button] in button?.mark(false) }
        return button
    }()

    private func copyAgentPrompt() {
        guard agentAccess?.copySetupPrompt()==true else { return }
        copyPrompt.title="Copied · Paste into your agent"
        resetCopy?.cancel()
        let reset=DispatchWorkItem { [weak self] in self?.copyPrompt.title="Copy agent setup prompt" }
        resetCopy=reset
        DispatchQueue.main.asyncAfter(deadline:.now()+2,execute:reset)
    }
    private let insertionLine = NSView()
    private let pairPreview = NSView()
    private var dwellTarget: String?
    private var pairDwell: DispatchWorkItem?
    private var firstChordWindow: Entry?
    private var firstWasSingle = false
    private var reordering = false
    private var keepOpen = false
    private var idleTimer: Timer?
    private var budgetPopover: NSPopover?
    private lazy var holdButton = RailButton("Keep rail open") { [weak self] in
        guard let self else { return }
        keepOpen.toggle()
        resetIdleTimer()
        hoverWork?.cancel()
        updateHoldButton()
        if !keepOpen { hover(window.frame.contains(NSEvent.mouseLocation)) }
    }
    private(set) var guide: ShortcutPanel?
    private var guideFirst: Int?
    private lazy var shortcuts = RailButton("Keyboard shortcuts") { [weak self] in self?.toggleGuide() }
    private var edge: RailEdge
    private var fraction: Double
    private var display: String?
    private let defaults: UserDefaults
    private var ordered: [State.WindowRow] = []
    private var rowKey = ""
    private var budgetKey = ""
    private var budgetValues: [BudgetProvider:(value:NSTextField, reset:NSTextField)] = [:]
    private var hoverWork: DispatchWorkItem?
    private var choosingSlot = false
    private var dragOrigin: NSPoint?
    private var holdCollapsedUntilExit = false
    private var awaitingPointerEntry = false
    private(set) var selectedID: String?
    private var keyboardOpened = false
    private let pitch: CGFloat = 28
    private let cardWidth: CGFloat = 244
    private let margin: CGFloat = 7
    var previewingPair: Bool { pairPreview.superview != nil }
    var budgetDetailsVisible: Bool { budgetPopover?.isShown == true }
    var isVisible: Bool { window.isVisible }
    var number: Int { window.windowNumber }
    var detailsChanged: () -> Void = {}
    private(set) var detailsVisible = false

    init(state:State,defaults:UserDefaults = .standard,agentAccess:CanvasAgentAccess? = nil) {
        self.agentAccess=agentAccess
        self.state = state
        self.defaults = defaults
        edge = defaults.string(forKey:"railEdge").flatMap(RailEdge.init) ?? .right
        fraction = defaults.object(forKey:"railFraction") as? Double ?? 0.5
        display = defaults.string(forKey:"railScreen")
        super.init()
        shortcuts.identifier = NSUserInterfaceItemIdentifier("rail-shortcuts")
        shortcuts.image = NSImage(systemSymbolName:"keyboard",accessibilityDescription:nil)?.withSymbolConfiguration(.init(pointSize:13,weight:.medium))
        shortcuts.imagePosition = .imageOnly
        shortcuts.contentTintColor = .secondaryLabelColor
        shortcuts.toolTip = "Keyboard shortcuts · Tap left ⌘ then ?"
        handle.image = NSImage(named:"SwallowMark")
        handle.imageScaling = .scaleProportionallyUpOrDown
        handle.identifier = NSUserInterfaceItemIdentifier("swallow-bird")
        handle.setAccessibilityElement(true)
        handle.setAccessibilityLabel("Swallow. Hover or tap either Command key to show windows. Press a number to switch, or after a Command tap, hold Shift and press two numbers to split. Option-Space starts Tear Off.")
        window.surface.clipsToBounds = true
        contents.wantsLayer = true
        window.surface.addSubview(window.backdrop)
        window.surface.addSubview(contents)
        window.surface.addSubview(handle)
        contents.addSubview(shortcuts)
        contents.addSubview(holdButton)
        holdButton.identifier = NSUserInterfaceItemIdentifier("rail-keep-open")
        holdButton.imagePosition = .imageOnly
        updateHoldButton()
        let header = label("Windows",size:12,weight:.semibold)
        header.frame = NSRect(x:margin+5,y:8,width:150,height:18)
        contents.addSubview(header)
        scroll.drawsBackground = false
        scroll.scrollerStyle = .overlay
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = rows
        contents.addSubview(scroll)
        contents.addSubview(footer)
        window.surface.hover = { [weak self] in self?.hover($0) }
        window.activity = { [weak self] in self?.resetIdleTimer() }
        insertionLine.wantsLayer = true
        insertionLine.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        insertionLine.layer?.cornerRadius = 1
        window.dragTarget = { [weak self] local,button in
            guard let self else { return .none }
            if !detailsVisible { return .panel }
            if let button {
                guard button.superview === rows, let id = button.identifier?.rawValue,
                      ordered.contains(where:{ $0.entry.id == id }) else { return .none }
                return .row(id)
            }
            return contents.convert(local,from:nil).y < 32 ? .panel : .none
        }
        window.reorder = { [weak self] id,event,finished in
            self?.dragRow(id,event:event,finished:finished)
        }
        window.beganDrag = { [weak self] in
            guard let self else { return }
            closeGuide()
            hoverWork?.cancel()
            finishTransition()
            dragOrigin = window.frame.origin
        }
        window.moveDrag = { [weak self] delta in
            guard let self, let start = dragOrigin else { return }
            window.setFrameOrigin(NSPoint(x:start.x+delta.x,y:start.y+delta.y))
        }
        window.endDrag = { [weak self] point in
            self?.dragOrigin = nil
            self?.snap(at:point)
            if let self { holdCollapsedUntilExit = window.frame.contains(point) }
        }
    }

    private func dragRow(_ id:String,event:NSEvent,finished:Bool) {
        guard detailsVisible else { return }
        if !reordering { finishTransition() }
        reordering = true
        hoverWork?.cancel()
        let location = event.locationInWindow
        let inside = scroll.contentView.bounds.contains(scroll.contentView.convert(location,from:nil))
        if inside && !finished { _ = rows.autoscroll(with:event) }
        let y = rows.convert(location,from:nil).y
        let boundary = min(ordered.count,max(0,Int(floor(y/pitch + 0.5))))
        let index = Int(floor(y/pitch))
        let offset = y-CGFloat(index)*pitch
        let hit = inside && ordered.indices.contains(index) && offset > 6 && offset < pitch-6 ? ordered[index] : nil
        let target = hit.flatMap { row -> String? in
            guard row.entry.id != id, row.entry.element != nil, row.entry.pin != nil,
                  row.pinKey.flatMap({ state.pins[$0]?.companionKey }) == nil,
                  let source = ordered.first(where:{ $0.entry.id == id }), source.entry.element != nil, source.entry.pin != nil,
                  source.pinKey.flatMap({ state.pins[$0]?.companionKey }) == nil else { return nil }
            return row.entry.id
        }
        let save = target != nil && target == dwellTarget && pairPreview.superview != nil
        if finished {
            clearPairPreview()
            insertionLine.removeFromSuperview()
            reordering = false
            if save, let target { state.savePair(targetID:target,sourceID:id) }
            else if inside { state.moveWindow(id,before:boundary < ordered.count ? ordered[boundary].entry.id : nil) }
            update()
            hover(window.frame.contains(window.convertPoint(toScreen:location)))
        } else if inside {
            if dwellTarget != target {
                clearPairPreview()
                if let target {
                    dwellTarget = target
                    let work = DispatchWorkItem { [weak self] in self?.showPairPreview(target:target,source:id) }
                    pairDwell = work
                    DispatchQueue.main.asyncAfter(deadline:.now()+0.40,execute:work)
                }
            }
            if pairPreview.superview != nil { return }
            if insertionLine.superview == nil { rows.addSubview(insertionLine) }
            insertionLine.frame = NSRect(x:4,y:min(rows.bounds.height-2,max(0,CGFloat(boundary)*pitch-1)),
                                         width:max(0,rows.bounds.width-8),height:2)
        } else { clearPairPreview(); insertionLine.removeFromSuperview() }
    }

    private func clearPairPreview() {
        pairDwell?.cancel()
        pairDwell = nil
        dwellTarget = nil
        pairPreview.removeFromSuperview()
    }

    private func showPairPreview(target:String,source:String) {
        guard reordering, dwellTarget == target, let index = ordered.firstIndex(where:{ $0.entry.id == target }),
              let right = ordered.first(where:{ $0.entry.id == source }) else { return }
        insertionLine.removeFromSuperview()
        pairPreview.frame = NSRect(x:2,y:CGFloat(index)*pitch+1,width:rows.bounds.width-4,height:pitch-2)
        pairPreview.wantsLayer = true
        pairPreview.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        pairPreview.layer?.borderColor = NSColor.controlAccentColor.cgColor
        pairPreview.layer?.borderWidth = 1
        pairPreview.layer?.cornerRadius = 7
        pairPreview.subviews.forEach { $0.removeFromSuperview() }
        let left = ordered[index].entry
        addPairLabels([(left.name,left.icon),(right.entry.name,right.entry.icon)],in:pairPreview)
        rows.addSubview(pairPreview)
    }

    private func addPairLabels(_ items:[(String,NSImage?)],in view:NSView) {
        let half = view.bounds.width/2
        let divider = NSBox(frame:NSRect(x:half,y:4,width:1,height:view.bounds.height-8))
        divider.boxType = .separator
        view.addSubview(divider)
        for (i,item) in items.enumerated() {
            let x = CGFloat(i)*half+4
            var inset: CGFloat = 0
            if let image = item.1 {
                let icon = NSImageView(frame:NSRect(x:x,y:(view.bounds.height-15)/2,width:15,height:15))
                icon.image = image
                view.addSubview(icon)
                inset = 18
            }
            let title = label(item.0,size:10.5,weight:.medium)
            title.frame = NSRect(x:x+inset,y:(view.bounds.height-16)/2,width:half-8-inset,height:16)
            view.addSubview(title)
        }
    }

    private func updateHoldButton() {
        let title = keepOpen ? "Return to auto-hide" : "Keep rail open"
        holdButton.toolTip = title
        holdButton.setAccessibilityLabel(title)
        holdButton.setAccessibilityValue(keepOpen ? 1 : 0)
        holdButton.image = NSImage(systemSymbolName:keepOpen ? "lock.fill" : "lock.open",accessibilityDescription:nil)?.withSymbolConfiguration(.init(pointSize:12,weight:.medium))
        holdButton.contentTintColor = keepOpen ? .controlAccentColor : .secondaryLabelColor
        holdButton.mark(keepOpen)
    }

    private let idleInterval: TimeInterval = 10
    private func resetIdleTimer() {
        guard detailsVisible, !keepOpen, guide == nil else {
            idleTimer?.invalidate()
            idleTimer = nil
            return
        }
        if let idleTimer {
            idleTimer.fireDate = Date(timeIntervalSinceNow:idleInterval)
            return
        }
        idleTimer = Timer.scheduledTimer(withTimeInterval:idleInterval,repeats:false) { [weak self] _ in
            MainActor.assumeIsolated { self?.closeIfIdle() }
        }
    }

    private func closeIfIdle() {
        idleTimer = nil
        guard detailsVisible, !keepOpen else { return }
        guard guide == nil, dragOrigin == nil, !reordering, !choosingSlot, budgetPopover == nil else {
            resetIdleTimer()
            return
        }
        toggleFromKeyboard()
    }

    private func hover(_ entering:Bool) {
        if entering { resetIdleTimer() }
        guard guide == nil else { return }
        hoverWork?.cancel()
        if awaitingPointerEntry {
            guard entering, window.frame.contains(NSEvent.mouseLocation) else { return }
            awaitingPointerEntry = false
        }
        if holdCollapsedUntilExit {
            guard !window.frame.contains(NSEvent.mouseLocation) else { return }
            holdCollapsedUntilExit = false
        }
        guard window.isVisible, dragOrigin == nil, !reordering, !choosingSlot, !keepOpen, budgetPopover == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, window.isVisible, dragOrigin == nil, !reordering, !choosingSlot, !keepOpen, budgetPopover == nil else { return }
            setExpanded(window.frame.contains(NSEvent.mouseLocation))
        }
        hoverWork = work
        DispatchQueue.main.asyncAfter(deadline:.now() + (entering ? 0.10 : 0.22),execute:work)
    }

    func toggleGuide(canvas:NSRect? = nil) {
        if guide != nil { closeGuide(); return }
        if let area = canvas {
            let panel = ShortcutPanel(availableHeight:area.height-100) { [weak self] in self?.closeGuide() }
            guide = panel
            panel.setFrameOrigin(NSPoint(x:area.maxX-panel.frame.width-18,y:area.maxY-panel.frame.height-70))
            panel.orderFrontRegardless()
            return
        }
        guard window.isVisible, !reordering, !choosingSlot, dragOrigin == nil,
              let area = window.screen?.visibleFrame else { return }
        budgetPopover?.performClose(nil)
        hoverWork?.cancel()
        setExpanded(true,animated:false)
        let panel = ShortcutPanel(availableHeight:area.height-16) { [weak self] in self?.closeGuide() }
        guide = panel
        resetIdleTimer()
        panel.setFrameOrigin(ShortcutPanel.origin(rail:expandedFrame,edge:edge,size:panel.frame.size,
                                                 area:area.insetBy(dx:6,dy:6)))
        shortcuts.mark(true)
        panel.orderFrontRegardless()
    }

    func closeGuide() {
        guard let guide else { return }
        guide.orderOut(nil)
        self.guide = nil
        resetIdleTimer()
        guideFirst = nil
        shortcuts.mark(false)
        if detailsVisible {
            keyboardOpened = false
            awaitingPointerEntry = false
            hover(window.frame.contains(NSEvent.mouseLocation))
        }
    }

    var beforeWindowSwitch: () -> Void = {}
    var acceptingCanvasKeys:Bool { keyboardOpened || detailsVisible }
    func toggleOverCanvas() {
        if acceptingCanvasKeys { hide(); return }
        window.orderFrontRegardless()
        openFromKeyboard()
    }

    func toggleFromKeyboard() {
        if guide != nil { openFromKeyboard(); return }
        guard detailsVisible || keyboardOpened else { openFromKeyboard(); return }
        guard window.isVisible, !reordering, dragOrigin == nil, !choosingSlot else { return }
        budgetPopover?.performClose(nil)
        hoverWork?.cancel()
        if keepOpen { keepOpen = false; updateHoldButton() }
        holdCollapsedUntilExit = restingFrame.contains(NSEvent.mouseLocation)
        awaitingPointerEntry = false
        setExpanded(false)
    }

    func openFromKeyboard() {
        guard window.isVisible, !reordering, dragOrigin == nil, !choosingSlot else { return }
        budgetPopover?.performClose(nil)
        hoverWork?.cancel()
        holdCollapsedUntilExit = false
        awaitingPointerEntry = !expandedFrame.contains(NSEvent.mouseLocation)
        keyboardOpened = true
        if !detailsVisible { selectedID = ordered.first?.entry.id }
        // Accept keys in the event tap before doing any layout. A fast choice skips drawing the rail.
        DispatchQueue.main.async { [weak self] in
            guard let self, keyboardOpened, window.isVisible else { return }
            setExpanded(true,animated:false)
        }
    }

    func releaseKeyboardOnOutsideClick() {
        if let guide {
            if guide.frame.contains(NSEvent.mouseLocation) { return }
            if !window.isVisible || !window.frame.contains(NSEvent.mouseLocation) { closeGuide() }
        }
        guard keyboardOpened, !window.frame.contains(NSEvent.mouseLocation) else { return }
        keyboardOpened = false
        awaitingPointerEntry = false
        if !keepOpen { setExpanded(false) }
    }

    func handleKey(_ key:RailKey, global:Bool) -> Bool {
        guard window.isVisible, !reordering, dragOrigin == nil, !choosingSlot, budgetPopover == nil else { return false }
        if !global && !keyboardOpened {
            guard detailsVisible, window.frame.contains(NSEvent.mouseLocation) else { return false }
        }
        resetIdleTimer()
        let destination: Entry
        switch key {
        case .canvas, .guide, .tab: return false // Handled by the coordinator even when the rail is locked.
        case .back:
            guide?.lights.flash(.back)
            finishKeyboardSelection()
            DispatchQueue.main.async { [self] in beforeWindowSwitch(); state.goBack() }
            return true
        case .alongside:
            guard keyboardOpened, let chosen = firstChordWindow, !firstWasSingle else { return false }
            firstChordWindow = nil
            if let guideFirst { guide?.lights.flash(.alongside,numbers:[guideFirst]) }
            finishKeyboardSelection()
            DispatchQueue.main.async { [state] in
                guard let current = state.recordFocus(), current.id != chosen.id,
                      let other = state.windows.first(where:{ $0.id == chosen.id }) else { return }
                self.beforeWindowSwitch()
                state.tile(current,other,leftAlreadyRaised:true)
            }
            return true
        case .selectLeft(let digit):
            guard keyboardOpened, let row = ordered.first(where:{ $0.slot == digit }),
                  let first = state.windows.first(where:{ $0.id == row.entry.id }) else { return false }
            firstChordWindow = first
            guideFirst = digit
            guide?.lights.flash(.alongside,numbers:[digit])
            firstWasSingle = false
            mark(row.entry.id)
            if let button = button(for:row.entry.id) { button.scrollToVisible(button.bounds) }
            return true
        case .split(let digit):
            guard global || keyboardOpened, let first = firstChordWindow, let row = ordered.first(where:{ $0.slot == digit }),
                  let second = state.windows.first(where:{ $0.id == row.entry.id }), first.id != second.id else { return false }
            if let guideFirst { guide?.lights.flash(global ? .directSplit : .split,numbers:[guideFirst,digit]) }
            let raised = firstWasSingle
            finishKeyboardSelection()
            DispatchQueue.main.async { [self] in beforeWindowSwitch(); state.tile(first,second,leftAlreadyRaised:raised) }
            return true
        case .slot(let digit):
            guard let row = ordered.first(where:{ $0.slot == digit }) else { return false }
            guideFirst = digit
            guide?.lights.flash(global ? .direct : .slot,numbers:[digit])
            firstWasSingle = row.entry.pairLabels == nil
            firstChordWindow = global ? state.windows.first(where:{ $0.id == row.entry.id }) : nil
            destination = row.entry
        case .move(let delta):
            guard moveSelection(delta) else { return false }
            guide?.lights.flash(delta < 0 ? .up : .down)
            return true
        case .confirm:
            guard let row = ordered.first(where:{ $0.entry.id == selectedID }) else { return false }
            guide?.lights.flash(.confirm)
            destination = row.entry
        case .cancel:
            toggleFromKeyboard()
            return true
        }
        // Disarm the queued reveal now. Focus the selected window before
        // doing any collapse layout, outside the keyboard event callback.
        keyboardOpened = false
        awaitingPointerEntry = false
        DispatchQueue.main.async { [self] in
            beforeWindowSwitch()
            state.open(destination)
            if !keyboardOpened { finishKeyboardSelection() }
        }
        return true
    }

    func moveSelection(_ delta:Int) -> Bool {
        guard !ordered.isEmpty else { return false }
        let index = ordered.firstIndex(where:{ $0.entry.id == selectedID }) ?? 0
        let id = ordered[(index + delta + ordered.count) % ordered.count].entry.id
        mark(id)
        if let row = button(for:id) { row.scrollToVisible(row.bounds) }
        return true
    }

    private func finishKeyboardSelection() {
        guard detailsVisible || keyboardOpened else { return }
        keyboardOpened = false
        awaitingPointerEntry = false
        holdCollapsedUntilExit = restingFrame.contains(NSEvent.mouseLocation)
        if !keepOpen { setExpanded(false,animated:false) }
    }

    func setExpanded(_ value:Bool,animated:Bool = true) {
        if !value { keyboardOpened = false }
        guard detailsVisible != value || (!animated && transition != nil) else { return }
        detailsVisible = value
        resetIdleTimer()
        if !keyboardOpened { mark(value ? ordered.first?.entry.id : nil) }
        else { mark(selectedID) }
        let animate = animated && window.isVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if animate {
            if transition == nil {
                let link = window.displayLink(target:self, selector:#selector(advance(_:)))
                transition = link
                link.add(to:.main,forMode:.common)
            }
        } else {
            stopTransition()
        }
        update()
        detailsChanged()
    }

    private func stopTransition() {
        transition?.invalidate()
        transition = nil
        motion = nil
    }

    private var destination: NSRect { detailsVisible ? expandedFrame : restingFrame }

    private func finishTransition() {
        guard transition != nil else { return }
        stopTransition()
        pose = RailMotion.Pose(destination)
        layoutSurface()
    }

    @objc private func advance(_ link: CADisplayLink) {
        guard link === transition else { return }
        guard let motion else { finishTransition(); return }
        let elapsed = link.targetTimestamp - began
        if elapsed >= motion.duration { finishTransition(); return }
        pose = motion.sample(elapsed)
        layoutSurface()
    }

    private func layoutSurface() {
        // Keep the input region tight and commit glass, glyph and content together.
        let rect = pose.frame
        let frame = NSRect(x:rect.minX.rounded(),y:rect.minY.rounded(),
                           width:rect.maxX.rounded()-rect.minX.rounded(),
                           height:rect.maxY.rounded()-rect.minY.rounded())
        let t = max(0,min(1,(rect.width-restingFrame.width)/(expandedFrame.width-restingFrame.width)))
        let reveal = min(1,max(0,(t-0.34)/0.6))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if window.frame != frame { window.setFrame(frame,display:false) }
        window.backdrop.frame = window.surface.bounds
        let radius = min(frame.height/2,13 + 6*t + 8*sin(.pi*t))
        if #available(macOS 26,*), let glass = window.backdrop as? NSGlassEffectView {
            glass.cornerRadius = radius
        } else { window.backdrop.layer?.cornerRadius = radius }
        handle.frame = NSRect(x:restingFrame.midX-frame.minX-13,y:frame.maxY-restingFrame.midY-13,width:26,height:26)
        handle.alphaValue = max(0,1-t/0.55)
        handle.isHidden = handle.alphaValue == 0
        // The text stays at its final screen position as the glass reveals it.
        contents.frame = NSRect(x:expandedFrame.minX-frame.minX,y:frame.maxY-expandedFrame.maxY,
                                width:expandedFrame.width,height:expandedFrame.height)
        contents.alphaValue = reveal*reveal*(3-2*reveal)
        contents.isHidden = reveal == 0
        if window.hasShadow != (t > 0) { window.hasShadow = t > 0 }
    }

    private func screenID(_ screen:NSScreen) -> String? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.stringValue
    }

    func snap(at point:NSPoint) {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? window.screen ?? NSScreen.main else { return }
        let area = screen.visibleFrame
        let distances: [(RailEdge,CGFloat)] = [(.left,abs(point.x-area.minX)),(.right,abs(point.x-area.maxX)),(.bottom,abs(point.y-area.minY))]
        edge = distances.min { $0.1 < $1.1 }!.0
        fraction = edge == .bottom ? (point.x-area.minX)/area.width : (point.y-area.minY)/area.height
        fraction = min(1,max(0,fraction))
        display = screenID(screen)
        defaults.set(edge.rawValue,forKey:"railEdge")
        defaults.set(fraction,forKey:"railFraction")
        defaults.set(display,forKey:"railScreen")
        hoverWork?.cancel()
        if detailsVisible && !keepOpen { setExpanded(false) } else { update() }
    }

    func show() { if keepOpen { setExpanded(true) }; update(); if !window.isVisible { window.orderFrontRegardless() } }
    func hide() { clearPairPreview(); awaitingPointerEntry = false; reordering = false; insertionLine.removeFromSuperview(); budgetPopover?.performClose(nil); hoverWork?.cancel(); window.orderOut(nil); setExpanded(false,animated:false) }

    private func label(_ value:String,size:CGFloat,weight:NSFont.Weight = .regular,secondary:Bool = false) -> NSTextField {
        let field = NSTextField(labelWithString:value)
        field.font = .systemFont(ofSize:size,weight:weight)
        field.textColor = secondary ? .secondaryLabelColor : .labelColor
        field.lineBreakMode = .byTruncatingTail
        field.maximumNumberOfLines = 1
        return field
    }

    func update() {
        guard dragOrigin == nil, !reordering, let screen = NSScreen.screens.first(where:{ screenID($0) == display }) ?? NSScreen.main else { return }
        let area = screen.visibleFrame
        let bottom = edge == .bottom
        ordered = state.numbered
        if detailsVisible && !ordered.contains(where:{ $0.entry.id == selectedID }) { mark(ordered.first?.entry.id) }
        let budgets = BudgetProvider.allCases.filter { state.usage[$0.rawValue] != nil }
        let budgetHeight = CGFloat(max(1,budgets.count))*22 + 36
        let requestHeight: CGFloat = 38
        let documentHeight = CGFloat(state.railNotifications.count) * requestHeight
        let waitingHeight = min(documentHeight, max(requestHeight, floor(area.height / (4 * requestHeight)) * requestHeight))
        let footerHeight = budgetHeight + (agentAccess == nil ? 0 : 34) + (state.railNotifications.isEmpty ? 0 : 22 + waitingHeight + 4)
            + (state.returnWindow == nil ? 0 : 29) + (state.tripNotice.isEmpty ? 0 : 20)
        let listHeight = min(pitch*CGFloat(ordered.count),max(pitch,area.height-footerHeight-42))
        let cardHeight = 32 + listHeight + footerHeight
        let tile: CGFloat = 36
        let bounds = area.insetBy(dx:5,dy:5)
        func origin(_ size:NSSize) -> NSPoint {
            let x = bottom ? min(bounds.maxX-size.width,max(bounds.minX,area.minX+area.width*fraction-size.width/2))
                           : edge == .left ? bounds.minX : bounds.maxX-size.width
            let y = bottom ? bounds.minY : min(bounds.maxY-size.height,max(bounds.minY,area.minY+area.height*fraction+tile/2-size.height))
            return NSPoint(x:x.rounded(),y:y.rounded())
        }
        let restingSize = NSSize(width:tile,height:tile)
        let expandedSize = NSSize(width:cardWidth,height:cardHeight)
        restingFrame = NSRect(origin:origin(restingSize),size:restingSize)
        expandedFrame = NSRect(origin:origin(expandedSize),size:expandedSize)
        if let guide, window.isVisible {
            let point = ShortcutPanel.origin(rail:expandedFrame,edge:edge,size:guide.frame.size,area:bounds)
            if guide.frame.origin != point { guide.setFrameOrigin(point) }
        }
        if transition == nil {
            pose = RailMotion.Pose(destination)
        } else if motion?.target != destination {
            // A budget or window update can change the endpoint mid-flight.
            motion = RailMotion(start:pose,target:destination,opening:detailsVisible)
            began = CACurrentMediaTime()
        }
        layoutSurface()
        guard detailsVisible else { return }
        holdButton.frame = NSRect(x:cardWidth-65,y:3,width:28,height:26)
        shortcuts.frame = NSRect(x:cardWidth-36,y:3,width:28,height:26)
        scroll.frame = NSRect(x:margin,y:32,width:cardWidth-2*margin,height:listHeight)
        footer.frame = NSRect(x:0,y:32+listHeight,width:cardWidth,height:footerHeight)
        let docHeight = CGFloat(ordered.count) * pitch
        scroll.hasVerticalScroller = docHeight > listHeight
        let gutter = docHeight > listHeight ? NSScroller.scrollerWidth(for:.regular,scrollerStyle:.legacy) + 4 : 0
        let key = ordered.map { "\($0.entry.id):\($0.entry.name):\($0.slot ?? -1):\($0.pinKey != nil)" }.joined(separator:"\n") + edge.rawValue + "\(gutter)"
        if key != rowKey {
            rowKey = key
            let offset = scroll.contentView.bounds.origin
            rows.subviews.forEach { $0.removeFromSuperview() }
            rows.frame.size = NSSize(width:scroll.contentSize.width,height:CGFloat(ordered.count)*pitch)
            for (i,item) in ordered.enumerated() {
                let b = RailButton(item.entry.name) { [weak self] in
                    guard let self, let row = self.ordered.first(where:{ $0.entry.id == item.entry.id }) else { return }
                    self.beforeWindowSwitch()
                    self.state.open(row.entry)
                }
                b.identifier = NSUserInterfaceItemIdentifier(item.entry.id)
                b.setAccessibilityHelp(item.entry.detail)
                let pinWidth: CGFloat = 24
                let rowWidth = rows.frame.width - gutter - pinWidth
                b.frame = NSRect(x:0,y:CGFloat(i)*pitch,width:rowWidth,height:pitch)
                if let labels = item.entry.pairLabels {
                    let names = NSView(frame:NSRect(x:2,y:0,width:rowWidth-34,height:pitch))
                    addPairLabels(labels,in:names)
                    b.addSubview(names)
                    b.toolTip = labels.map { $0.0 }.joined(separator:"  |  ")
                } else {
                    let image = NSImageView(frame:NSRect(x:edge == .right ? rowWidth-23 : 4,y:4,width:20,height:20))
                    let asleep = item.entry.element == nil
                    let appURL = asleep ? item.entry.pin.flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier:$0.bundle) } : nil
                    image.image = item.entry.icon ?? appURL.map { NSWorkspace.shared.icon(forFile:$0.path) } ?? NSImage(systemSymbolName:"macwindow",accessibilityDescription:nil)
                    if asleep {
                        image.alphaValue = 0.62
                        b.toolTip = item.entry.detail
                        let moon = NSImageView(frame:NSRect(x:edge == .right ? rowWidth-72 : rowWidth-44,y:8,width:12,height:12))
                        moon.image = NSImage(systemSymbolName:"moon.zzz",accessibilityDescription:"Closed")
                        moon.contentTintColor = .secondaryLabelColor
                        b.addSubview(moon)
                    }
                    image.imageScaling = .scaleProportionallyDown
                    b.addSubview(image)
                    let title = label(item.entry.name,size:12)
                    let titleX: CGFloat = edge == .right ? 5 : 31
                    title.frame = NSRect(x:titleX,y:(pitch-18)/2,width:rowWidth-66-(asleep ? 16 : 0),height:18)
                    b.addSubview(title)
                }
                if let slot = item.slot {
                    let shortcut = label(String(slot),size:11,weight:.medium,secondary:true)
                    shortcut.alignment = .right
                    shortcut.frame = NSRect(x:edge == .right && item.entry.pairLabels == nil ? rowWidth-57 : rowWidth-30,y:(pitch-16)/2,width:26,height:16)
                    b.addSubview(shortcut)
                }
                b.entered = { [weak self] in self?.mark(item.entry.id) }
                b.mark(selectedID == item.entry.id)
                rows.addSubview(b)
                guard item.entry.pin != nil else { continue }
                let pinned = item.pinKey != nil
                let paired = item.pinKey.flatMap { state.pins[$0]?.companionKey } != nil
                let hint = paired ? "Separate window pair" : pinned ? "Unpin " + item.entry.name : "Pin " + item.entry.name
                let pin = RailButton(hint) { [weak self] in self?.togglePin(for:item.entry.id) }
                pin.identifier = NSUserInterfaceItemIdentifier("pin-button-" + item.entry.id)
                pin.toolTip = hint + (item.slot.map { " · Right ⌘" + String($0) } ?? " to a shortcut…")
                pin.image = NSImage(systemSymbolName:paired ? "rectangle.split.2x1" : pinned ? "pin.fill" : "pin",accessibilityDescription:nil)?
                    .withSymbolConfiguration(.init(pointSize:12,weight:.medium))
                pin.imagePosition = .imageOnly
                pin.contentTintColor = pinned ? .controlAccentColor : .secondaryLabelColor
                pin.frame = NSRect(x:rowWidth,y:b.frame.minY,width:pinWidth,height:pitch)
                rows.addSubview(pin)
            }
            scroll.contentView.scroll(to:offset)
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        let metrics = budgets.map(\.rawValue).joined() + String(state.finishedReadingUsage)
        let footerKey = ([metrics, String(Double(waitingHeight)), state.returnWindow?.title ?? "", state.tripNotice] +
                         state.railNotifications.flatMap { [$0.id,$0.name,$0.requestLabel] }).joined(separator:"\u{1f}")
        if footerKey != budgetKey {
            budgetKey = footerKey
            budgetValues.removeAll()
            footer.subviews.forEach { $0.removeFromSuperview() }
            let rule = NSBox(frame:NSRect(x:12,y:3,width:cardWidth-24,height:1))
            rule.boxType = .separator
            footer.addSubview(rule)
            let heading = labelAt("Budget left",x:12,width:150,size:10,secondary:true)
            heading.frame.origin.y = 9
            heading.identifier = NSUserInterfaceItemIdentifier("budget-heading")
            footer.addSubview(heading)
            if !budgets.isEmpty {
                let resetHeading = labelAt("Resets",x:cardWidth-58,width:46,size:10,secondary:true)
                resetHeading.frame.origin.y = heading.frame.origin.y
                resetHeading.alignment = .right
                footer.addSubview(resetHeading)
            }
            for (i,provider) in budgets.enumerated() {
                let row = budgetButton(provider.rawValue + " usage details",provider:provider,y:26 + CGFloat(i)*22)
                let icon = NSImageView(frame:NSRect(x:0,y:3,width:16,height:16))
                icon.image = state.budgetIcon(provider) ?? NSImage(systemSymbolName:"gauge.with.dots.needle.50percent",accessibilityDescription:nil)
                row.addSubview(icon)
                row.addSubview(labelAt(provider.rawValue,x:21,width:53,size:11))
                let value = labelAt("",x:76,width:cardWidth-146,size:12)
                let reset = labelAt("",x:cardWidth-64,width:40,size:11,secondary:true)
                budgetValues[provider] = (value,reset)
                value.alignment = .right
                reset.alignment = .right
                row.addSubview(value)
                row.addSubview(reset)
            }
            if budgets.isEmpty {
                let empty = label(state.finishedReadingUsage ? "No supported providers detected" : "Reading usage…",size:11,secondary:true)
                empty.frame = NSRect(x:12,y:29,width:cardWidth-24,height:16)
                footer.addSubview(empty)
            }
            var y = budgetHeight
            if !state.railNotifications.isEmpty {
                let heading = labelAt("Notifications",x:12,width:cardWidth-24,size:10,secondary:true)
                heading.frame.origin.y = y
                footer.addSubview(heading)
                y += 20
                let viewport = NSScrollView(frame:NSRect(x:8,y:y,width:cardWidth-16,height:waitingHeight))
                viewport.drawsBackground = false
                viewport.scrollerStyle = .overlay
                viewport.hasVerticalScroller = documentHeight > waitingHeight
                let list = FlippedList(frame:NSRect(x:0,y:0,width:viewport.contentSize.width,height:documentHeight))
                viewport.documentView = list
                footer.addSubview(viewport)
                for (i,item) in state.railNotifications.enumerated() {
                    let subtitle = item.agent.name + " · " + item.requestLabel
                    let button = RailButton(item.name + ", " + subtitle) { [weak self] in self?.state.visit(item) }
                    button.toolTip = item.name + "\n" + subtitle
                    button.frame = NSRect(x:0,y:CGFloat(i)*requestHeight,width:list.bounds.width,height:requestHeight)
                    let icon = NSImageView(frame:NSRect(x:5,y:11,width:16,height:16))
                    icon.image = state.applicationIcon(item.agent.bundle)
                        ?? NSImage(systemSymbolName:"bubble.left",accessibilityDescription:nil)
                    button.addSubview(icon)
                    let title = labelAt(item.name,x:29,width:button.frame.width-42,size:12)
                    title.frame.origin.y = 19
                    button.addSubview(title)
                    let detail = labelAt(subtitle,x:29,width:button.frame.width-42,size:10,secondary:true)
                    detail.frame.origin.y = 3
                    button.addSubview(detail)
                    button.entered = { [weak button] in button?.mark(true) }
                    button.exited = { [weak button] in button?.mark(false) }
                    list.addSubview(button)
                }
                y += waitingHeight + 6
            }
            if let origin = state.returnWindow {
                let title = "Return to " + origin.title
                let back = RailButton(title) { [weak self] in self?.state.returnFromConversation() }
                back.frame = NSRect(x:8,y:y,width:cardWidth-16,height:25)
                back.toolTip = title
                let icon = NSImageView(frame:NSRect(x:5,y:5,width:14,height:14))
                icon.image = NSImage(systemSymbolName:"arrow.uturn.backward",accessibilityDescription:nil)
                back.addSubview(icon)
                back.addSubview(labelAt(title,x:29,width:back.frame.width-33,size:11))
                back.entered = { [weak back] in back?.mark(true) }
                back.exited = { [weak back] in back?.mark(false) }
                footer.addSubview(back)
                y += 29
            }
            if !state.tripNotice.isEmpty {
                let message = labelAt(state.tripNotice,x:12,width:cardWidth-24,size:10,secondary:true)
                message.toolTip = state.tripNotice
                message.frame.origin.y = y
                footer.addSubview(message)
            }
            if agentAccess != nil {
                let separator=NSBox(frame:NSRect(x:12,y:footerHeight-34,width:cardWidth-24,height:1))
                separator.boxType = .separator
                footer.addSubview(separator)
                copyPrompt.frame=NSRect(x:8,y:footerHeight-31,width:cardWidth-16,height:26)
                footer.addSubview(copyPrompt)
            }
        }
        // Keep the popover anchor in place as reports change.
        let now = Date()
        for (provider,fields) in budgetValues {
            let (value,reset) = fields
            let sample = UsageWindow.overview(state.usage[provider.rawValue] ?? [],now:now)
            let countdown = sample?.compactReset(now:now) ?? ""
            if reset.stringValue != countdown { reset.stringValue = countdown }
            let stale = sample?.isLastKnown(at:now) == true
            let caption = sample.map { (stale ? "Last known · " : "") + "\($0.remaining)%" } ?? "Unavailable"
            if value.stringValue != caption {
                value.stringValue = caption
                value.font = .systemFont(ofSize:stale ? 10 : 12,weight:.medium)
                value.textColor = sample == nil || stale ? .secondaryLabelColor : .labelColor
            }
        }
    }

    private func labelAt(_ text:String,x:CGFloat,width:CGFloat,size:CGFloat,secondary:Bool = false) -> NSTextField {
        let field = label(text,size:size,weight:.medium,secondary:secondary)
        field.frame = NSRect(x:x,y:3,width:width,height:16)
        return field
    }

    private func budgetButton(_ name:String,provider:BudgetProvider,y:CGFloat) -> RailButton {
        let key = "budget-" + provider.rawValue
        let button = RailButton(name) { [weak self] in
            guard let self, let anchor = footer.subviews.first(where:{ $0.identifier?.rawValue == key }) else { return }
            showBudget(provider,at:anchor)
        }
        button.identifier = NSUserInterfaceItemIdentifier(key)
        button.toolTip = "Show " + provider.rawValue + " usage details"
        button.frame = NSRect(x:12,y:y,width:cardWidth-24,height:22)
        button.entered = { [weak button] in button?.mark(true) }
        button.exited = { [weak button] in button?.mark(false) }
        footer.addSubview(button)
        return button
    }

    private func showBudget(_ provider:BudgetProvider,at anchor:NSView) {
        closeGuide()
        budgetPopover?.performClose(nil)
        let details = RailBudgetDetails(state:state,provider:provider)
            .padding(16).frame(width:280)
        let content = NSHostingController(rootView:details)
        let height = min(content.view.fittingSize.height,(window.screen?.visibleFrame.height ?? 800)*0.7)
        let popover = NSPopover()
        popover.contentViewController = NSHostingController(rootView:ScrollView { details }.frame(width:280,height:height))
        popover.contentSize = NSSize(width:280,height:height)
        popover.behavior = .transient
        popover.delegate = self
        hoverWork?.cancel()
        budgetPopover = popover
        popover.show(relativeTo:anchor.bounds,of:anchor,preferredEdge:edge == .left ? .maxX : edge == .right ? .minX : .maxY)
    }

    func popoverDidClose(_ notification:Notification) {
        guard let ended = notification.object as? NSPopover, ended === budgetPopover else { return }
        budgetPopover = nil
        hover(window.frame.contains(NSEvent.mouseLocation))
    }

    private func togglePin(for id:String) {
        guard let item = state.numbered.first(where:{ $0.entry.id == id }), item.entry.pin != nil else { return }
        if let key = item.pinKey {
            if state.pins[key]?.companionKey != nil { state.separatePair(key) } else { state.unpin(key) }
            update()
            return
        }
        if ordered.prefix(10).contains(where:{ $0.pinKey == nil }) {
            state.assign(item.entry)
            update()
            return
        }
        guard let anchor = rows.subviews.first(where:{ $0.identifier?.rawValue == "pin-button-" + id }) else { return }
        let menu = NSMenu(title:"Pin to shortcut")
        let destinations = state.numbered
        for slot in State.slotOrder {
            let name = destinations.first(where:{ $0.slot == slot })?.entry.name ?? "Available"
            menu.addItem(SlotMenuItem("Right ⌘" + String(slot) + " · " + name) { [weak self] in
                guard let self, let current = state.windows.first(where:{ $0.id == id }) else { return }
                state.assign(current,slot:slot)
                update()
            })
        }
        hoverWork?.cancel()
        choosingSlot = true
        menu.popUp(positioning:nil,at:NSPoint(x:0,y:anchor.bounds.maxY),in:anchor)
        choosingSlot = false
        hover(window.frame.contains(NSEvent.mouseLocation))
    }

    private func mark(_ id:String?) {
        selectedID = id
        for case let b as RailButton in rows.subviews { b.mark(id != nil && b.identifier?.rawValue == id) }
    }

    func button(for id:String) -> NSButton? {
        rows.subviews.first { $0.identifier?.rawValue == id } as? NSButton
    }
}
