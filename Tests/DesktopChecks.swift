#if SWALLOW_UI_TESTS
import AppKit
import SwiftUI
import Carbon
import ScreenCaptureKit

// Interactive only. These checks drive the desktop and require a dedicated session.
extension Coordinator {
    func verifyTearOff(_ fixture:NSRunningApplication,point:CGPoint) async {
        func wait(_ condition:() -> Bool) async -> Bool {
            for _ in 0..<90 {
                if condition() { return true }
                try? await Task.sleep(nanoseconds:50_000_000)
            }
            return condition()
        }
        let dir = URL(fileURLWithPath:CommandLine.arguments.last!)
        let click = CGPoint(x:point.x,y:CGDisplayBounds(CGMainDisplayID()).height-point.y)
        guard let target = picker.hovered, target.pid == fixture.processIdentifier,
              let beta = state.windows.first(where:{ $0.name == "Siderail Test Beta" }),
              let original = target.window.flatMap(WindowSplit.frame) else { exit(40) }
        func mouse(_ window:NSWindow,_ kind:NSEvent.EventType,_ p:CGPoint,_ mods:NSEvent.ModifierFlags = []) {
            let event = NSEvent.mouseEvent(with:kind,location:p,modifierFlags:mods,timestamp:ProcessInfo.processInfo.systemUptime,
                 windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1)!
            window.sendEvent(event)
        }
        func pick(_ crop:Bool = false,shift:Bool = false) {
            guard let window = NSApp.windows.first(where: { $0.isVisible && $0.level == .popUpMenu && $0.frame.contains(click) && $0.frame == $0.screen?.frame }) else {
                print("No picker window"); exit(41)
            }
            let p = window.convertPoint(fromScreen:click)
            let end = crop ? CGPoint(x:p.x+215,y:p.y+122) : p
            let flags:NSEvent.ModifierFlags = shift ? .shift : []
            mouse(window,.leftMouseDown,p,flags)
            if crop { mouse(window,.leftMouseDragged,end) }
            mouse(window,.leftMouseUp,end,flags)
        }
        func shot(_ mini:TearPanel,_ name:String) async {
            try? await Task.sleep(nanoseconds:300_000_000)
            guard let content = try? await SCShareableContent.currentProcess,
                  let window = content.windows.first(where:{ Int($0.windowID) == mini.windowNumber }),
                  let image = try? await ScreenInspector.capture(window:window,selection:window.frame),
                  let data = NSBitmapImageRep(cgImage:image).representation(using:.png,properties:[:]) else { print("Snapshot failed"); exit(42) }
            do { try data.write(to:dir.appendingPathComponent(name+".png")) } catch { exit(42) }
        }
        pick()
        guard await wait({ tearOff.panels.first?.hasFrame == true }), let mini = tearOff.panels.first else { print("No live panel"); exit(43) }
        print("Pane fraction",mini.crop)
        guard mini.crop.width < 0.9,mini.crop.height > 0.6, !mini.isKeyWindow else { exit(44) }
        mini.hover(false)
        await shot(mini,"mini")
        mini.hover(true)
        await shot(mini,"hover")
        let top = mini.frame.maxY, width = mini.frame.width
        mouse(mini,.leftMouseDown,CGPoint(x:width-20,y:20))
        mouse(mini,.leftMouseDragged,CGPoint(x:width-20,y:-70))
        mouse(mini,.leftMouseUp,CGPoint(x:width-20,y:20))
        guard mini.frame.width > width+30, abs(mini.frame.maxY-top)<2 else { print("Resize failed"); exit(45) }
        let from = CGPoint(x:80,y:55)
        mouse(mini,.leftMouseDown,from)
        mouse(mini,.leftMouseDragged,CGPoint(x:from.x-80,y:from.y-70))
        mouse(mini,.leftMouseUp,from)
        guard mini.frame.maxY < top-45, tearOff.expanded == nil else { print("Drag failed"); exit(46) }
        toggle()
        pick(true)
        guard await wait({ tearOff.panels.count == 2 && tearOff.panels[1].hasFrame }),
              abs(tearOff.panels[1].crop.width*original.width-215)<1 else {
            print("Custom crop failed",picker.active,tearOff.panels.map { ($0.hasFrame,$0.crop) }); exit(47)
        }
        let second = tearOff.panels[1]
        await shot(second,"crop")
        beta.run()
        func front(_ name:String) -> Bool { fixture.isActive && WindowTarget.foreground(in:fixture)?.title == name }
        guard await wait({ front(beta.name) }) else { print("Beta focus failed"); exit(48) }
        let prior = mini.displayedFrame
        guard await wait({ mini.displayedFrame !== prior && mini.hasFrame }) else { print("Frozen frame"); exit(49) }
        mouse(mini,.leftMouseDown,from)
        mouse(mini,.leftMouseDragged,CGPoint(x:from.x-10000,y:from.y))
        mouse(mini,.leftMouseUp,from)
        guard let screen = mini.screen, abs(mini.frame.minX-screen.visibleFrame.minX-12)<2 else { print("Snap failed"); exit(46) }
        let home = mini.frame
        func expand() {
            mouse(mini,.leftMouseDown,from)
            mouse(mini,.leftMouseUp,from)
        }
        func escape() -> Bool {
            var ok = true
            for down in [true,false] {
                let key = CGEvent(keyboardEventSource:nil,virtualKey:CGKeyCode(kVK_Escape),keyDown:down)!
                key.flags = []
                if !sideShortcut.handle(key.type,key) { ok = false }
            }
            return ok
        }
        expand()
        guard await wait({ front(target.windowTitle) && !mini.isVisible }),
              WindowSplit.frame(of:mini.source.element) == original else { print("Focus failed"); exit(50) }
        let owner = AXUIElementCreateApplication(fixture.processIdentifier)
        var field:CFTypeRef?
        guard AXUIElementCopyAttributeValue(owner,kAXFocusedUIElementAttribute as CFString,&field) == .success,
              let field, CFGetTypeID(field) == AXUIElementGetTypeID() else { print("Fixture field missing"); exit(50) }
        let editor = field as! AXUIElement
        var role:CFTypeRef?
        AXUIElementCopyAttributeValue(editor,kAXRoleAttribute as CFString,&role)
        guard role as? String == kAXTextFieldRole else { print("Expected text field",role ?? "none" as CFString); exit(50) }
        for down in [true,false] {
            let key = CGEvent(keyboardEventSource:nil,virtualKey:CGKeyCode(kVK_ANSI_J),keyDown:down)!
            key.flags = []
            key.postToPid(fixture.processIdentifier)
        }
        guard await wait({
            var value:CFTypeRef?
            AXUIElementCopyAttributeValue(editor,kAXValueAttribute as CFString,&value)
            return value as? String == "j"
        }) else { print("Fixture did not accept typing"); exit(50) }
        print("Verified typing into expanded native fixture.")
        guard escape(),await wait({ front(beta.name) && mini.isVisible && mini.frame == home }) else { print("Esc failed"); exit(50) }
        expand()
        guard await wait({ front(target.windowTitle) }), escape(),await wait({ front(beta.name) }) else { print("Early Esc failed"); exit(51) }
        try? await Task.sleep(nanoseconds:350_000_000)
        guard mini.isVisible, mini.frame == home, mini.alphaValue > 0.99 else { print("Interrupted animation failed",mini.frame,home,mini.alphaValue); exit(52) }
        expand()
        guard await wait({ front(target.windowTitle) && !mini.isVisible }) else { exit(53) }
        beta.run()
        guard await wait({ front(beta.name) && mini.isVisible && tearOff.expanded == nil }), !escape() else { print("Switch-away failed"); exit(54) }
        guard AXUIElementSetAttributeValue(mini.source.element,kAXMinimizedAttribute as CFString,kCFBooleanTrue) == .success,
              await wait({ !mini.hasFrame && !second.hasFrame }), tearOff.panels.count == 2 else { print("Pause failed"); exit(57) }
        guard await wait({ front(beta.name) }) else { print("Lost fixture focus during minimize"); exit(58) }
        expand()
        guard await wait({ front(target.windowTitle) && mini.hasFrame && second.hasFrame }) else {
            print("Resume failed",front(target.windowTitle),mini.hasFrame,second.hasFrame,tearOff.expanded === mini,tearOff.panels.count,front(beta.name),WindowTarget.foreground(in:fixture)?.title ?? "?"); exit(58)
        }
        guard escape() else { print("Resume Escape failed"); exit(58) }
        guard await wait({ mini.isVisible && front(beta.name) }) else { print("Resume return failed",mini.isVisible,front(beta.name)); exit(58) }
        print("Verified minimize, reopen and both streams resuming.")
        mini.hover(true)
        second.hover(true)
        try? await Task.sleep(nanoseconds:180_000_000)
        for item in [mini,second] {
            let close = CGPoint(x:25,y:item.frame.height-25)
            mouse(item,.leftMouseDown,close)
            mouse(item,.leftMouseUp,close)
        }
        guard tearOff.panels.isEmpty, mini.source.restore(), await wait({ front(target.windowTitle) }) else { print("Close failed"); exit(55) }
        toggle()
        pick(shift:true)
        guard await wait({ tearOff.panels.first?.hasFrame == true }) else { exit(60) }
        var closeButton:CFTypeRef?
        guard AXUIElementCopyAttributeValue(mini.source.element,kAXCloseButtonAttribute as CFString,&closeButton) == .success,
              let closeButton, CFGetTypeID(closeButton) == AXUIElementGetTypeID(),
              AXUIElementPerformAction(closeButton as! AXUIElement,kAXPressAction as CFString) == .success,
              await wait({ tearOff.panels.isEmpty }) else { print("Source close failed"); exit(61) }
        print("Verified closing source releases the preview.")
        print("Verified Tear Off round trip, live pane, crop, drag, resize, exact focus, rapid Esc, switch-away, close and Shift-click.")
    }
    func verifyPicker() async {
        setbuf(stdout,nil)
        guard let fixture = NSRunningApplication.runningApplications(withBundleIdentifier:"local.siderail.windowfixture").first,
              state.hotkeyOK else { print("Fixture or Option-Space unavailable"); exit(2) }
        picker.onlyOwner = fixture.processIdentifier
        func wait(_ condition:() -> Bool) async -> Bool {
            for _ in 0..<90 {
                if condition() { return true }
                try? await Task.sleep(nanoseconds:50_000_000)
            }
            return condition()
        }
        let ready = await wait { state.windows.contains { $0.name == "Siderail Test Alpha" } }
        guard ready, let alpha = state.windows.first(where:{ $0.name == "Siderail Test Alpha" }) else { exit(3) }
        alpha.run()
        let front = await wait { fixture.isActive && WindowTarget.foreground(in:fixture)?.title == alpha.name }
        guard front, let win = alpha.element else { exit(4) }
        func position(_ node:AXUIElement) -> CGPoint? {
            var v:CFTypeRef?, p = CGPoint.zero
            guard AXUIElementCopyAttributeValue(node,kAXPositionAttribute as CFString,&v) == .success, let v,
                  AXValueGetValue(v as! AXValue,.cgPoint,&p) else { return nil }
            return p
        }
        func findButton(_ node:AXUIElement) -> AXUIElement? {
            var value:CFTypeRef?
            if AXUIElementCopyAttributeValue(node,kAXTitleAttribute as CFString,&value) == .success,
               value as? String == "Review launch deck" { return node }
            if AXUIElementCopyAttributeValue(node,kAXChildrenAttribute as CFString,&value) == .success,
               let children = value as? [AXUIElement] {
                for child in children { if let b = findButton(child) { return b } }
            }
            return nil
        }
        guard let button = findButton(win), var point = position(button) else { print("Fixture button unavailable"); exit(5) }
        point.x += 50; point.y += 14
        let saved = CGEvent(source:nil)?.location
        if CommandLine.arguments.contains("--verify-canvas") {
            func canvasKey() {
                for flags:CGEventFlags in [.maskCommand,[]] {
                    let e = CGEvent(keyboardEventSource:nil,virtualKey:CGKeyCode(kVK_Command),keyDown:!flags.isEmpty)!
                    e.type = .flagsChanged; e.flags = flags
                    _ = sideShortcut.handle(.flagsChanged,e)
                }
                for down in [true,false] {
                    let e = CGEvent(keyboardEventSource:nil,virtualKey:CGKeyCode(kVK_ANSI_C),keyDown:down)!
                    e.flags = []
                    precondition(sideShortcut.handle(e.type,e))
                }
            }
            canvasKey()
            guard await wait({ canvas?.visible == true && NSApp.keyWindow?.title == "Swallow Canvas" }),
                  let pad = canvas, !edgeRail.isVisible else { print("Canvas launch failed"); exit(31) }
            pad.board.edit(CGPoint(x:80,y:90),initial:"Fixture note")
            canvasKey()
            guard await wait({ !pad.visible && edgeRail.isVisible }) else { print("Canvas dismissal failed"); exit(32) }
            canvasKey()
            guard await wait({ pad.visible }), pad.session.sheet.items.first?.text == "Fixture note" else { exit(33) }
            print("Verified installed tap then C opens, saves, closes and reopens Canvas.")
            toggle()
            guard pad.visible, !picker.active else { print("Unexpected capture inside Canvas"); exit(34) }
            print("Verified capture stays inactive inside Canvas.")
            let board = pad.board
            guard let window = board.window else { exit(35) }
            func drag(_ a:CGPoint, _ b:CGPoint) {
                func mouse(_ type:NSEvent.EventType,_ p:CGPoint) -> NSEvent {
                    NSEvent.mouseEvent(with:type,location:board.convert(p,to:nil),modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
                        windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1)!
                }
                board.mouseDown(with:mouse(.leftMouseDown,a))
                board.mouseDragged(with:mouse(.leftMouseDragged,b))
                board.mouseUp(with:mouse(.leftMouseUp,b))
            }
            drag(CGPoint(x:80,y:125),CGPoint(x:195,y:125))
            func pressE() {
                window.sendEvent(NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
                    windowNumber:window.windowNumber,context:nil,characters:"e",charactersIgnoringModifiers:"e",isARepeat:false,keyCode:14)!)
            }
            pressE()
            guard pad.session.erasing else { print("E failed to activate eraser"); exit(36) }
            drag(CGPoint(x:122,y:70),CGPoint(x:122,y:170))
            guard pad.session.sheet.items.count == 1, pad.session.sheet.items.first?.text == "Fixture note" else { exit(36) }
            board.history()
            guard pad.session.sheet.items.last?.kind == .ink else { exit(37) }
            board.history(redo:true)
            guard pad.session.sheet.items.count == 1 else { exit(37) }
            print("Verified installed stroke eraser, Undo and Redo over a typed note.")
            pressE()
            guard !pad.session.erasing else { exit(37) }
            print("Verified installed E toggle in both directions.")
            pad.board.selectAllItems()
            guard pad.board.selectionImage() != nil, !picker.active else { exit(38) }
            exit(0)
        }
        CGWarpMouseCursorPosition(point)
        func key(_ key: Int, _ flags:CGEventFlags) {
            for down in [true,false] {
                let event = CGEvent(keyboardEventSource:nil,virtualKey:CGKeyCode(key),keyDown:down)!
                event.flags = flags; event.post(tap:.cghidEventTap)
            }
        }
        guard sideShortcut.listening else { print("Keyboard listener unavailable"); exit(62) }
        key(kVK_Space,.maskAlternate)
        guard await wait({ picker.active }) else { print("Picker did not open"); exit(63) }
        key(kVK_Escape,[])
        guard await wait({ !picker.active }) else { print("Escape did not dismiss picker"); exit(64) }
        print("PASS Option-Space and Escape on live overlay")
        key(kVK_Space,.maskAlternate)
        let hit = await wait { self.picker.hovered?.element.map { CFEqual($0,button) } == true }
        guard hit, fixture.isActive else { print("Hover missed fixture button:",picker.hovered?.role ?? "none","active:",picker.active); exit(6) }
        if CommandLine.arguments.contains("--tear-test") {
            guard let saved else { exit(8) }
            CGWarpMouseCursorPosition(saved)
            await verifyTearOff(fixture,point:point)
            exit(0)
        }
        picker.close()
        guard !picker.active else { exit(11) }
        if let saved { CGWarpMouseCursorPosition(saved) }
        print("Verified installed picker shortcut, hover and dismissal.")
        NSApp.terminate(nil)
    }

    func verifySwallowRail() async {
        let defaults = UserDefaults(suiteName:"local.siderail.fixture.placement")!
        let rail = EdgeRail(state:state, defaults:defaults)
        rail.show()
        guard let window = NSApp.windows.first(where:{ $0.windowNumber == rail.number }),
              let surface = window.contentView,
              let mark = surface.subviews.compactMap({ $0 as? NSImageView }).first,
              let image = mark.image, image.isValid, menuMark != nil,
              Bundle.main.object(forInfoDictionaryKey:"CFBundleDisplayName") as? String == "Swallow"
        else { fatalError("Missing branded panel or glyph") }
        @MainActor func visibleLabels(_ view:NSView) -> [String] {
            guard !view.isHidden && view.alphaValue > 0 else { return [] }
            if let field = view as? NSTextField { return [field.stringValue] }
            return view.subviews.flatMap { visibleLabels($0) }
        }
        let area = NSScreen.main!.visibleFrame
        for edgePoint in [NSPoint(x:area.minX,y:area.midY),NSPoint(x:area.maxX,y:area.midY),NSPoint(x:area.midX,y:area.minY)] {
            rail.snap(at:edgePoint)
            precondition(window.frame.size == NSSize(width:36,height:36) && mark.alphaValue == 1 && visibleLabels(surface).isEmpty)
            rail.setExpanded(true)
            try? await Task.sleep(nanoseconds:350_000_000)
            let labels = visibleLabels(surface)
            precondition(mark.isHidden && labels.contains("Windows") && !labels.contains("Swallow") && !window.isKeyWindow)
            rail.setExpanded(false)
            try? await Task.sleep(nanoseconds:350_000_000)
            precondition(window.frame.size == NSSize(width:36,height:36) && !mark.isHidden)
        }
        let savedPins = state.pins
        state.pins = [:]
        var opened = ""
        state.windows = (1...12).map { n in
            let id = "test-window-" + String(n)
            return Entry(id:id,name:id,detail:"Fixture",symbol:"macwindow",
                         pin:Pin(bundle:"local.swallow.test",appName:"Fixture",title:id),
                         element:AXUIElementCreateApplication(Int32(n))) { opened = id }
        }
        let source = state.windows[2].id
        let target = state.windows[1].id
        state.assign(state.windows[1],slot:2)
        state.assign(state.windows[2],slot:3)
        rail.snap(at:NSPoint(x:area.minX,y:area.midY))
        rail.setExpanded(true)
        try? await Task.sleep(nanoseconds:350_000_000)
        @MainActor func point(_ id:String,_ dy:CGFloat = 0) -> NSPoint {
            let b = rail.button(for:id)!
            return b.convert(NSPoint(x:12,y:b.bounds.midY+dy),to:nil)
        }
        @MainActor func send(_ type:NSEvent.EventType,_ p:NSPoint) {
            let e = NSEvent.mouseEvent(with:type,location:p,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
                                      windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1)!
            window.sendEvent(e)
        }
        @MainActor func drag(_ id:String, to destination:NSPoint) {
            send(.leftMouseDown,point(id))
            send(.leftMouseDragged,destination)
            send(.leftMouseUp,destination)
        }
        // Pass a point in the upper half of the document row regardless of NSButton flipping.
        let row = rail.button(for:target)!
        let beforeTarget = row.superview!.convert(NSPoint(x:12,y:row.frame.minY+3),to:nil)
        let frame = window.frame
        drag(source,to:beforeTarget)
        precondition(window.frame == frame && opened.isEmpty && rail.detailsVisible,"Row drag moved the panel or activated a window")
        precondition(state.numbered[1].entry.id == source && state.numbered[2].entry.id == target,"3-to-2 insert failed")
        state.openNumber(2)
        precondition(opened == source)
        send(.leftMouseDown,point(target))
        send(.leftMouseUp,point(target))
        precondition(opened == target,"A plain click after a drag missed its window")
        let unpinned = state.numbered[7].entry.id
        drag(unpinned,to:beforeTarget)
        precondition(state.numbered[1].entry.id == unpinned && state.numbered[1].pinKey == nil)
        let afterLast = rail.button(for:state.numbered.last!.entry.id)!
        drag(source,to:afterLast.superview!.convert(NSPoint(x:12,y:afterLast.frame.maxY-2),to:nil))
        precondition(state.numbered.last!.entry.id == source && state.numbered.last!.pinKey != nil)
        let snapshot = state.numbered.map { $0.entry.id }
        drag(source,to:NSPoint(x:-50,y:-50))
        precondition(state.numbered.map { $0.entry.id } == snapshot && window.frame == frame)
        let restored = State(pinDefaults:UserDefaults(suiteName:"local.siderail.fixture.pins")!)
        restored.windows = state.windows
        precondition(restored.numbered.last!.entry.id == source && restored.numbered[2].entry.id == target)
        state.pins = savedPins
        print("Verified native row drag, slot 3 to 2, shortcut dispatch, click, unpinned insert, overflow, pin persistence and outside-drop cancellation.")
        print("Verified 36-point Swallow tile, packaged artwork, passive Windows header and collapse on all three edges.")
        rail.hide()
        NSApp.terminate(nil)
    }

    func verifyPinActions() async {
        setbuf(stdout,nil)
        let fixtures = NSRunningApplication.runningApplications(withBundleIdentifier:"local.siderail.windowfixture")
        guard AXIsProcessTrusted(), fixtures.count == 1, let fixture = fixtures.first else {
            print("Pin tests require Accessibility and exactly one fixture, found",fixtures.count)
            exit(2)
        }
        state.pins = [:]
        state.refresh()
        while state.scanningWindows { try? await Task.sleep(nanoseconds:40_000_000) }
        let placement = UserDefaults(suiteName:"local.siderail.fixture.placement")!
        edgeRail = EdgeRail(state:state,defaults:placement)
        let area = NSScreen.main!.visibleFrame
        let cursor = NSEvent.mouseLocation
        let farEdge = NSPoint(x:cursor.x < area.midX ? area.maxX : area.minX,y:area.midY)
        edgeRail.snap(at:farEdge)
        edgeRail.show()
        if CommandLine.arguments.contains("--waiting-trip") {
            guard let alpha = state.windows.first(where:{ $0.name == "Siderail Test Alpha" }),
                  let beta = state.windows.first(where:{ $0.name == "Siderail Test Beta" }),
                  let app = fixture.bundleURL else { exit(9) }
            alpha.run()
            @MainActor func focused(_ entry:Entry) -> Bool {
                guard fixture.isActive, let target = WindowTarget.foreground(), let element = entry.element else { return false }
                return CFEqual(target.element,element)
            }
            for _ in 0..<40 where !focused(alpha) { try? await Task.sleep(nanoseconds:50_000_000) }
            precondition(focused(alpha))
            let liveID = CommandLine.arguments.last.flatMap { UUID(uuidString:$0) == nil ? nil : $0 }
            let item: AttentionItem
            if let liveID {
                state.refreshAgents()
                for _ in 0..<100 where !state.finishedReadingUsage { try? await Task.sleep(nanoseconds:50_000_000) }
                guard let reply = state.railNotifications.first(where:{ $0.id == liveID && $0.status == "Unread reply" }) else {
                    print("Test conversation absent from rail notifications"); exit(12)
                }
                item = reply
            } else {
                item = AttentionItem(id:"grok-fixture",name:"Review launch deck",status:"Needs input",activity:1,request:"Approve the outline")
                state.railNotifications = [item]
            }
            edgeRail.setExpanded(true)
            try? await Task.sleep(nanoseconds:350_000_000)
            let surface = NSApp.windows.first { $0.windowNumber == edgeRail.number }!.contentView!
            @MainActor func find(_ name:String,in view:NSView) -> NSView? {
                if (view as? NSTextField)?.stringValue == name || (view as? NSButton)?.accessibilityLabel() == name { return view }
                for child in view.subviews { if let match = find(name,in:child) { return match } }
                return nil
            }
            let subtitle = item.agent.name + " · " + item.requestLabel
            guard find("Notifications",in:surface) != nil,
                  let row = find(item.name + ", " + subtitle,in:surface) as? NSButton else { exit(13) }
            if liveID != nil {
                row.performClick(nil)
                for _ in 0..<100 where state.returnWindow == nil || NSWorkspace.shared.frontmostApplication?.bundleIdentifier != item.agent.bundle {
                    try? await Task.sleep(nanoseconds:50_000_000)
                }
                precondition(NSWorkspace.shared.frontmostApplication?.bundleIdentifier == item.agent.bundle)
                precondition(!state.railNotifications.contains { $0.id == item.id })
                print("Verified live unread reply appeared in the rail and its button opened Codex.")
            } else {
                state.openConversation(item,link:URL(string:"swallow-fixture://threads/beta")!,app:app)
                for _ in 0..<60 where state.returnWindow == nil || !focused(beta) { try? await Task.sleep(nanoseconds:50_000_000) }
                precondition(focused(beta) && state.railNotifications.count == 1)
                state.railNotifications = []
            }
            precondition(state.returnWindow?.title == alpha.name)
            edgeRail.update()
            precondition(find(item.name + ", " + subtitle,in:surface) == nil)
            guard let button = find("Return to " + alpha.name,in:surface) as? NSButton else { exit(10) }
            button.performClick(nil)
            for _ in 0..<40 where !focused(alpha) { try? await Task.sleep(nanoseconds:50_000_000) }
            precondition(focused(alpha) && state.returnWindow == nil)
            edgeRail.update()
            precondition(find("Return to " + alpha.name,in:surface) == nil)
            print("Verified exact window return from a native conversation link, pending row, resolution and return control.")
            NSApp.terminate(nil)
            return
        }
        let timingOnly = CommandLine.arguments.contains("--split-timing")
        let direct = CommandLine.arguments.contains("--direct")
        if !timingOnly && !direct { sideShortcut.start() }
        fixture.activate(options:[])
        for _ in 0..<20 where !fixture.isActive { try? await Task.sleep(nanoseconds:50_000_000) }
        // Benchmark the exact event handler without injecting keystrokes into the user's session.
        func dispatchFixtureEvent(_ event:CGEvent) {
            if timingOnly || direct {
                let handled = sideShortcut.handle(event.type,event)
                if direct && !handled && event.type != .flagsChanged {
                    // Exercise pass-through shortcuts only in our own test app.
                    event.postToPid(fixture.processIdentifier)
                }
            }
            else {
                guard fixture.isActive else { print("Keyboard fixture lost focus"); exit(19) }
                event.post(tap:.cghidEventTap)
            }
        }
        func modifier(_ key:Int,_ flags:CGEventFlags) {
            let event = CGEvent(keyboardEventSource:nil,virtualKey:CGKeyCode(key),keyDown:!flags.isEmpty)!
            event.type = .flagsChanged
            event.flags = flags
            dispatchFixtureEvent(event)
        }
        let right = CGEventFlags.maskCommand.union(CGEventFlags(rawValue:0x10))
        if !timingOnly {
            for expected in [true,false] {
                modifier(kVK_RightCommand,right)
                try? await Task.sleep(nanoseconds:60_000_000)
                modifier(kVK_RightCommand,[])
                try? await Task.sleep(nanoseconds:420_000_000)
                guard edgeRail.detailsVisible == expected, fixture.isActive else {
                    print("Standalone right Command failed, expected:",expected,"expanded:",edgeRail.detailsVisible,"visible:",edgeRail.isVisible,"fixture active:",fixture.isActive); exit(12)
                }
            }
            modifier(kVK_Command,.maskCommand)
            modifier(kVK_Shift,[.maskCommand,.maskShift])
            modifier(kVK_Shift,.maskCommand)
            modifier(kVK_Command,[])
            modifier(kVK_RightCommand,right)
            modifier(kVK_Shift,right.union(.maskShift))
            modifier(kVK_Shift,right)
            modifier(kVK_RightCommand,[])
            try? await Task.sleep(nanoseconds:220_000_000)
            precondition(!edgeRail.detailsVisible)
            modifier(kVK_RightCommand,right)
            // The only foreground app is the isolated fixture. This chord must pass through.
            for down in [true,false] {
                precondition(fixture.isActive)
                let key = CGEvent(keyboardEventSource:nil,virtualKey:CGKeyCode(kVK_ANSI_A),keyDown:down)!
                key.flags = right
                dispatchFixtureEvent(key)
            }
            modifier(kVK_RightCommand,[])
            try? await Task.sleep(nanoseconds:220_000_000)
            precondition(!edgeRail.detailsVisible && fixture.isActive)
        }
        guard let beta = state.windows.first(where:{ $0.name == "Siderail Test Beta" }),
              let alpha = state.windows.first(where:{ $0.name == "Siderail Test Alpha" }),
              let original = alpha.element else { exit(9) }
        state.assign(beta,slot:2)
        state.assign(alpha,slot:1)
        edgeRail.update()
        func key(_ code:Int,_ flags:CGEventFlags = []) async {
            for down in [true,false] {
                let event = CGEvent(keyboardEventSource:nil,virtualKey:CGKeyCode(code),keyDown:down)!
                event.flags = flags
                dispatchFixtureEvent(event)
            }
            try? await Task.sleep(nanoseconds:220_000_000)
        }
        func focused(_ entry:Entry) -> Bool {
            var value: CFTypeRef?
            let app = AXUIElementCreateApplication(fixture.processIdentifier)
            return AXUIElementCopyAttributeValue(app,kAXFocusedWindowAttribute as CFString,&value) == .success &&
                value.map { CFEqual($0,entry.element!) } == true
        }
        func openMenu() async {
            modifier(kVK_RightCommand,right)
            modifier(kVK_RightCommand,[])
            try? await Task.sleep(nanoseconds:270_000_000)
            precondition(edgeRail.detailsVisible && edgeRail.selectedID == alpha.id)
        }
        func tapLeft() {
            modifier(kVK_Command,.maskCommand)
            modifier(kVK_Command,[])
        }
        if direct {
            var misses = 0
            let left = CGEventFlags.maskCommand.union(CGEventFlags(rawValue:0x08))
            func digit(_ down: Bool, flags: CGEventFlags = []) -> Bool {
                let event = CGEvent(keyboardEventSource:nil,virtualKey:CGKeyCode(kVK_ANSI_1),keyDown:down)!
                event.flags = flags
                return sideShortcut.handle(event.type,event)
            }
            modifier(kVK_Command,left)
            precondition(!digit(true,flags:left) && !digit(false,flags:left))
            modifier(kVK_Command,[])
            modifier(kVK_Command,left)
            let activeScroll = CGEvent(scrollWheelEvent2Source:nil,units:.pixel,wheelCount:1,wheel1:2,wheel2:0,wheel3:0)!
            precondition(!sideShortcut.handle(.scrollWheel,activeScroll))
            modifier(kVK_Command,[])
            precondition(!digit(true) && !digit(false), "Active Command-scroll must not arm a switch")
            for code in [kVK_Command,kVK_RightCommand] {
                let flags = code == kVK_Command ? left : right
                for releaseCommandFirst in [true,false] {
                    modifier(code,flags)
                    for down in [true,false] {
                        if !down && releaseCommandFirst { modifier(code,[]) }
                        let b = CGEvent(keyboardEventSource:nil,virtualKey:CGKeyCode(kVK_ANSI_B),keyDown:down)!
                        b.flags = !down && releaseCommandFirst ? [] : flags
                        precondition(!sideShortcut.handle(b.type,b), "Bold must pass through")
                    }
                    if !releaseCommandFirst { modifier(code,[]) }
                    precondition(!digit(true) && !digit(false), "Bold must not arm a switch")
                }
                for prior in [nil, kVK_ANSI_A, kVK_ANSI_2] {
                    if !focused(beta) { beta.run() }
                    for _ in 0..<100 where !focused(beta) { try? await Task.sleep(nanoseconds:5_000_000) }
                    precondition(focused(beta))
                    if let prior {
                        let priorDown = CGEvent(keyboardEventSource:nil,virtualKey:CGKeyCode(prior),keyDown:true)!
                        priorDown.flags = []
                        precondition(!sideShortcut.handle(.keyDown,priorDown))
                    }
                    modifier(code,flags)
                    if let prior {
                        let priorUp = CGEvent(keyboardEventSource:nil,virtualKey:CGKeyCode(prior),keyDown:false)!
                        priorUp.flags = flags
                        precondition(!sideShortcut.handle(.keyUp,priorUp))
                    }
                    modifier(code,[])
                    precondition(digit(true) && digit(false))
                    for _ in 0..<100 where !focused(alpha) { try? await Task.sleep(nanoseconds:5_000_000) }
                    precondition(focused(alpha) && !edgeRail.detailsVisible)
                }
            }
            print("PASS Bold pass-through, both release orders, both Command keys, letter and digit rollover")
            for momentum in [false,true] {
                for gap in [0,1,5,15,40] {
                    if !focused(beta) { beta.run() }
                    for _ in 0..<100 where !focused(beta) { try? await Task.sleep(nanoseconds:5_000_000) }
                    guard focused(beta), !edgeRail.detailsVisible else { exit(18) }
                    modifier(kVK_Command,left)
                    if momentum {
                        let scroll = CGEvent(scrollWheelEvent2Source:nil,units:.pixel,wheelCount:1,wheel1:2,wheel2:0,wheel3:0)!
                        scroll.setIntegerValueField(.scrollWheelEventMomentumPhase,value:2)
                        precondition(!sideShortcut.handle(.scrollWheel,scroll))
                    }
                    modifier(kVK_Command,[])
                    if gap > 0 { try? await Task.sleep(nanoseconds: UInt64(gap)*1_000_000) }
                    let drawn = edgeRail.detailsVisible
                    let start = ProcessInfo.processInfo.systemUptime
                    let handled = digit(true)
                    let released = digit(false)
                    for _ in 0..<200 where handled && !focused(alpha) { try? await Task.sleep(nanoseconds:2_000_000) }
                    let success = handled && released && fixture.isActive && focused(alpha) && !edgeRail.detailsVisible
                    print(success ? "PASS" : "FAIL","momentum",momentum,"gap",gap,"expanded before digit",drawn,"digit to focus ms",Int(1000*(ProcessInfo.processInfo.systemUptime-start)))
                    if !success { misses += 1 }
                    try? await Task.sleep(nanoseconds:60_000_000)
                }
            }
            guard misses == 0 else { exit(20) }
            if CommandLine.arguments.contains("--quick-switch") {
                // Only stall the disposable fixture instance created for this test.
                guard let pid = CommandLine.arguments.last.flatMap({pid_t($0)}),
                      pid == fixture.processIdentifier else { exit(21) }
                let known = WindowTarget.list(for:pid)
                precondition(!known.isEmpty)
                beta.run()
                for _ in 0..<100 where !focused(beta) { try? await Task.sleep(nanoseconds:5_000_000) }
                precondition(focused(beta))
                let start = ProcessInfo.processInfo.systemUptime
                precondition(kill(pid,SIGSTOP) == 0)
                DispatchQueue.global().asyncAfter(deadline:.now()+0.85) { kill(pid,SIGCONT) }
                alpha.run()
                let scan = Task.detached { WindowTarget.list(for:pid,known:known) }
                try? await Task.sleep(nanoseconds:50_000_000)
                let elapsed = ProcessInfo.processInfo.systemUptime-start
                let retained = await scan.value
                try? await Task.sleep(nanoseconds:750_000_000)
                precondition(elapsed < 0.25 && retained == known && focused(alpha))
                print("PASS responsive main loop, retained busy windows, recovered switch")
                exit(0)
            }
        }
        if !timingOnly {
            let left = CGEventFlags.maskCommand.union(CGEventFlags(rawValue:0x08))
            beta.run()
            try? await Task.sleep(nanoseconds:120_000_000)
            modifier(kVK_Command,left)
            await key(kVK_ANSI_2,left)
            modifier(kVK_Command,[])
            try? await Task.sleep(nanoseconds:80_000_000)
            precondition(focused(alpha) && !edgeRail.detailsVisible,"Held left Command-2 must stay with the foreground app")
            guard let third = state.numbered.first(where:{ $0.slot == 3 })?.entry, third.element != nil else { exit(9) }
            modifier(kVK_Command,left)
            modifier(kVK_Command,[])
            await key(kVK_ANSI_3)
            precondition(focused(third) && !edgeRail.detailsVisible,"Fast left Command tap followed by 3 missed its window")
            let tapped = ProcessInfo.processInfo.systemUptime
            modifier(kVK_Command,left)
            modifier(kVK_Command,[])
            guard let railWindow = NSApp.windows.first(where:{ $0.windowNumber == edgeRail.number }) else { exit(9) }
            while railWindow.frame.width <= 36 && ProcessInfo.processInfo.systemUptime - tapped < 1 {
                try? await Task.sleep(nanoseconds:1_000_000)
            }
            let elapsed = (ProcessInfo.processInfo.systemUptime - tapped) * 1000
            precondition(railWindow.frame.width == 244,"Keyboard reveal rendered a partial frame")
            print(String(format:"Left Command to full-width rail in fixture: %.1f ms",elapsed))
            precondition(edgeRail.detailsVisible && fixture.isActive && focused(third),"Left Command tap must reveal the rail without taking focus")
            await key(kVK_ANSI_1)
            precondition(focused(alpha) && !edgeRail.detailsVisible,"Left Command tap followed by 1 missed its window")
            print("Verified left Command tap then immediate 3, tap then paused 1, and foreground app shortcut while held.")
            for expected in [third,alpha] {
                tapLeft()
                tapLeft()
                try? await Task.sleep(nanoseconds:220_000_000)
                precondition(focused(expected) && !edgeRail.detailsVisible,"Double left Command missed the exact previous window")
            }
            beta.run()
            try? await Task.sleep(nanoseconds:160_000_000)
            tapLeft()
            tapLeft()
            try? await Task.sleep(nanoseconds:220_000_000)
            precondition(focused(alpha) && !edgeRail.detailsVisible,"Back missed an external focus change")
            tapLeft()
            let outsideDoubleTap = UInt64((RailShortcuts.doubleTapInterval + 0.15) * 1_000_000_000)
            try? await Task.sleep(nanoseconds:outsideDoubleTap)
            precondition(edgeRail.detailsVisible)
            tapLeft()
            try? await Task.sleep(nanoseconds:outsideDoubleTap)
            precondition(!edgeRail.detailsVisible && focused(alpha),"A delayed left Command tap must close the rail without switching")
            print("Verified repeated double-tap Back, external focus changes and delayed left Command dismissal.")
            if direct {
                tapLeft()
                try? await Task.sleep(nanoseconds:2_000_000_000)
                await key(kVK_DownArrow,.maskSecondaryFn)
                try? await Task.sleep(nanoseconds:8_300_000_000)
                precondition(edgeRail.detailsVisible,"Arrow navigation must reset idle time")
                try? await Task.sleep(nanoseconds:2_200_000_000)
                precondition(!edgeRail.detailsVisible && focused(alpha),"Unlocked rail failed to close after inactivity")
                tapLeft()
                await Task.yield()
                try? await Task.sleep(nanoseconds:120_000_000)
                @MainActor func lockButton(_ view:NSView) -> NSButton? {
                    if view.identifier?.rawValue == "rail-keep-open" { return view as? NSButton }
                    for child in view.subviews { if let button = lockButton(child) { return button } }
                    return nil
                }
                guard let lock = lockButton(railWindow.contentView!) else { exit(20) }
                lock.performClick(nil)
                try? await Task.sleep(nanoseconds:10_500_000_000)
                precondition(edgeRail.detailsVisible,"Locked rail timed out")
                lock.performClick(nil)
                edgeRail.setExpanded(false,animated:false)
                print("Verified 10-second idle dismissal, keyboard timer reset and lock exemption.")
            }
            modifier(kVK_RightCommand,right)
            await key(kVK_ANSI_2,right)
            modifier(kVK_RightCommand,[])
            precondition(focused(beta) && !edgeRail.detailsVisible,"Right Command-2 missed Swallow's window")
        }
        let betaAX = beta.element!
        func placeFixture(_ element:AXUIElement,_ frame:CGRect) {
            var size = frame.size
            var point = frame.origin
            precondition(AXUIElementSetAttributeValue(element,kAXPositionAttribute as CFString,AXValueCreate(.cgPoint,&point)!) == .success)
            precondition(AXUIElementSetAttributeValue(element,kAXSizeAttribute as CFString,AXValueCreate(.cgSize,&size)!) == .success)
            precondition(AXUIElementSetAttributeValue(element,kAXPositionAttribute as CFString,AXValueCreate(.cgPoint,&point)!) == .success)
        }
        placeFixture(betaAX,CGRect(x:240,y:160,width:480,height:320))
        guard let initialAlpha = WindowSplit.frame(of:original), let initialBeta = WindowSplit.frame(of:betaAX),
              let halves = WindowSplit.halves(for:initialAlpha) else { print("Could not read initial fixture geometry"); exit(13) }
        precondition(initialAlpha.size != initialBeta.size && initialAlpha.origin != initialBeta.origin)
        func fits(_ element:AXUIElement,_ wanted:CGRect) -> Bool {
            guard let actual = WindowSplit.frame(of:element) else { return false }
            return abs(actual.minX-wanted.minX)<3 && abs(actual.minY-wanted.minY)<3 &&
                   abs(actual.width-wanted.width)<3 && abs(actual.height-wanted.height)<3
        }
        if timingOnly {
            var samples: [Double] = []
            for n in 0..<11 {
                let reverse = !n.isMultiple(of:2)
                let first = reverse ? beta : alpha
                let second = reverse ? alpha : beta
                // Start each sample with two ordinary windows, not two already-sized halves.
                for (element,rect) in [(original,initialAlpha),(betaAX,initialBeta)] {
                    placeFixture(element,rect)
                    guard fits(element,rect) else { print("Could not restore fixture geometry", rect, WindowSplit.frame(of:element) as Any); exit(14) }
                }
                modifier(kVK_RightCommand,right)
                await key(reverse ? kVK_ANSI_2 : kVK_ANSI_1,right)
                let secondCode = CGKeyCode(reverse ? kVK_ANSI_1 : kVK_ANSI_2)
                let down = CGEvent(keyboardEventSource:nil,virtualKey:secondCode,keyDown:true)!
                down.flags = right
                let start = ProcessInfo.processInfo.systemUptime
                guard sideShortcut.handle(.keyDown,down) else { print("Second key did not route to the rail",n); exit(15) }
                var ready = false
                repeat {
                    await Task.yield()
                    ready = fits(first.element!,halves.0) && fits(second.element!,halves.1) && focused(second)
                    if !ready { try? await Task.sleep(nanoseconds:1_000_000) }
                } while !ready && ProcessInfo.processInfo.systemUptime-start < 4
                guard ready else { print("Timing failed",n,"frames",WindowSplit.frame(of:first.element!) as Any,WindowSplit.frame(of:second.element!) as Any,"expected",halves,"focus",focused(second),"notice",state.tripNotice); exit(16) }
                samples.append((ProcessInfo.processInfo.systemUptime-start)*1000)
                let up = CGEvent(keyboardEventSource:nil,virtualKey:secondCode,keyDown:false)!
                up.flags = right
                precondition(sideShortcut.handle(.keyUp,up))
                modifier(kVK_RightCommand,[])
            }
            samples.sort()
            print(String(format:"Second key-down to verified frames and focus (11 splits): median %.1f ms, max %.1f ms",samples[5],samples[10]))
            exit(0)
        }
        tapLeft()
        modifier(kVK_Shift,.maskShift)
        await key(kVK_ANSI_2,.maskShift)
        precondition(edgeRail.detailsVisible && edgeRail.selectedID == beta.id)
        modifier(kVK_Shift,[])
        try? await Task.sleep(nanoseconds:220_000_000)
        precondition(!edgeRail.detailsVisible && focused(beta) && fits(betaAX,initialBeta),"Choosing the current window must not move it")
        tapLeft()
        modifier(kVK_Shift,.maskShift)
        await key(kVK_ANSI_1,.maskShift)
        await key(kVK_Escape,.maskShift)
        modifier(kVK_Shift,[])
        try? await Task.sleep(nanoseconds:180_000_000)
        precondition(!edgeRail.detailsVisible && fits(original,initialAlpha) && fits(betaAX,initialBeta),"Escape must cancel alongside")
        tapLeft()
        modifier(kVK_RightShift,.maskShift)
        await key(kVK_ANSI_1,.maskShift)
        precondition(focused(beta) && fits(original,initialAlpha) && fits(betaAX,initialBeta),"Wait for release or a second digit")
        modifier(kVK_RightShift,[])
        try? await Task.sleep(nanoseconds:280_000_000)
        precondition(!edgeRail.detailsVisible && fits(betaAX,halves.0) && fits(original,halves.1) && focused(alpha),"Shift release must bring 1 alongside 2")
        tapLeft()
        await key(kVK_ANSI_1)
        tapLeft()
        await key(kVK_ANSI_2)
        precondition(fits(original,initialAlpha) && fits(betaAX,initialBeta) && focused(beta),"Solo selection must restore each original frame")
        print("Verified one-number alongside on release, original layouts, same-window safety and Escape cancellation.")
        tapLeft()
        modifier(kVK_Shift,.maskShift)
        await key(kVK_ANSI_1,.maskShift)
        precondition(edgeRail.selectedID == alpha.id && focused(beta) && fits(original,initialAlpha) && fits(betaAX,initialBeta),
                     "A new gesture must start with a clean selection")
        await key(kVK_ANSI_2,.maskShift)
        precondition(!edgeRail.detailsVisible && fits(original,halves.0) && fits(betaAX,halves.1) && focused(beta),
                     "Shift 1 then 2 must split on the second key-down")
        modifier(kVK_Shift,[])
        print("Verified Shift 1 and 2 tile left and right before release.")
        modifier(kVK_Command,.maskCommand)
        modifier(kVK_Command,[])
        await key(kVK_ANSI_1)
        precondition(fits(original,initialAlpha) && fits(betaAX,halves.1) && focused(alpha),
                     "Left Command then 1 must restore only window 1")
        print("Verified Shift 1, 2 followed by solo 1 restores the first window only.")
        state.tile(alpha,beta)
        modifier(kVK_Command,.maskCommand)
        modifier(kVK_Command,[])
        modifier(kVK_Shift,.maskShift)
        for code in [kVK_ANSI_2,kVK_ANSI_1] {
            for down in [true,false] {
                let event = CGEvent(keyboardEventSource:nil,virtualKey:CGKeyCode(code),keyDown:down)!
                event.flags = .maskShift
                dispatchFixtureEvent(event)
            }
        }
        modifier(kVK_Shift,[])
        try? await Task.sleep(nanoseconds:300_000_000)
        precondition(!edgeRail.detailsVisible && fits(betaAX,halves.0) && fits(original,halves.1) && focused(alpha),
                     "Back-to-back left Command, Shift 2 and 1 missed the reverse split")
        print("Verified left Command and reversed Shift split with no pauses.")
        modifier(kVK_Command,.maskCommand)
        modifier(kVK_Command,[])
        await key(kVK_ANSI_1)
        precondition(fits(original,initialAlpha) && fits(betaAX,halves.0) && focused(alpha),
                     "Solo 1 must restore its original frame after reversing a split")
        await openMenu()
        guard let betaButton = edgeRail.button(for:beta.id) else { exit(17) }
        betaButton.performClick(nil)
        try? await Task.sleep(nanoseconds:120_000_000)
        precondition(fits(original,initialAlpha) && fits(betaAX,initialBeta) && focused(beta),
                     "Rail click must independently restore the second window")
        edgeRail.setExpanded(false,animated:false)
        print("Verified separate pre-split sizes and positions after reverse split, solo 1 and rail click.")
        modifier(kVK_RightCommand,right)
        await key(kVK_ANSI_1,right)
        precondition(focused(alpha),"First number must still switch immediately")
        await key(kVK_ANSI_2,right)
        precondition(fits(original,halves.0) && fits(betaAX,halves.1) && focused(beta),"Split must finish while Command is still held")
        modifier(kVK_RightCommand,[])
        try? await Task.sleep(nanoseconds:500_000_000)
        precondition(fits(original,halves.0) && fits(betaAX,halves.1) && focused(beta),"Two-number split failed")
        print("Verified right Command 1 then 2 on second key-down, exact left/right frames and focus on window 2.")

        modifier(kVK_RightCommand,right)
        await key(kVK_ANSI_1,right)
        modifier(kVK_RightCommand,[])
        func checkLayout(_ label:String,_ alphaFrame:CGRect,_ betaFrame:CGRect,focus:Entry) async {
            for _ in 0..<40 {
                if fits(original,alphaFrame) && fits(betaAX,betaFrame) && focused(focus) { return }
                try? await Task.sleep(nanoseconds:15_000_000)
            }
            print("Layout check failed",label,"expected",alphaFrame,betaFrame,"actual",
                  WindowSplit.frame(of:original) as Any,WindowSplit.frame(of:betaAX) as Any,"focused",focused(focus))
            exit(18)
        }
        await checkLayout("right Command solo",initialAlpha,halves.1,focus:alpha)
        let manual = initialBeta.offsetBy(dx:18,dy:24)
        placeFixture(betaAX,manual)
        state.openNumber(2)
        await checkLayout("manual placement",initialAlpha,manual,focus:beta)
        placeFixture(original,halves.0)
        await checkLayout("half-screen starting frame",halves.0,manual,focus:beta)
        state.tile(beta,alpha)
        await checkLayout("new split",halves.1,halves.0,focus:alpha)
        state.openNumber(1)
        await checkLayout("original left half",halves.0,halves.0,focus:alpha)
        state.openNumber(2)
        await checkLayout("latest solo frame",halves.0,manual,focus:beta)
        print("Verified right Command solo restore, manual placement, a new split and an original half-screen layout.")

        // Change partners five times, including an omitted window and a refreshed rail identity.
        guard let gamma = state.windows.first(where:{ $0.name == "Fixture document 1" }),
              let gammaAX = gamma.element, let initialGamma = WindowSplit.frame(of:gammaAX) else { exit(21) }
        let maximized = halves.0.union(halves.1)
        placeFixture(original,maximized)
        await checkLayout("maximized before chain",maximized,manual,focus:beta)
        state.tile(alpha,beta)
        await checkLayout("first pair",halves.0,halves.1,focus:beta)
        state.tile(alpha,gamma)
        await checkLayout("replace second window",halves.0,halves.1,focus:gamma)
        state.tile(beta,gamma)
        await checkLayout("replace first window",halves.0,halves.0,focus:gamma)
        placeFixture(original,halves.0.insetBy(dx:4,dy:0))
        let rejoined = Entry(id:"refreshed-row",name:alpha.name,detail:alpha.detail,symbol:alpha.symbol,
                             element:original,run:alpha.run)
        state.tile(gamma,rejoined)
        await checkLayout("rejoin on opposite side",halves.1,halves.0,focus:alpha)
        state.tile(beta,alpha)
        await checkLayout("fifth pair",halves.1,halves.0,focus:alpha)
        guard fits(gammaAX,halves.0) else { exit(22) }
        placeFixture(original,halves.1.insetBy(dx:4,dy:0))
        tapLeft()
        await key(kVK_ANSI_1)
        await checkLayout("solo after five splits",maximized,halves.0,focus:alpha)
        guard fits(gammaAX,halves.0) else { exit(23) }
        state.openNumber(2)
        state.open(gamma)
        await checkLayout("independent originals after five splits",maximized,manual,focus:gamma)
        guard fits(gammaAX,initialGamma) else { exit(24) }
        print("Verified five splits across three windows, changed sides, recreated row and adjusted half frames. Solo 1 restored the maximized frame and both partners restored independently.")
        placeFixture(original,initialAlpha)
        state.openNumber(2)
        await checkLayout("next chain starting frame",initialAlpha,manual,focus:beta)

        state.unpin(state.numbered.first(where:{ $0.entry.id == alpha.id })!.pinKey!)
        edgeRail.setExpanded(true)
        try? await Task.sleep(nanoseconds:350_000_000)
        let panel = NSApp.windows.first { $0.windowNumber == edgeRail.number }!
        func center(_ id:String) -> NSPoint {
            let view = edgeRail.button(for:id)!
            return view.convert(NSPoint(x:view.bounds.midX,y:view.bounds.midY),to:nil)
        }
        func sendDrag(_ type:NSEvent.EventType,_ point:NSPoint) {
            panel.sendEvent(NSEvent.mouseEvent(with:type,location:point,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
                                               windowNumber:panel.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1)!)
        }
        let target = center(beta.id)
        sendDrag(.leftMouseDown,center(alpha.id))
        sendDrag(.leftMouseDragged,target)
        try? await Task.sleep(nanoseconds:500_000_000)
        precondition(edgeRail.previewingPair,"Center dwell did not present preview")
        sendDrag(.leftMouseUp,target)
        try? await Task.sleep(nanoseconds:350_000_000)
        let saved = state.numbered.first(where:{ $0.slot == 2 })!
        precondition(saved.entry.pairLabels?.map { $0.0 } == [beta.name,alpha.name])
        precondition(state.numbered.first(where:{ $0.entry.id == alpha.id })?.pinKey == nil)
        precondition(state.numbered.count == state.windows.count,"Pair added an extra visible shortcut")
        precondition(fits(betaAX,halves.0) && fits(original,halves.1) && focused(alpha),"Center drop failed")
        let restored = State(pinDefaults:UserDefaults(suiteName:"local.siderail.fixture.pins")!)
        restored.windows = state.windows
        precondition(WindowSplit.apply(alpha,beta) != nil)
        restored.openNumber(2)
        try? await Task.sleep(nanoseconds:300_000_000)
        precondition(fits(betaAX,halves.0) && fits(original,halves.1) && focused(alpha),"Persisted pair recall failed")
        state.separatePair(saved.pinKey!)
        state.assign(alpha,slot:1)
        edgeRail.update()
        edgeRail.setExpanded(false)
        try? await Task.sleep(nanoseconds:350_000_000)
        precondition(state.numbered.first(where:{ $0.slot == 2 })?.entry.name == beta.name)
        print("Verified center-drag preview, saved pair in target slot, reversed layout, persisted recall and separation.")
        await openMenu()
        await key(kVK_ANSI_1)
        precondition(focused(alpha) && !edgeRail.detailsVisible)
        await openMenu()
        await key(kVK_DownArrow,.maskSecondaryFn)
        precondition(edgeRail.selectedID == beta.id && focused(alpha))
        await key(kVK_UpArrow,.maskSecondaryFn)
        precondition(edgeRail.selectedID == alpha.id)
        await key(kVK_UpArrow,.maskSecondaryFn)
        precondition(edgeRail.selectedID == state.numbered.last?.entry.id && focused(alpha))
        await key(kVK_DownArrow,.maskSecondaryFn)
        precondition(edgeRail.selectedID == alpha.id && focused(alpha))
        await key(kVK_DownArrow,.maskSecondaryFn)
        await key(kVK_Return)
        precondition(focused(beta) && !edgeRail.detailsVisible)
        await openMenu()
        await key(kVK_Escape)
        precondition(!edgeRail.detailsVisible && focused(beta))
        sideShortcut.stop()
        edgeRail.hide()
        print("Verified foreground left Command-2, Swallow right Command-2, plain digits, visible arrow selection, Return activation and Escape dismissal.")
        var button: CFTypeRef?
        guard AXUIElementCopyAttributeValue(original,kAXCloseButtonAttribute as CFString,&button) == .success,
              let button, AXUIElementPerformAction(button as! AXUIElement,kAXPressAction as CFString) == .success else { exit(10) }
        // Select the old row before its closure has necessarily reached the rail.
        state.openNumber(1)
        let fixtureAX = AXUIElementCreateApplication(fixture.processIdentifier)
        var inheritedKey: Int?
        for _ in 0..<120 {
            if let row = state.numbered.first(where:{ $0.slot == 1 }), let replacement = row.entry.element,
               !CFEqual(original,replacement), row.entry.id != beta.id,
               state.numbered.first(where:{ $0.slot == 2 })?.entry.id == beta.id {
                var focused: CFTypeRef?
                if AXUIElementCopyAttributeValue(fixtureAX,kAXFocusedWindowAttribute as CFString,&focused) == .success,
                   let focused, CFEqual(focused,replacement) {
                    inheritedKey = row.pinKey
                    break
                }
            }
            try? await Task.sleep(nanoseconds:50_000_000)
        }
        guard let inheritedKey else { print("Closed window shortcut failed to focus its successor"); exit(11) }
        state.unpin(inheritedKey)
        print("Verified closing one native window hands its shortcut to a different focused window and preserves a sibling pin.")
        guard fixture.terminate() else { exit(4) }
        for _ in 0..<100 where !fixture.isTerminated { try? await Task.sleep(nanoseconds:50_000_000) }
        guard fixture.isTerminated else { exit(5) }
        // Click immediately, including when the published row still has its old AX handle.
        state.openNumber(2)
        var rebound = false
        for _ in 0..<160 {
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier:"local.siderail.windowfixture").first,
               app.processIdentifier != fixture.processIdentifier, let row = state.numbered.first(where:{ $0.slot == 2 }),
               let element = row.entry.element, row.entry.name == beta.name {
                var pid:pid_t = 0
                AXUIElementGetPid(element,&pid)
                if pid == app.processIdentifier { rebound = true; app.terminate(); break }
            }
            try? await Task.sleep(nanoseconds:50_000_000)
        }
        guard rebound else {
            print("Fixture rebound failed; launched:",!NSRunningApplication.runningApplications(withBundleIdentifier:"local.siderail.windowfixture").isEmpty,"fixture windows:",state.windows.count,"slot:",state.numbered.first(where:{ $0.slot == 2 })?.entry.name ?? "missing")
            exit(6)
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Siderail Finder " + UUID().uuidString,isDirectory:true)
        try! FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false)
        state.pins = [2:Pin(bundle:"com.apple.finder",appName:"Finder",title:folder.lastPathComponent,document:folder.absoluteString,preferredSlot:2)]
        guard let row = state.numbered.first(where:{ $0.slot == 2 }), row.entry.element == nil else { exit(7) }
        row.entry.run()
        let finder = NSRunningApplication.runningApplications(withBundleIdentifier:"com.apple.finder").first!
        var opened:WindowTarget?
        for _ in 0..<60 {
            opened = WindowTarget.list(for:finder.processIdentifier,appName:"Finder").first { !$0.menuItem && $0.rawTitle == folder.lastPathComponent }
            if opened != nil { break }
            try? await Task.sleep(nanoseconds:80_000_000)
        }
        guard let opened else { exit(8) }
        var close:CFTypeRef?
        if AXUIElementCopyAttributeValue(opened.element,kAXCloseButtonAttribute as CFString,&close) == .success, let close {
            AXUIElementPerformAction(close as! AXUIElement,kAXPressAction as CFString)
        }
        try? FileManager.default.removeItem(at:folder)
        print("Verified quit-app relaunch, slot rebinding and opening the pinned Finder folder without system input.")
        exit(0)
    }

    func verifyUI() {
        setbuf(stdout, nil)
        Task { @MainActor in
            @MainActor func require(_ condition: Bool, _ message: String = "", line: Int = #line) {
                guard condition else {
                    print("Verification failed at line " + String(line) + " " + message)
                    exit(1)
                }
            }
            let titles = ["Siderail Test Alpha","Siderail Test Beta"]
            guard let fixture = NSRunningApplication.runningApplications(withBundleIdentifier: "local.siderail.windowfixture").first else { fatalError("Missing test fixture") }
            // A sleeping pin remains visible and owns its explicit shortcut.
            state.pins = [3:Pin(bundle:"local.siderail.absentfixture",appName:"Fixture",title:"Closed design draft",preferredSlot:3)]
            while state.scanningWindows { try? await Task.sleep(nanoseconds:100_000_000) }
            func systemKey(_ code: CGKeyCode, _ flags: CGEventFlags) async {
                var held = CGEventFlags()
                let modifiers: [(CGEventFlags, CGKeyCode)] = [(.maskCommand,flags.rawValue & 0x10 != 0 ? 54 : 55), (.maskShift,56), (.maskAlternate,58)]
                func post(_ key: CGKeyCode, _ down: Bool, _ flags: CGEventFlags) {
                    let event = CGEvent(keyboardEventSource:nil, virtualKey:key, keyDown:down)!
                    event.flags = flags
                    event.post(tap:.cghidEventTap)
                }
                for (flag, modifier) in modifiers where flags.contains(flag) {
                    held.insert(flag)
                    post(modifier,true,held)
                }
                post(code,true,held)
                try? await Task.sleep(nanoseconds: 90_000_000)
                post(code,false,held)
                for (flag, modifier) in modifiers.reversed() where flags.contains(flag) {
                    held.remove(flag)
                    post(modifier,false,held)
                }
                try? await Task.sleep(nanoseconds: 350_000_000)
            }
            fixture.activate(options: [])
            try? await Task.sleep(nanoseconds: 400_000_000)
            require(edgeRail.isVisible && fixture.isActive, "Collapsed rail took focus")
            guard let screen = NSScreen.main else { fatalError("Missing test screen") }
            let area = screen.visibleFrame
            for point in [NSPoint(x: area.minX, y: area.midY), NSPoint(x: area.midX, y: area.minY), NSPoint(x: area.maxX, y: area.midY)] {
                edgeRail.snap(at: point)
                try? await Task.sleep(nanoseconds: 260_000_000)
                guard let info = CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(edgeRail.number)) as? [[String:Any]],
                      let bounds = info.first?[kCGWindowBounds as String] as? NSDictionary,
                      let rect = CGRect(dictionaryRepresentation: bounds) else { fatalError("Missing rail frame") }
                if point.y == area.minY { require(rect.size == NSSize(width:36,height:36), "Bottom rail bounds \(rect)") }
                else { require(abs(rect.midX - point.x) < rect.width, "Rail bounds \(rect), requested edge \(point)") }
            }
            guard let alpha = state.windows.first(where: { $0.name == "Siderail Test Alpha" }) else { fatalError("Missing Alpha window") }
            alpha.run()
            try? await Task.sleep(nanoseconds: 250_000_000)
            func pointer(_ type:CGEventType, _ pt:NSPoint) {
                let top = NSScreen.screens.first!.frame.maxY
                CGEvent(mouseEventSource:nil,mouseType:type,mouseCursorPosition:CGPoint(x:pt.x,y:top-pt.y),mouseButton:.left)?.post(tap:.cghidEventTap)
            }
            guard let railWindow = NSApp.windows.first(where:{ $0.windowNumber == edgeRail.number }) else { fatalError("Missing live rail") }
            require(railWindow.frame.size == NSSize(width:36,height:36) && !edgeRail.detailsVisible,"Expected single resting handle")
            let saved = NSEvent.mouseLocation
            pointer(.mouseMoved,NSPoint(x:railWindow.frame.midX,y:railWindow.frame.midY))
            try? await Task.sleep(nanoseconds:500_000_000)
            require(edgeRail.detailsVisible && fixture.isActive,"Handle did not expand in place")
            // Disable polling and leave the fixture active to isolate window-created events.
            windowRefresh?.invalidate()
            while state.scanningWindows { try? await Task.sleep(nanoseconds:30_000_000) }
            let started = ProcessInfo.processInfo.systemUptime
            DistributedNotificationCenter.default().postNotificationName(Notification.Name("local.siderail.fixture.newWindow"),object:nil,userInfo:nil,deliverImmediately:true)
            for _ in 0..<90 {
                if let new = state.windows.first(where:{ $0.name == "New window event fixture" }), edgeRail.button(for:new.id) != nil { break }
                try? await Task.sleep(nanoseconds:20_000_000)
            }
            guard let new = state.windows.first(where:{ $0.name == "New window event fixture" }), edgeRail.button(for:new.id) != nil else { fatalError("Missing new window without polling") }
            print("Created window reached visible rail in",Int((ProcessInfo.processInfo.systemUptime-started)*1000),"ms with polling disabled.")
            @MainActor func clickControl(_ id:String) async {
                @MainActor func find(_ view:NSView) -> NSView? {
                    if view.identifier?.rawValue == id { return view }
                    return view.subviews.lazy.compactMap { find($0) }.first
                }
                guard let control = find(railWindow.contentView!) else { fatalError("Missing control " + id) }
                let rect = railWindow.convertToScreen(control.convert(control.bounds,to:nil))
                let point = NSPoint(x:rect.midX,y:rect.midY)
                pointer(.mouseMoved,point)
                try? await Task.sleep(nanoseconds:200_000_000)
                pointer(.leftMouseDown,point)
                try? await Task.sleep(nanoseconds:50_000_000)
                pointer(.leftMouseUp,point)
                try? await Task.sleep(nanoseconds:250_000_000)
            }
            await clickControl("rail-keep-open")
            pointer(.mouseMoved,NSPoint(x:area.midX,y:area.midY))
            try? await Task.sleep(nanoseconds:450_000_000)
            require(edgeRail.detailsVisible && fixture.isActive,"Keep open failed on pointer exit")
            await clickControl("budget-heading")
            require(!edgeRail.budgetDetailsVisible,"Budget heading opened details")
            guard let provider = BudgetProvider.allCases.first(where:{ state.usage[$0.rawValue] != nil }) else { fatalError("Missing test usage provider") }
            await clickControl("budget-" + provider.rawValue)
            require(edgeRail.budgetDetailsVisible,"Budget click did not open details")
            edgeRail.toggleGuide()
            try? await Task.sleep(nanoseconds:220_000_000)
            require(edgeRail.guide?.isVisible == true && !edgeRail.budgetDetailsVisible && fixture.isActive,
                    "Guide should replace budget details without taking keyboard focus")
            await clickControl("rail-shortcuts")
            require(edgeRail.guide == nil && edgeRail.detailsVisible,"Guide did not return to the held rail")
            await clickControl("rail-keep-open")
            print("Verified Keep open, plain budget heading and clickable provider.")
            guard let dest = state.windows.first(where: { $0.name == "Siderail Test Beta" }),
                  let button = edgeRail.button(for: dest.id), let selected = dest.element else { fatalError("Missing collapsed window button") }
            for id in state.numbered.filter({ $0.entry.element == nil }).map({ $0.entry.id }) {
                require(edgeRail.button(for:id) != nil,"A sleeping pin disappeared")
            }
            for item in state.windows {
                guard let row = edgeRail.button(for:item.id),
                      let image = row.subviews.compactMap({$0 as? NSImageView}).first,
                      let title = row.subviews.compactMap({$0 as? NSTextField}).first(where:{$0.stringValue == item.name}) else {
                    fatalError("Missing unified icon/title row")
                }
                require(image.image != nil && abs(image.frame.midY-title.frame.midY) < 0.1,"Row centers drifted")
            }
            print("Verified single edge handle, sleeping pins, and matching icon/title centers in the same window.")
            guard let scroller = button.enclosingScrollView else { fatalError("Missing window list") }
            require(state.windows.count > 10 && !scroller.hasVerticalScroller && scroller.documentView!.bounds.height <= scroller.contentSize.height,"Window list did not expand to fit")
            require(state.numbered.first(where:{ $0.slot == 3 })?.entry.id == "pin-3","Sleeping pin lost its shortcut")
            for name in ["Design notebook","Launch calendar"] {
                require(state.windows.contains(where:{ $0.name == name }),"Missing selected tab title " + name)
            }
            let candidate = state.windows.first { $0.name == "Fixture document 5" }!
            require(state.numbered.first?.entry.id != candidate.id,"Pin promotion needs a lower row")
            for pinned in [true,false] {
                guard let pin = edgeRail.button(for:"pin-button-" + candidate.id) else { fatalError("Missing pin control") }
                let rect = railWindow.convertToScreen(pin.convert(pin.bounds,to:nil))
                let point = NSPoint(x:rect.midX,y:rect.midY)
                pointer(.mouseMoved,point)
                try? await Task.sleep(nanoseconds:220_000_000)
                pointer(.leftMouseDown,point)
                try? await Task.sleep(nanoseconds:60_000_000)
                pointer(.leftMouseUp,point)
                try? await Task.sleep(nanoseconds:240_000_000)
                let stored = UserDefaults(suiteName:"local.siderail.fixture.pins")!.data(forKey:"destinationPins").flatMap { try? JSONDecoder().decode([Int:Pin].self,from:$0) }
                require((stored?.values.contains(where:{ $0.title == candidate.pin?.title }) == true) == pinned,"Pin persistence check failed")
                if pinned {
                    require(state.numbered.first?.entry.id == candidate.id && state.numbered.first?.slot == 1,"Pin did not move to Option-1")
                    require(edgeRail.button(for:candidate.id)?.frame.minY == 0,"Pinned row did not move to the top")
                }
                require(fixture.isActive && edgeRail.detailsVisible,"Pin click took focus or closed the rail")
                var focused: CFTypeRef?
                let owner = AXUIElementCreateApplication(fixture.processIdentifier)
                require(AXUIElementCopyAttributeValue(owner,kAXFocusedWindowAttribute as CFString,&focused) == .success && focused.map { CFEqual($0,alpha.element!) } == true,"Pin click switched windows")
            }
            print("Verified selected tab titles, full-height window list and one-click pin promotion.")
            if CommandLine.arguments.contains("--pin-check") {
                pointer(.mouseMoved,saved)
                NSApp.terminate(nil)
                return
            }
            guard let current = edgeRail.button(for:dest.id) else { fatalError("Missing row after unpin") }
            let targetPoint = railWindow.convertPoint(toScreen:current.convert(NSPoint(x:current.bounds.midX,y:current.bounds.midY),to:nil))
            pointer(.mouseMoved,targetPoint)
            try? await Task.sleep(nanoseconds:220_000_000)
            pointer(.leftMouseDown,targetPoint)
            try? await Task.sleep(nanoseconds:60_000_000)
            pointer(.leftMouseUp,targetPoint)
            try? await Task.sleep(nanoseconds: 300_000_000)
            var focus: CFTypeRef?
            let owner = AXUIElementCreateApplication(fixture.processIdentifier)
            require(AXUIElementCopyAttributeValue(owner, kAXFocusedWindowAttribute as CFString, &focus) == .success)
            require(focus.map { CFEqual($0, selected) } == true && edgeRail.isVisible)
            print("Verified left, bottom and right rail placements and direct Beta window selection.")
            let digitCodes: [CGKeyCode] = [29,18,19,20,21,23,22,26,28,25]
            for title in titles {
                guard let target = state.numbered.first(where:{ $0.entry.name == title }),
                      let slot = target.slot, let expected = target.entry.element else {
                    fatalError("Missing right-Command number for fixture window")
                }
                await systemKey(digitCodes[slot], CGEventFlags.maskCommand.union(CGEventFlags(rawValue:0x10)))
                var current: CFTypeRef?
                require(AXUIElementCopyAttributeValue(owner,kAXFocusedWindowAttribute as CFString,&current) == .success)
                require(current.map { CFEqual($0,expected) } == true && fixture.isActive,"Global shortcut missed exact window")
                print("Verified global right Command-\(slot) focused \(title) from the collapsed rail")
            }
            guard let dragButton = edgeRail.button(for:alpha.id) else { fatalError("Missing drag source") }
            dragButton.scrollToVisible(dragButton.bounds)
            let start = NSPoint(x:railWindow.frame.midX,y:railWindow.frame.maxY-16)
            pointer(.mouseMoved,start)
            try? await Task.sleep(nanoseconds:500_000_000)
            require(edgeRail.detailsVisible && fixture.isActive,"Hover did not reveal details passively")
            guard let details = railWindow.contentView else { fatalError("Missing rail content") }
            @MainActor func labels(_ view:NSView) -> [String] {
                (view as? NSTextField).map { [$0.stringValue] } ?? view.subviews.flatMap { labels($0) }
            }
            let content = labels(details)
            require(content.contains("Budget left") && !content.contains("Context used") && !content.contains(where: { $0.contains("≈") }) && content.contains("Siderail Test Beta"),"Missing hover metrics or window titles")
            let end = NSPoint(x:area.midX,y:area.minY+3)
            pointer(.leftMouseDown,start)
            try? await Task.sleep(nanoseconds:60_000_000)
            pointer(.leftMouseDragged,NSPoint(x:start.x-14,y:start.y))
            try? await Task.sleep(nanoseconds:70_000_000)
            pointer(.leftMouseDragged,end)
            try? await Task.sleep(nanoseconds:70_000_000)
            pointer(.leftMouseUp,end)
            try? await Task.sleep(nanoseconds:300_000_000)
            require(railWindow.frame.size == NSSize(width:36,height:36) && abs(railWindow.frame.minY-area.minY) < 10,"Dragging the rail header did not snap the rail to the bottom: \(railWindow.frame), expanded=\(edgeRail.detailsVisible)")
            var afterDrag: CFTypeRef?
            require(AXUIElementCopyAttributeValue(owner,kAXFocusedWindowAttribute as CFString,&afterDrag) == .success)
            require(afterDrag.map { CFEqual($0,selected) } == true,"Drag also activated the window under the pointer")
            pointer(.mouseMoved,NSPoint(x:area.midX,y:area.midY))
            try? await Task.sleep(nanoseconds:400_000_000)
            require(!edgeRail.detailsVisible && fixture.isActive,"Hover card remained open or took focus")
            pointer(.mouseMoved,saved)
            print("Verified passive hover, plain budget percentages, pointer exit, and dragging from the rail header to the bottom")
            require(state.hotkeyOK, "Another process owns Option-Space")
            await systemKey(CGKeyCode(kVK_Space), .maskAlternate)
            require(picker.active,"Option-Space failed to enter picker")
            await systemKey(CGKeyCode(kVK_Space), .maskAlternate)
            require(!picker.active,"Option-Space failed to cancel picker")
            guard let archive = state.windows.first(where:{ $0.name == "Siderail Test Archive" }) else { fatalError("Missing destination from Window menu") }
            archive.run()
            var archiveFocused = false
            for _ in 0..<20 {
                try? await Task.sleep(nanoseconds:100_000_000)
                var frontWindow: CFTypeRef?
                var title: CFTypeRef?
                if AXUIElementCopyAttributeValue(owner,kAXFocusedWindowAttribute as CFString,&frontWindow) == .success, let frontWindow,
                   AXUIElementCopyAttributeValue(frontWindow as! AXUIElement,kAXTitleAttribute as CFString,&title) == .success,
                   title as? String == "Siderail Test Archive" { archiveFocused = true; break }
            }
            require(archiveFocused,"Window-menu selection did not focus the extra destination")
            print("Verified an additional Window-menu destination was discovered and focused.")
            state.assign(dest,slot:2)
            require(fixture.terminate(),"Could not terminate test fixture")
            for _ in 0..<100 where !fixture.isTerminated { try? await Task.sleep(nanoseconds:50_000_000) }
            require(fixture.isTerminated,"Fixture did not quit")
            state.refresh()
            while state.scanningWindows { try? await Task.sleep(nanoseconds:40_000_000) }
            require(state.numbered.first(where:{ $0.slot == 2 })?.entry.element == nil,"Pin remained live after quit")
            await systemKey(digitCodes[2],CGEventFlags.maskCommand.union(CGEventFlags(rawValue:0x10)))
            for _ in 0..<120 where state.numbered.first(where:{ $0.slot == 2 })?.entry.element == nil {
                try? await Task.sleep(nanoseconds:50_000_000)
            }
            guard let relaunched = NSRunningApplication.runningApplications(withBundleIdentifier:"local.siderail.windowfixture").first,
                  relaunched.processIdentifier != fixture.processIdentifier else { fatalError("Sleeping shortcut did not relaunch the fixture") }
            require(state.numbered.first(where:{ $0.slot == 2 })?.entry.name == dest.name && state.numbered.first(where:{ $0.slot == 2 })?.entry.element != nil,"Reopened window lost its pin")
            relaunched.terminate()
            print("Verified right Command-2 relaunched a quit app and restored the live pinned row.")

            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Siderail Finder " + UUID().uuidString,isDirectory:true)
            try! FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false)
            state.pins = [2:Pin(bundle:"com.apple.finder",appName:"Finder",title:folder.lastPathComponent,document:folder.absoluteString,preferredSlot:2)]
            pointer(.mouseMoved,NSPoint(x:railWindow.frame.midX,y:railWindow.frame.midY))
            try? await Task.sleep(nanoseconds:500_000_000)
            await clickControl("pin-2")
            let finder = NSRunningApplication.runningApplications(withBundleIdentifier:"com.apple.finder").first!
            var folderWindow: WindowTarget?
            for _ in 0..<50 {
                let found = WindowTarget.list(for:finder.processIdentifier,appName:"Finder")
                folderWindow = found.first(where:{ !$0.menuItem && $0.rawTitle == folder.lastPathComponent })
                if folderWindow != nil { break }
                try? await Task.sleep(nanoseconds:100_000_000)
            }
            guard let folderWindow else { fatalError("Finder pin did not open the fixture folder") }
            var close: CFTypeRef?
            if AXUIElementCopyAttributeValue(folderWindow.element,kAXCloseButtonAttribute as CFString,&close) == .success, let close {
                AXUIElementPerformAction(close as! AXUIElement,kAXPressAction as CFString)
            }
            try? FileManager.default.removeItem(at:folder)
            pointer(.mouseMoved,saved)
            print("Verified clicking a sleeping Finder pin opened its folder in a real Finder window.")
            NSApp.terminate(nil)
        }
    }
}

