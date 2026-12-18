import AppKit
import CryptoKit

struct Node:Decodable {
    let id:String
    var text:String
    var x:CGFloat?
    var y:CGFloat?
    var color:Int?
    var kind:String?
    var size:Int?
    var points:[[CGFloat]]?
}
struct Command:Decodable {
    var op:String
    var name:String?
    var nodes:[Node]?
    var edges:[[String]]?
    var id:String?
    var x:CGFloat?
    var y:CGFloat?
    var zoom:CGFloat?
    var revision:String?
    var anchors:[String]?
}

@MainActor @main struct CanvasLab {
    static func main() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        NSApp.finishLaunching()
        let demo=Bundle.main.bundleIdentifier == "local.swallow.canvaslab"
        let root=demo ? Bundle.main.bundleURL.deletingLastPathComponent() : URL(fileURLWithPath:CommandLine.arguments[0]).standardizedFileURL.deletingLastPathComponent()
        guard root.lastPathComponent.hasPrefix("canvas-lab.") else { throw CanvasError("Use a fresh diagram build") }
        let lock=open(root.appendingPathComponent("lab.lock").path,O_RDWR | O_CREAT | O_NOFOLLOW,0o600)
        guard lock>=0, flock(lock,LOCK_EX|LOCK_NB)==0 else { print("Close the diagram window before running more commands."); exit(1) }
        defer { close(lock) }
        let store=CanvasStore(url:root.appendingPathComponent("experiment.plist"))
        var session=try CanvasSession(store:store)
        var board=CanvasView(session)
        board.frame=CGRect(x:0,y:0,width:1400,height:1000)
        let live=CommandLine.arguments.contains("--live")
        let fixture=live && CommandLine.arguments.contains("--fixture")
        var livePad:SwallowCanvas?
        var contribution=Set<UUID>()
        func viewport() -> CGRect {
            CGRect(origin:board.world(.zero),size:CGSize(width:board.bounds.width/session.sheet.scale,height:board.bounds.height/session.sheet.scale))
        }
        func revision() throws -> String {
            let encoder=JSONEncoder()
            encoder.outputFormatting=[.sortedKeys]
            return SHA256.hash(data:try encoder.encode(session.book)).prefix(8).map { String(format:"%02x",$0) }.joined()
        }
        func diagram(_ c:Command) throws -> [CanvasItem] {
            var items=c.op=="beside" ? [] : session.sheet.items
            var keys=Set(session.sheet.items.map(\.key))
            for n in c.nodes ?? [] {
                let existing=items.firstIndex { $0.key==n.id && $0.isNode }
                let rewrite=c.op=="rewrite"
                guard !n.id.isEmpty,(rewrite ? existing != nil && n.points == nil && n.kind == nil : keys.insert(n.id).inserted),n.text.utf16.count<=1500,(0...3).contains(n.color ?? 0),
                      [21,27,34].contains(n.size ?? 21),abs(n.x ?? 0)<10000,abs(n.y ?? 0)<10000 else { throw CanvasError("Bad or duplicate node") }
                var item=CanvasItem(kind:.note,frame:.zero,text:n.text,color:n.color ?? 0)
                if let path=n.points {
                    guard path.count>=2,path.count<=500,path.allSatisfy({ $0.count==2 && $0.allSatisfy { abs($0)<10000 } }) else { throw CanvasError("Bad stroke") }
                    item.kind = .ink
                    item.diagram=DiagramTag(key:n.id,role:"stroke")
                    CanvasLayout.ink(&item,path.map { CGPoint(x:$0[0],y:$0[1]) })
                    items.append(item)
                    continue
                }
                guard !n.text.isEmpty else { throw CanvasError("Empty label") }
                let heading=n.text.split(separator:"\n").first.map { $0.utf16.count } ?? 0
                let box=n.kind != "note"
                item.diagram=DiagramTag(key:n.id,role:box ? "node":"note")
                if box || n.size != nil {
                    item.styles=[NoteRun(start:0,length:heading,size:n.size ?? 21,bold:true,italic:false,underline:false)]
                }
                let value=NoteStyle.render(item)
                value.append(NSAttributedString(string:"\u{200b}",attributes:NoteStyle.attributes(item.color,1)))
                let r=value.boundingRect(with:CGSize(width:420,height:CGFloat.greatestFiniteMagnitude),options:[.usesLineFragmentOrigin,.usesFontLeading])
                item.frame=CGRect(x:n.x ?? 80,y:n.y ?? 80,width:min(420,ceil(r.width)+2),height:max(26,ceil(r.height)+2))
                if rewrite,let i=existing {
                    item.id=items[i].id
                    item.color=n.color ?? items[i].color
                    items[i]=item
                    continue
                }
                if box {
                    var border=CanvasItem(kind:.ink,frame:.zero,color:item.color)
                    border.diagram=DiagramTag(key:n.id,role:"outline")
                    items.append(border)
                }
                items.append(item)
            }
            let ids=Set(items.filter(\.isNode).map(\.key))
            for pair in c.edges ?? [] {
                guard pair.count==2,pair[0] != pair[1],Set(pair).isSubset(of:ids) else { throw CanvasError("Unknown endpoint") }
                var edge=CanvasItem(kind:.ink,frame:.zero,color:1)
                edge.diagram=DiagramTag(key:edge.id.uuidString,role:"edge",from:pair[0],to:pair[1])
                items.append(edge)
            }
            guard items.count<=100 else { throw CanvasError("CanvasLayout limit") }
            if c.op=="beside" || c.op=="arrange" || c.op=="rewrite" { CanvasLayout.arrange(&items) } else { CanvasLayout.refresh(&items) }
            return items
        }
        func problems(_ items:[CanvasItem]) -> [String] {
            let boxes=items.filter { $0.diagram==nil || $0.isNode || $0.diagram?.role=="note" || $0.diagram?.role=="stroke" }
            var warnings=[String]()
            for (i,u) in boxes.enumerated() {
                for v in boxes.dropFirst(i+1) where !(u.diagram==nil && v.diagram==nil) && !(u.kind == .ink && v.kind == .ink) && u.bounds.intersects(v.bounds) { warnings.append("overlap \(u.key) \(v.key)") }
                for v in items where v.diagram?.role=="edge" && v.intersects(u.bounds.insetBy(dx:-2,dy:-2)) {
                    warnings.append("\(v.diagram!.from!)->\(v.diagram!.to!) hits \(u.key)")
                }
            }
            return warnings
        }
        func apply(_ c:Command) throws {
            if let expected=c.revision, try revision() != expected { throw CanvasError("Stale revision") }
            if fixture && ["fixture","personMoves","personEdits","finish","personDragsNode","personDeletes"].contains(c.op) {
                try CanvasLayout.simulate(c.op,livePad!)
                return
            }
            if live && !["read","render","beside","tidy"].contains(c.op) && !(fixture && ["undo","redo"].contains(c.op)) { throw CanvasError("Live tool unavailable") }
            guard !board.agentBusy else { throw CanvasError("Editing in progress") }
            switch c.op {
            case "tidy":
                guard live,c.revision != nil else { throw CanvasError("Live revision required") }
                var candidate=session.sheet.items
                try CanvasLayout.tidy(&candidate,owned:contribution,within:viewport())
                let warnings=problems(candidate)
                guard warnings.isEmpty else { throw CanvasError(warnings.joined(separator:", ")) }
                session.changeItems { $0=candidate }
            case "beside":
                let old=session.sheet.items
                guard c.revision != nil, let ids=c.anchors,!ids.isEmpty else { throw CanvasError("Read first and supply anchors and revision") }
                let keys=Set(ids)
                let selected=old.filter { keys.contains($0.key) && $0.diagram?.role != "outline" }
                guard selected.count==keys.count else { throw CanvasError("Missing anchor") }
                let anchor=selected.reduce(CGRect.null) { $0.union($1.frame) }
                var group=try diagram(c)
                guard group.count<=60,old.count<500,group.allSatisfy({ $0.isNode || $0.diagram?.role=="outline" || $0.diagram?.role=="edge" }) else { throw CanvasError("Expected a small diagram") }
                let errors=problems(group)
                guard errors.isEmpty else { throw CanvasError(errors.joined(separator:", ")) }
                try CanvasLayout.place(&group,near:anchor,among:old,within:viewport())
                contribution=Set(group.map(\.id))
                session.changeItems { $0.append(contentsOf:group) }
            case "new":
                if !session.sheet.items.isEmpty || session.sheet.name != nil { session.addSheet() }
                session.renameSheet(c.name ?? "Experiment")
            case "open":
                guard let i=session.book.sheets.firstIndex(where:{ $0.name==c.name }) else { throw CanvasError("Missing sheet") }
                session.switchSheet(i)
            case "draw","arrange","rewrite":
                let candidate=try diagram(c)
                let warnings=problems(candidate)
                guard warnings.isEmpty else { throw CanvasError(warnings.joined(separator:", ")) }
                session.changeItems { $0=candidate }
            case "move","drag":
                guard let i=session.sheet.items.firstIndex(where:{ $0.diagram != nil && $0.key==c.id && $0.diagram?.role != "outline" && $0.diagram?.role != "edge" }),
                      let x=c.x,let y=c.y,abs(x)<10000,abs(y)<10000 else { throw CanvasError("Invalid move") }
                let start=session.sheet.items[i].frame
                var candidate=session.sheet.items
                candidate[i].frame.origin=CGPoint(x:x,y:y)
                CanvasLayout.refresh(&candidate)
                let warnings=problems(candidate)
                guard warnings.isEmpty else { throw CanvasError(warnings.joined(separator:", ")) }
                if c.op=="move" { session.changeItems { $0=candidate } }
                else {
                    if let z=c.zoom { session.zoom(z,around:board.center) }
                    session.selection=[]
                    let window=NSWindow(contentRect:board.bounds,styleMask:.borderless,backing:.buffered,defer:false)
                    window.contentView=board
                    func event(_ type:NSEvent.EventType,_ delta:CGPoint) -> NSEvent {
                        let p=CGPoint(x:(start.midX+delta.x)*session.sheet.scale+session.sheet.origin.x,
                                y:(start.midY+delta.y)*session.sheet.scale+session.sheet.origin.y)
                        return NSEvent.mouseEvent(with:type,location:board.convert(p,to:nil),modifierFlags:.shift,
                          timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1)!
                    }
                    let shift=CGPoint(x:x-start.minX,y:y-start.minY)
                    board.mouseDown(with:event(.leftMouseDown,.zero))
                    board.mouseDragged(with:event(.leftMouseDragged,shift))
                    board.mouseUp(with:event(.leftMouseUp,shift))
                    window.contentView=nil
                    guard zip(session.sheet.items,candidate).allSatisfy({ a,b in
                        abs(a.frame.minX-b.frame.minX)<0.01 && abs(a.frame.minY-b.frame.minY)<0.01 && a.points.count==b.points.count && zip(a.points,b.points).allSatisfy { hypot($0.x-$1.x,$0.y-$1.y)<0.01 }
                    }) else { if session.sheet.items[i].frame != start { session.undo() }; throw CanvasError("Native drag mismatch") }
                }
            case "undo": guard session.canUndo else { throw CanvasError("No undo") }; session.undo()
            case "redo": guard session.canRedo else { throw CanvasError("No redo") }; session.undo(redo:true)
            case "reopen":
                try session.flush()
                session=try CanvasSession(store:store)
                board=CanvasView(session)
                board.frame=CGRect(x:0,y:0,width:1400,height:1000)
            case "read":break
            case "render":
                guard let name=c.name, name.range(of:"^[a-zA-Z0-9-]+$",options:.regularExpression) != nil else { throw CanvasError("Bad preview name") }
                let old=session.selection
                defer { session.selection=old }
                session.selection=Set(session.sheet.items.map(\.id))
                guard let image=board.selectionImage(),let png=NSBitmapImageRep(cgImage:image).representation(using:.png,properties:[:]) else { throw CanvasError("Nothing to render") }
                try png.write(to:root.appendingPathComponent(name+".png"))
            default: throw CanvasError("Unknown tool")
            }
        }
        let smoke=CommandLine.arguments.contains("--smoke")
        if demo || smoke || CommandLine.arguments.contains("--play") {
            let pad=try SwallowCanvas(url:store.url)
            NSApp.setActivationPolicy(.accessory)
            guard let screen=NSScreen.main else { throw CanvasError("No test display") }
            let size=screen.visibleFrame.size
            for i in pad.session.book.sheets.indices {
                pad.session.switchSheet(i)
                let rect=pad.session.sheet.items.reduce(CGRect.null) { $0.union($1.frame) }
                guard rect.width>0, rect.height>0, !rect.isNull else { continue }
                let z=min(1,(size.width-130)/rect.width,(size.height-200)/rect.height)
                pad.session.zoom(z/pad.session.sheet.scale,around:.zero)
                pad.session.pan((size.width/2-rect.midX*z)-pad.session.sheet.origin.x,(size.height/2-rect.midY*z)-pad.session.sheet.origin.y)
            }
            pad.onClose={ print("CanvasLayout closed"); NSApp.terminate(nil) }
            pad.show(on:screen)
            if smoke {
                DispatchQueue.main.asyncAfter(deadline:.now()+0.5) {
                    precondition(pad.visible && pad.session.sheetName=="First launch with a decision")
                    pad.board.changePage(1)
                    precondition(pad.session.sheetName=="Field notes")
                    pad.board.changePage(-1)
                    print("Verified diagram window and sheet navigation")
                    pad.dismiss()
                }
            }
            withExtendedLifetime(pad) { NSApp.run() }
            return
        }
        func execute(_ c:Command) throws -> String {
            var result:[String:Any]=["op":c.op]
            do { try apply(c) } catch { result["error"]=String(describing:error) }
            result["revision"]=try revision()
            result["sheet"]=session.sheetName
            if c.op=="read" && result["error"]==nil {
                result["sheets"]=session.book.sheets.map { $0.name ?? "" }
                result["items"]=session.sheet.items.filter { $0.diagram?.role != "outline" }.map { item -> [String:Any] in
                    if let a=item.diagram?.from { return ["edge":[a,item.diagram!.to!]] }
                    let b=item.frame
                    var description:[String:Any]=["id":item.key,"text":item.kind == .note ? item.text : "","xywh":[b.minX,b.minY,b.width,b.height],"kind":item.diagram?.role ?? item.kind.rawValue]
                    if item.diagram?.held==true { description["held"]=true }
                    if item.kind == .ink { description["points"]=item.points.map { [$0.x+b.minX,$0.y+b.minY] } }
                    return description
                }
                result["warnings"]=problems(session.sheet.items)
            }
            return String(data:try JSONSerialization.data(withJSONObject:result,options:.sortedKeys),encoding:.utf8)!
        }

        if live {
            let pad=try SwallowCanvas(url:store.url)
            livePad=pad
            session=pad.session
            board=pad.board
            pad.onClose={ NSApp.terminate(nil) }
            NSApp.setActivationPolicy(.accessory)
            pad.show(on:NSScreen.main!)
            setbuf(stdout,nil)
            print("{\"ready\":true}")
            // A private child-process pipe, always dispatching through the open editor.
            DispatchQueue.global().async {
                while let line=readLine() {
                    DispatchQueue.main.sync {
                        do {
                            let request=try JSONDecoder().decode(Command.self,from:Data(line.utf8))
                            print(try execute(request))
                        } catch { print("{\"error\":\"Invalid request\"}") }
                    }
                }
                DispatchQueue.main.async { pad.dismiss() }
            }
            withExtendedLifetime(pad) { NSApp.run() }
            return
        }
        let commands=try JSONDecoder().decode([Command].self,from:FileHandle.standardInput.readDataToEndOfFile())
        for c in commands { print(try execute(c)) }
        try session.flush()
    }
}
