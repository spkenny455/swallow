import AppKit
import ScreenCaptureKit
import Carbon

@main @MainActor struct CanvasChecks {
    static func main() async throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        setbuf(stdout,nil)
        let dir = URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
        let path = dir.appendingPathComponent("test-\(UUID()).plist")
        if CommandLine.arguments.contains("--sheet-names") {
            let legacy:[String:Any] = ["page":0,"sheets":[["origin":[0,0],"scale":1,"items":[]] as [String:Any]]]
            try PropertyListSerialization.data(fromPropertyList:legacy,format:.binary,options:0).write(to:path)
        }
        let pad = try SwallowCanvas(url:path)
        let s = pad.session, v = pad.board
        let screen = NSScreen.main!
        pad.show(on:screen)
        let panel = v.window!
        func wait(_ ms:UInt64 = 350) async { try? await Task.sleep(nanoseconds:ms*1_000_000) }
        func shot(_ name:String) async throws {
            await wait()
            let content = try await SCShareableContent.currentProcess
            guard let window = content.windows.first(where:{ Int($0.windowID) == panel.windowNumber }),
                  let crop = try await ScreenInspector.capture(window:window,selection:window.frame),
                  let png = NSBitmapImageRep(cgImage:crop).representation(using:.png,properties:[:]) else { exit(16) }
            try png.write(to:dir.appendingPathComponent(name+".png"))
        }
        func event(_ kind:NSEvent.EventType,_ p:CGPoint,_ flags:NSEvent.ModifierFlags = [],clicks:Int = 1) -> NSEvent {
            NSEvent.mouseEvent(with:kind,location:v.convert(p,to:nil),modifierFlags:flags,timestamp:ProcessInfo.processInfo.systemUptime,
                               windowNumber:panel.windowNumber,context:nil,eventNumber:1,clickCount:clicks,pressure:1)!
        }
        if CommandLine.arguments.contains("--sheet-names") {
            func title(_ root:NSView) -> NSTextField? {
                if let field = root as? NSTextField, field.accessibilityLabel() == "Sheet name" { return field }
                for child in root.subviews {
                    if let field = title(child) { return field }
                }
                return nil
            }
            func typeName(_ name:String) async {
                await wait(100)
                guard let field = title(panel.contentView!) else { fatalError("Missing sheet name") }
                precondition(field.stringValue == s.sheetName)
                let point = v.convert(CGPoint(x:field.bounds.midX,y:field.bounds.midY),from:field)
                panel.sendEvent(event(.leftMouseDown,point))
                panel.sendEvent(event(.leftMouseUp,point))
                await wait(50)
                guard let editor = field.currentEditor() as? NSTextView else { fatalError("Click failed") }
                precondition(editor.selectedRange().length == (s.sheetName as NSString).length)
                editor.insertText(name,replacementRange:NSRange(location:NSNotFound,length:0))
            }
            func key(_ text:String,_ code:UInt16,_ flags:NSEvent.ModifierFlags = []) {
                let e = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:flags,
                    timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:panel.windowNumber,
                    context:nil,characters:text,charactersIgnoringModifiers:text,isARepeat:false,keyCode:code)!
                if flags.contains(.command) { precondition(panel.performKeyEquivalent(with:e)) } else { panel.sendEvent(e) }
            }
            print("Loaded legacy archive")
            precondition(s.sheetName == "Sheet 1")
            await typeName("  Launch notes  ")
            key("\r",36)
            precondition(s.sheetName == "Launch notes" && panel.firstResponder === v)
            print("Click, select, Return passed")
            await typeName("Cancel me")
            key("\u{1b}",53)
            precondition(s.sheetName == "Launch notes" && pad.visible)
            await typeName("   ")
            key("\r",36)
            precondition(s.sheetName == "Launch notes")
            print("Escape and blank passed")
            await typeName("Ideas 💡")
            let blank = CGPoint(x:300,y:300)
            panel.sendEvent(event(.leftMouseDown,blank))
            panel.sendEvent(event(.leftMouseUp,blank))
            precondition(s.sheetName == "Ideas 💡")
            s.addSheet()
            precondition(s.sheetName == "Sheet 2")
            await typeName("Second")
            key("a",0,.command)
            guard let edit = panel.firstResponder as? NSTextView else { fatalError("Lost focus") }
            precondition(edit.selectedRange().length == 6)
            edit.insertText("Planning",replacementRange:NSRange(location:NSNotFound,length:0))
            v.changePage(-1)
            precondition(s.sheetName == "Ideas 💡")
            await wait(800)
            let saved = try CanvasStore(url:path).read()
            precondition(saved.page == 1 && saved.sheets.map(\.name) == ["Ideas 💡","Planning"])
            print("Click away, Command-A, navigation and autosave passed")
            let longName = String(repeating:"Review ",count:20) + "notes"
            await typeName(longName)
            key("\r",36)
            precondition(s.sheetName == longName)
            await typeName("Review")
            pad.dismiss()
            await wait()
            let reopened = try CanvasSession(store:CanvasStore(url:path))
            precondition(!pad.visible && reopened.sheetName == "Review" && reopened.book.sheets[1].name == "Planning")
            print("Dismiss and reopen passed")
            return
        }
        if CommandLine.arguments.contains("--keys") {
            DispatchQueue.main.asyncAfter(deadline:.now()+0.65) { @MainActor in
                app.activate(ignoringOtherApps:true)
                panel.makeKeyAndOrderFront(nil)
                panel.makeFirstResponder(v)
                @MainActor func press(_ chars:String,_ code:UInt16,_ flags:NSEvent.ModifierFlags = []) {
                    for type in [NSEvent.EventType.keyDown,.keyUp] {
                        let event=NSEvent.keyEvent(with:type,location:.zero,modifierFlags:flags,
                           timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:panel.windowNumber,
                           context:nil,characters:chars,charactersIgnoringModifiers:chars,isARepeat:false,keyCode:code)!
                        app.sendEvent(event)
                    }
                }
                print("key window",panel.isKeyWindow,app.isActive)
                press("-",27);press(" ",49);press("a",0);press("\r",36);press("b",11)
                guard let edit=panel.firstResponder as? NSTextView else { fatalError("no text editor") }
                print("Bullets",edit.string.debugDescription)
                precondition(edit.string == "• a\n• b")
                press("\r",36);press("\r",36);press("1",18);press(" ",49);press("b",11,.command);press("x",7)
                print("Numbered",edit.string.debugDescription)
                precondition(edit.string.hasSuffix("1. x"))
                @MainActor func bold() -> Bool {
                    let font=edit.textStorage!.attribute(.font,at:edit.string.utf16.count-1,effectiveRange:nil) as! NSFont
                    return NSFontManager.shared.traits(of:font).contains(.boldFontMask)
                }
                precondition(bold())
                edit.setSelectedRange(NSRange(location:edit.string.utf16.count-1,length:1))
                press("b",11,.command)
                precondition(!bold())
                press("b",11,.command)
                precondition(bold())
                v.finishEditing()
                try! s.flush()
                let persisted=try! CanvasStore(url:path).read()
                precondition(persisted.sheet.items.first?.styles?.last?.bold==true)
                print("PASS NSApplication key events, bullets, continuation, numbering, bold before typing and with selection, persistence")
                exit(0)
            }
            app.run()
            return
        }
        if CommandLine.arguments.contains("--paste") {
            let b = NSPasteboard.withUniqueName()
            defer { b.releaseGlobally() }
            let text = (1...7).map { "Visible line " + String($0) }.joined(separator:"\n")
            b.setString(text,forType:.string)
            precondition(v.insert(b,at:v.world(v.center)))
            let note = s.sheet.items[0]
            print("Blank board paste",note.frame.height)
            precondition(note.text == text && note.frame.height >= 7*21)
            for scale in [1.0,0.75,1.5] {
                s.zoom(scale/s.sheet.scale,around:.zero)
                v.edit(v.world(CGPoint(x:80,y:100)))
                let editor = panel.firstResponder as! NoteEditor
                precondition(editor.readSelection(from:b,type:.string))
                let height = editor.frame.height
                print("Immediate editor height",height,"expected",note.frame.height*scale)
                precondition(editor.string == text)
                precondition(height >= 7*21*scale,"Pasted lines clipped before next event")
                // Sample the first draw synchronously, without a timer or another key.
                let pixels = editor.bitmapImageRepForCachingDisplay(in:editor.bounds)!
                editor.cacheDisplay(in:editor.bounds,to:pixels)
                let inkRows = (0..<pixels.pixelsHigh).filter { y in
                    (0..<pixels.pixelsWide).contains { x in
                        guard let color = pixels.colorAt(x:x,y:y)?.usingColorSpace(.deviceRGB) else { return false }
                        return color.alphaComponent > 0.6 && color.brightnessComponent < 0.5
                    }
                }
                for line in 0..<7 {
                    precondition(inkRows.contains { $0 * 7 / pixels.pixelsHigh == line }, "Missing text in line band")
                }
                editor.selectAll(nil)
                editor.insertText("Short",replacementRange:editor.selectedRange())
                precondition(editor.frame.height < height)
                v.finishEditing()
            }
            let defaults = UserDefaults(suiteName:"local.siderail.fixture.placement")!
            let state = State(pinDefaults:defaults)
            state.attention = [Entry(id:"test",name:"Sample reply",detail:"New reply",symbol:"text.bubble") {}]
            let rail = EdgeRail(state:state,defaults:defaults)
            rail.show()
            defer { rail.hide() }
            rail.setExpanded(true,animated:false)
            let window = NSApp.windows.first { $0.windowNumber == rail.number }!
            func labels(_ view:NSView) -> [String] {
                let own = (view as? NSTextField)?.stringValue ?? view.accessibilityLabel() ?? ""
                return [own] + view.subviews.flatMap { labels($0) }
            }
            let names = labels(window.contentView!)
            precondition(names.contains("Budget left") && !names.contains("Notifications") && !names.contains("Sample reply"))
            print("PASS first draw at three zoom levels, shrinking and sidebar without notifications")
            return
        }
        if CommandLine.arguments.contains("--format") {
            v.edit(CGPoint(x:100,y:100))
            let e = panel.firstResponder as! NSTextView
            func type(_ text:String) {
                for c in text { e.insertText(String(c),replacementRange:NSRange(location:NSNotFound,length:0)) }
            }
            func key(_ text:String,_ code:UInt16,_ flags:NSEvent.ModifierFlags = []) {
                let event = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:flags,
                    timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:panel.windowNumber,
                    context:nil,characters:text,charactersIgnoringModifiers:text,isARepeat:false,keyCode:code)!
                if flags.contains(.command) { precondition(panel.performKeyEquivalent(with:event)) }
                else { panel.sendEvent(event) }
            }
            func enter() { key("\r",36) }
            func expect(_ value:String,_ line:Int = #line) {
                guard e.string == value else { print("FAIL",line,e.string.debugDescription,"expected",value.debugDescription); exit(52) }
            }
            func style(_ word:String) -> NoteRun {
                let r = (e.string as NSString).range(of:word)
                return NoteStyle.run(e.textStorage!.attributes(at:r.location,effectiveRange:nil),r,1)
            }
            let defaults = UserDefaults(suiteName:"local.siderail.fixture.placement")!
            let state = State(pinDefaults:defaults)
            let rail = EdgeRail(state:state,defaults:defaults)
            rail.toggleGuide(canvas:pad.frame)
            await wait(100)
            precondition(rail.guide?.isVisible == true && !rail.isVisible && panel.firstResponder === e)
            rail.closeGuide()
            print("Guide opened over Canvas without taking focus")
            type("# First"); enter(); type("Normal")
            precondition(style("First").size == 34 && style("Normal").size == 21)
            e.selectAll(nil)
            type("1 ")
            expect("1. ")
            await wait(50)
            key("z",6,.command)
            expect("1 ")
            print("Literal marker restored")
            e.selectAll(nil)
            type("1 One")

            enter(); key("\t",48); type("Child"); enter(); type("Next")
            expect("1. One\n 1. Child\n 2. Next")
            enter(); enter(); type("Two")
            expect("1. One\n 1. Child\n 2. Next\n2. Two")
            e.setSelectedRange((e.string as NSString).range(of:" 1. Child\n"))
            key("\u{7f}",51)
            expect("1. One\n 1. Next\n2. Two")
            e.setSelectedRange(NSRange(location:e.string.utf16.count,length:0))
            enter(); enter()
            type("- Bullet"); enter(); key("\t",48); type("Sub"); enter()
            precondition(e.string.hasSuffix("• Bullet\n • Sub\n • "))
            key("\u{19}",48,.shift); type("Last"); enter(); enter()
            precondition(e.string.hasSuffix("• Last\n"))
            print("Nested numbers, bullets, outdent and exit passed")
            type("# Title"); enter(); type("Body"); enter(); type("## Subtitle"); enter(); type("### Literal")
            precondition(style("Title").size == 34 && style("Body").size == 21 && style("Subtitle").size == 27)
            precondition(e.string.hasSuffix("### Literal"))
            func fixed(_ word:String) {
                let r = style(word)
                precondition(r.size == (word == "Title" ? 34 : 27) && r.bold && !r.italic && !r.underline)
            }
            for word in ["Title","Subtitle"] {
                e.setSelectedRange((e.string as NSString).range(of:word))
                key("b",11,.command); key("i",34,.command); key("u",32,.command)
                fixed(word)
            }
            e.setSelectedRange((e.string as NSString).range(of:"Title\nBody\nSubtitle"))
            key("i",34,.command)
            fixed("Title"); fixed("Subtitle")
            precondition(style("Body").italic)
            key("i",34,.command)
            print("Fixed bold title and subtitle, mixed selection passed")
            e.setSelectedRange((e.string as NSString).range(of:"Body"))
            key("b",11,.command); key("i",34,.command); key("u",32,.command)
            precondition(style("One").size == 21 && style("Bullet").size == 21)
            precondition(style("Body").bold && style("Body").italic && style("Body").underline)
            await wait(50)
            key("z",6,.command)
            precondition(!style("Body").underline && style("Body").italic)
            key("Z",6,[.command,.shift])
            precondition(style("Body").underline)
            e.setSelectedRange(NSRange(location:e.string.utf16.count,length:0))
            enter(); key("i",34,.command); type("Future")
            precondition(style("Future").italic)
            enter(); e.insertText("# pasted",replacementRange:NSRange(location:NSNotFound,length:0))
            precondition(e.string.hasSuffix("# pasted"))
            enter(); type("- # Bullet heading"); enter(); enter()
            type("1 ## Number heading"); enter(); enter()
            precondition(e.string.contains("• # Bullet heading") && e.string.contains("1. ## Number heading"))
            precondition(style("Bullet heading").size == 21 && style("Number heading").size == 21)
            type("## Fixed")
            key("b",11,.command); key("u",32,.command); key("i",34,.command); type(" style")
            fixed("style")
            print("Literal list hashes and locked typing passed")
            let text = e.string
            v.finishEditing()
            try await shot("format")
            let item = s.sheet.items[0]
            precondition(item.text == text && item.styles != nil)
            try s.flush()
            let saved = try CanvasStore(url:path).read().sheet.items[0]
            precondition(saved.styles == item.styles && saved.text == text)
            v.selectAllItems()
            precondition(v.selectionImage() != nil)
            v.edit(.zero,existing:saved)
            let reopened = panel.firstResponder as! NSTextView
            precondition(NoteStyle.runs(reopened.attributedString(),1) == item.styles)
            print("Formatting, plain paste, rendered selection and reopen passed")
            return
        }
        func drag(_ a:CGPoint,_ b:CGPoint,_ flags:NSEvent.ModifierFlags = []) {
            v.mouseDown(with:event(.leftMouseDown,a,flags))
            v.mouseDragged(with:event(.leftMouseDragged,b,flags))
            v.mouseUp(with:event(.leftMouseUp,b,flags))
        }
        func doubleClick(_ p:CGPoint) {
            let count = s.sheet.items.count
            v.mouseDown(with:event(.leftMouseDown,p)); v.mouseUp(with:event(.leftMouseUp,p))
            precondition(panel.firstResponder === v && s.sheet.items.count == count)
            v.mouseDown(with:event(.leftMouseDown,p,clicks:2)); v.mouseUp(with:event(.leftMouseUp,p,clicks:2))
            precondition(s.sheet.items.count == count)
        }
        func note(_ text:String,_ p:CGPoint) {
            doubleClick(p)
            guard let edit = panel.firstResponder as? NSTextView else { fatalError("No insertion point") }
            edit.insertText(text,replacementRange:NSRange(location:NSNotFound,length:0))
            v.finishEditing()
            precondition(s.sheet.items.last?.text == text)
        }
        func line(_ p:[CGPoint]) {
            v.mouseDown(with:event(.leftMouseDown,p.first!))
            for point in p.dropFirst() { v.mouseDragged(with:event(.leftMouseDragged,point)) }
            v.mouseUp(with:event(.leftMouseUp,p.last!))
        }
        let x = v.center.x-327, y = v.center.y-154
        func pt(_ dx:CGFloat,_ dy:CGFloat) -> CGPoint { CGPoint(x:x+dx,y:y+dy) }
        if CommandLine.arguments.contains("--direct-drag") {
            note("Move me",pt(0,0))
            let first = s.sheet.items[0]
            precondition(s.selection.isEmpty)
            line([pt(8,10),pt(25,19),pt(68,40)])
            let moved = first.frame.offsetBy(dx:60,dy:30)
            precondition(s.sheet.items.count == 1 && s.sheet.items[0].frame == moved)
            s.undo()
            precondition(s.sheet.items[0].frame == first.frame)
            s.undo(redo:true)
            precondition(s.sheet.items[0].frame == moved)
            doubleClick(pt(68,40))
            let editor = panel.firstResponder as! NSTextView
            precondition(editor.selectedRange() == NSRange(location:0,length:7))
            v.finishEditing()
            drag(pt(200,100),pt(250,150))
            drag(pt(225,125),pt(275,155))
            precondition(s.sheet.items.map(\.kind) == [.note,.ink,.ink])
            drag(pt(45,20),pt(310,180),.shift)
            precondition(s.selection.count == 3)
            let frames = s.sheet.items.map(\.frame)
            drag(pt(68,40),pt(78,55))
            precondition(s.sheet.items.map(\.frame) == frames.map { $0.offsetBy(dx:10,dy:15) })
            s.undo()
            s.zoom(2,around:pt(60,30))
            drag(pt(76,50),pt(116,70))
            let final = moved.offsetBy(dx:20,dy:10)
            precondition(s.sheet.items[0].frame == final)
            try s.flush()
            let persisted = try CanvasStore(url:path).read()
            precondition(persisted.sheet.items[0].frame == final)
            for kind in [CanvasItem.Kind.picture,.file,.link] {
                let frame = CGRect(origin:v.world(pt(320,180)),size:CGSize(width:50,height:35))
                let item = CanvasItem(kind:kind,frame:frame)
                s.changeItems { $0.append(item) }
                s.selection = []
                panel.sendEvent(event(.leftMouseDown,pt(340,200)))
                panel.sendEvent(event(.leftMouseDragged,pt(360,220)))
                panel.sendEvent(event(.leftMouseUp,pt(360,220)))
                precondition(s.sheet.items.last?.id == item.id && s.sheet.items.last?.frame == frame.offsetBy(dx:10,dy:10))
            }
            print("PASS direct picture, file and link drags")
            print("PASS direct note drag, group move, undo/redo, editing, drawing, 2x zoom and persistence")
            return
        }
        try await shot("blank")
        note("Launch notes",pt(0,0))
        s.color = 1
        line([pt(-3,33),pt(54,30),pt(101,30),pt(137,32)])
        s.color = 0
        note("Invite five teams",pt(0,105))
        note("Watch the first session",pt(365,105))
        s.color = 1
        line([pt(181,118),pt(257,116),pt(340,118)])
        line([pt(329,110),pt(340,118),pt(328,125)])
        line([pt(457,152),pt(460,226),pt(398,247),pt(254,247)])
        line([pt(267,239),pt(253,247),pt(266,254)])
        s.color = 0
        note("What got in the way?",pt(0,234))
        try await shot("notes")
        func shortcutZ(redo:Bool = false) {
            let z = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:redo ? [.command,.shift] : [.command],
                                     timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:panel.windowNumber,
                                     context:nil,characters:redo ? "Z" : "z",charactersIgnoringModifiers:redo ? "Z" : "z",
                                     isARepeat:false,keyCode:6)!
            precondition(panel.performKeyEquivalent(with:z))
        }
        let originals = s.sheet.items.map(\.id)
        func press(_ character:String = "e", code:UInt16 = 14, repeating:Bool = false) {
            panel.sendEvent(NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
                           windowNumber:panel.windowNumber,context:nil,characters:character,charactersIgnoringModifiers:character,
                           isARepeat:repeating,keyCode:code)!)
        }
        doubleClick(pt(10,9))
        press()
        precondition((panel.firstResponder as? NSTextView)?.string == "Launch notese" && !s.erasing)
        press("\u{1b}",code:53)
        precondition(panel.firstResponder === v && pad.visible)
        press()
        precondition(s.erasing)
        press(repeating:true)
        precondition(s.erasing)
        press()
        precondition(!s.erasing)
        shortcutZ()
        precondition(s.sheet.items.first?.text == "Launch notes")
        doubleClick(pt(10,9))
        let outside = pt(0,68)
        panel.sendEvent(event(.leftMouseDown,outside))
        panel.sendEvent(event(.leftMouseUp,outside))
        precondition(panel.firstResponder === v)
        press()
        precondition(s.erasing && s.sheet.items.map(\.id) == originals)
        print("Verified E types in a note, toggles after Esc or clicking away, and ignores repeat.")
        line([pt(70,-40),pt(70,80),pt(250,80),pt(250,160)])
        precondition(s.sheet.items.map(\.id) == originals.enumerated().filter { ![0,1,4].contains($0.offset) }.map(\.element))
        shortcutZ()
        precondition(s.sheet.items.map(\.id) == originals && v.canStep(redo:true))
        drag(pt(190,145),pt(210,160))
        precondition(v.canStep(redo:true),"Missing the ink must preserve redo")
        try await shot("eraser")
        shortcutZ(redo:true)
        precondition(s.sheet.items.count == originals.count-3)
        v.history()
        let noteClick = pt(10,9)
        v.mouseDown(with:event(.leftMouseDown,noteClick))
        v.mouseUp(with:event(.leftMouseUp,noteClick))
        precondition(s.sheet.items.map(\.id) == Array(originals.dropFirst()))
        v.history()
        let click = pt(54,31)
        v.mouseDown(with:event(.leftMouseDown,click))
        v.rightMouseDown(with:event(.rightMouseDown,click))
        v.rightMouseUp(with:event(.rightMouseUp,click))
        v.mouseUp(with:event(.leftMouseUp,click))
        precondition(s.sheet.items.map(\.id) == originals)
        v.mouseDown(with:event(.leftMouseDown,click))
        v.mouseUp(with:event(.leftMouseUp,click))
        precondition(s.sheet.items.count == originals.count-1 && !v.canStep(redo:true))
        v.history()
        precondition(s.sheet.items.map(\.id) == originals)
        v.keyDown(with:NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:0,
                  windowNumber:panel.windowNumber,context:nil,characters:"\u{1b}",charactersIgnoringModifiers:"\u{1b}",isARepeat:false,keyCode:53)!)
        precondition(!s.erasing && pad.visible)
        doubleClick(pt(10,9))
        let typing = panel.firstResponder as! NSTextView
        typing.insertText(" today",replacementRange:NSRange(location:NSNotFound,length:0))
        await wait(50)
        shortcutZ()
        precondition(typing.string == "Launch notes" && v.canStep(redo:true))
        v.history(redo:true)
        precondition(typing.string == "Launch notes today")
        v.finishEditing()
        shortcutZ()
        precondition(s.sheet.items.first?.text == "Launch notes")
        print("Verified eraser sweep, single click, whole notes, pan cancellation, Esc, one-step undo, redo, new history branch and live typing.")

        drag(pt(-27,-22),pt(352,157),.shift)
        precondition(s.selection.count == 5,"Marquee selection: \(s.selection.count)")
        try await shot("selected")
        let first = s.sheet.items[0].frame
        drag(pt(22,9),pt(52,29),.shift)
        precondition(s.sheet.items[0].frame == first.offsetBy(dx:30,dy:20))
        s.undo(); precondition(s.sheet.items[0].frame == first)
        s.undo(redo:true); precondition(s.sheet.items[0].frame == first.offsetBy(dx:30,dy:20))
        s.selection = [s.sheet.items[0].id,s.sheet.items[1].id,s.sheet.items[2].id]
        note("Private note",pt(74,70))
        s.selection = [s.sheet.items[0].id,s.sheet.items[1].id,s.sheet.items[2].id]
        pad.togglePaper()
        precondition(s.transparent)
        try NSBitmapImageRep(cgImage:v.selectionImage()!).representation(using:.png,properties:[:])!.write(to:dir.appendingPathComponent("selection.png"))
        pad.togglePaper()
        let b = NSPasteboard.withUniqueName()
        defer { b.releaseGlobally() }
        b.setString("https://example.org/a",forType:.string)
        precondition(v.insert(b,at:pt(100,300)) && s.sheet.items.last?.kind == .link)
        b.clearContents(); b.setString("Sample text",forType:.string)
        precondition(v.insert(b,at:pt(120,320)) && s.sheet.items.last?.kind == .note)
        let txt = dir.appendingPathComponent("Example.txt")
        try "Do not include file contents".write(to:txt,atomically:true,encoding:.utf8)
        b.clearContents(); b.writeObjects([txt as NSURL,dir.appendingPathComponent("selection.png") as NSURL])
        precondition(v.insert(b,at:pt(80,100)) && s.sheet.items.suffix(2).map(\.kind) == [.file,.picture])
        let image = s.sheet.items.last!.bitmap!
        b.clearContents(); b.setData(image,forType:.png)
        precondition(v.insert(b,at:pt(110,90)) && s.sheet.items.last?.kind == .picture)
        let n = s.sheet.items.count
        v.deleteItems(); precondition(s.sheet.items.count == n-1); s.undo()
        let a1 = pt(0,0), a2 = pt(40,25)
        for color in CanvasView.colors.indices {
            s.color = color
            drag(a1,a2)
            precondition(s.sheet.items.last?.color == color && s.sheet.items.last?.kind == .ink)
            s.undo()
        }
        s.color = 0
        func space(_ type:NSEvent.EventType) -> NSEvent {
            NSEvent.keyEvent(with:type,location:.zero,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
                             windowNumber:panel.windowNumber,context:nil,characters:" ",charactersIgnoringModifiers:" ",
                             isARepeat:false,keyCode:49)!
        }
        panel.sendEvent(space(.keyDown))
        drag(a1,a2)
        panel.sendEvent(space(.keyUp))
        precondition(s.sheet.origin == CGPoint(x:40,y:25) && s.sheet.items.count == n)
        v.mouseDown(with:event(.leftMouseDown,a2))
        v.rightMouseDown(with:event(.rightMouseDown,a2))
        v.mouseDragged(with:event(.leftMouseDragged,a1))
        v.rightMouseUp(with:event(.rightMouseUp,a1))
        v.mouseUp(with:event(.leftMouseUp,a1))
        precondition(s.sheet.origin == .zero && s.sheet.items.count == n)
        v.rightMouseDown(with:event(.rightMouseDown,a1))
        drag(a1,a2)
        v.rightMouseUp(with:event(.rightMouseUp,a2))
        precondition(s.sheet.origin == CGPoint(x:40,y:25) && s.sheet.items.count == n)
        drag(a1,a2)
        precondition(s.sheet.items.count == n+1 && s.sheet.items.last?.kind == .ink)
        s.undo()
        v.setEraser(true)
        let untouched = s.sheet.items.filter { $0.kind != .ink && $0.kind != .note }.map(\.id)
        drag(pt(-320,90),pt(320,90))
        precondition(s.sheet.items.filter { $0.kind != .ink && $0.kind != .note }.map(\.id) == untouched)
        if s.sheet.items.count != n { v.history() }
        v.setEraser(false)
        let anchor = v.world(v.center)
        s.zoom(1.7,around:v.center)
        precondition(abs(anchor.x-v.world(v.center).x)<0.001)
        let mark = pt(0,-100)
        drag(mark,pt(60,-100))
        v.setEraser(true)
        drag(pt(30,-140),pt(30,-70))
        precondition(s.sheet.items.count == n)
        shortcutZ()
        precondition(s.sheet.items.count == n+1)
        shortcutZ(redo:true)
        precondition(s.sheet.items.count == n)
        v.setEraser(false)
        s.pan(-560,140)
        let old = s.sheet
        s.addSheet()
        note("Second sheet",pt(0,0))
        doubleClick(pt(3,10))
        guard let edit = panel.firstResponder as? NSTextView else { fatalError("No edit") }
        precondition(edit.string == "Second sheet")
        panel.sendEvent(space(.keyDown))
        panel.sendEvent(space(.keyUp))
        edit.insertText("edited",replacementRange:NSRange(location:NSNotFound,length:0))
        v.finishEditing()
        precondition(s.sheet.items.count == 1 && s.sheet.items[0].text == "Second sheet edited")
        await wait(800)
        let autosave = try CanvasStore(url:path).read()
        precondition(autosave.sheet.items[0].text == "Second sheet edited")
        v.changePage(-1)
        doubleClick(pt(-300,-115))
        v.finishEditing()
        s.pan(10,10)
        s.pan(-10,-10)
        pad.dismiss()
        pad.show(on:screen)
        precondition(s.book.page == 1)
        v.changePage(-1)
        pad.dismiss()
        let fresh = try SwallowCanvas(url:path)
        let book = fresh.session.book
        precondition(book.sheets.count == 2 && book.page == 1 && book.sheets[0].items.count == n && book.sheets[0].origin == old.origin && book.sheets[0].scale == old.scale)
        precondition(book.sheets[0].items[n-2].bitmap == image)
        print("Verified double-click, re-editing, Space in text, Space-drag, two-button pan in both orders, Shift-drag, and last edit after browsing and reloading.")
        print("Verified native typing, drawing, marquee, group drag, undo/redo, deletion, paper toggle, file, link, text, embedded PNG, zoom, pan, two sheets, autosave and reopen.")
        print("Verified selected image + notes payload with unselected note inside bounds. No agent contacted.")
        var hits = 0
        var guides = 0
        let shortcut = RailShortcuts(onTap:{ _ in },route:{ key,_ in
            if case .canvas = key { hits += 1; return true }
            if case .guide = key { guides += 1; return true }
            return false
        },outsideClick:{})
        func key(_ type:CGEventType,_ code:Int,_ flags:CGEventFlags = []) -> Bool {
            let e = CGEvent(keyboardEventSource:nil,virtualKey:CGKeyCode(code),keyDown:type != .keyUp)!
            e.type = type; e.flags = flags
            return shortcut.handle(type,e)
        }
        precondition(!key(.keyDown,kVK_ANSI_C))
        _ = key(.flagsChanged,kVK_Command,.maskCommand)
        precondition(!key(.keyDown,kVK_ANSI_C,.maskCommand))
        _ = key(.keyUp,kVK_ANSI_C,.maskCommand)
        _ = key(.flagsChanged,kVK_Command)
        for _ in 1...2 {
            _ = key(.flagsChanged,kVK_Command,.maskCommand)
            _ = key(.flagsChanged,kVK_Command)
            precondition(key(.keyDown,kVK_ANSI_C))
            precondition(key(.keyUp,kVK_ANSI_C))
        }
        precondition(hits == 2)
        precondition(!key(.keyDown,kVK_ANSI_Slash,.maskShift))
        _ = key(.flagsChanged,kVK_Command,.maskCommand)
        _ = key(.flagsChanged,kVK_Command)
        _ = key(.flagsChanged,kVK_Shift,.maskShift)
        precondition(key(.keyDown,kVK_ANSI_Slash,.maskShift))
        precondition(key(.keyUp,kVK_ANSI_Slash,.maskShift))
        _ = key(.flagsChanged,kVK_Shift)
        precondition(guides == 1 && !key(.keyDown,kVK_ANSI_Slash,.maskShift))
        print("Verified left Command then C twice. Plain C and held Command-C passed through.")
    }
}