extension Coordinator {
    @MainActor func verifyCanvasInput() async {
        setbuf(stdout,nil)
        let other = NSWindow(contentRect:NSRect(x:100,y:100,width:200,height:100),styleMask:[.titled],backing:.buffered,defer:false)
        var opened = false
        state.pins = [:]
        state.windows = [Entry(id:"test",name:"Test",detail:"",symbol:"macwindow") {
            opened = true
            other.makeKeyAndOrderFront(nil)
        }]
        precondition(state.numbered.first?.entry.id == "test")
        edgeRail = EdgeRail(state:state,defaults:UserDefaults(suiteName:"local.siderail.fixture.input")!)
        edgeRail.show()
        func settle() async { try? await Task.sleep(nanoseconds:150_000_000) }
        @discardableResult func send(_ type:CGEventType,_ code:Int,_ flags:CGEventFlags = []) -> Bool {
            let e = CGEvent(keyboardEventSource:nil,virtualKey:CGKeyCode(code),keyDown:type != .keyUp)!
            e.type = type
            e.flags = flags
            return sideShortcut.handle(type,e)
        }
        func tap() {
            send(.flagsChanged,kVK_Command,.maskCommand)
            send(.flagsChanged,kVK_Command)
        }
        tap()
        precondition(send(.keyDown,kVK_ANSI_C))
        await settle()
        let pad = canvas!, board = pad.board, panel = board.window!
        precondition(pad.visible && !edgeRail.isVisible)
        let point = CGPoint(x:160,y:170)
        let text = "One 🐦\nTwo"
        board.edit(board.world(point),initial:text)
        board.finishEditing()
        other.makeKeyAndOrderFront(nil)
        await settle()
        func doubleClick(_ count:Int) {
            let location = board.convert(CGPoint(x:point.x+10,y:point.y+10),to:nil)
            for type in [NSEvent.EventType.leftMouseDown,.leftMouseUp] {
                panel.sendEvent(NSEvent.mouseEvent(with:type,location:location,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:panel.windowNumber,context:nil,eventNumber:1,clickCount:count,pressure:1)!)
            }
        }
        doubleClick(1)
        doubleClick(2)
        let editor = panel.firstResponder as! NoteEditor
        let full = NSRange(location:0,length:text.utf16.count)
        precondition(editor.selectedRange() == full)
        for count in [2,3,4] {
            editor.setSelectedRange(NSRange(location:1,length:0))
            doubleClick(count)
            precondition(editor.selectedRange() == full)
        }
        precondition(!send(.keyDown,kVK_Tab))
        precondition(!send(.keyDown,kVK_Tab,.maskShift))
        precondition(!send(.keyDown,kVK_ANSI_B,.maskCommand))
        editor.insertText("•\u{2002}List",replacementRange:full)
        precondition(editor.command(#selector(NSResponder.insertTab(_:))))
        precondition(editor.string.hasPrefix("\u{2003}"))
        precondition(editor.command(#selector(NSResponder.insertBacktab(_:))))
        precondition(editor.string == "•\u{2002}List")
        print("PASS whole note, repeated clicks, editor Tab and Command-B pass through")
        tap()
        await settle()
        precondition(edgeRail.detailsVisible && edgeRail.isVisible)
        precondition(send(.keyDown,kVK_Escape))
        precondition(!edgeRail.isVisible && pad.visible && panel.firstResponder === editor)
        editor.insertText("Changed",replacementRange:NSRange(location:0,length:editor.string.utf16.count))
        tap()
        precondition(send(.keyDown,kVK_ANSI_1))
        await settle()
        precondition(opened && !pad.visible && other.isKeyWindow)
        precondition(pad.session.sheet.items.first?.text == "Changed")
        let saved = try! CanvasStore(url:pad.session.testArchiveURL).read()
        precondition(saved.sheet.items.first?.text == "Changed")
        print("PASS sidebar Escape, immediate slot and saved edit on disk")
        for active in [true,false] {
            pad.show(on:NSScreen.main!)
            edgeRail.hide()
            if !active { other.makeKeyAndOrderFront(nil) }
            await settle()
            precondition(panel.isKeyWindow == active)
            precondition(!send(.keyDown,kVK_Tab,.maskCommand))
            precondition(!send(.keyDown,kVK_Tab,.maskShift))
            precondition(send(.keyDown,kVK_Tab) == active)
            precondition(send(.keyUp,kVK_Tab) == active)
            await settle()
            precondition(!pad.visible && edgeRail.isVisible)
            if !active { precondition(other.isKeyWindow) }
        }
        tap()
        precondition(send(.keyDown,kVK_ANSI_C))
        await settle()
        precondition(pad.visible)
        tap()
        precondition(send(.keyDown,kVK_ANSI_C))
        await settle()
        precondition(!pad.visible && edgeRail.isVisible && !edgeRail.detailsVisible)
        print("PASS active Tab, inactive Tab pass-through, modified Tab and Command then C")
        exit(0)
    }
}
#endif
