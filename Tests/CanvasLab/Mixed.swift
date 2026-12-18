import AppKit

extension CanvasLayout {
    // Only repair the current live contribution. Never take a position back
    // from a person who has dragged or edited a label.
    static func tidy(_ items:inout [CanvasItem],owned:Set<UUID>,within view:CGRect) throws {
        let others=items.filter { !owned.contains($0.id) }
        var group=items.filter { owned.contains($0.id) }
        guard !group.isEmpty else { throw CanvasError("No live contribution") }
        var fixed=others
        fixed += group.filter { $0.isNode && $0.diagram?.held==true }.map { CanvasItem(kind:.note,frame:$0.bounds) }
        for i in group.indices where group[i].isNode && group[i].diagram?.held != true {
            var proxy=CanvasItem(kind:.note,frame:group[i].bounds)
            if fixed.contains(where: { $0.frame.insetBy(dx:-18,dy:-18).intersects(proxy.frame) }) {
                var fit=[proxy]
                try place(&fit,near:proxy.frame,among:fixed,within:view,preferredOrigin:proxy.frame.origin)
                proxy=fit[0]
                group[i].frame.origin=CGPoint(x:proxy.frame.minX+19,y:proxy.frame.minY+13)
            }
            fixed.append(proxy)
        }
        var scene=others+group
        refresh(&scene)
        let changed=Dictionary(uniqueKeysWithValues:scene.suffix(group.count).map { ($0.id,$0) })
        for i in items.indices {
            if let item=changed[items[i].id] { items[i]=item }
        }
    }

    // Create untagged notes and strokes with the same editor and gesture code
    // used by Swallow. Only the opt-in self-test can run these fixture actions.
    static func simulate(_ op:String,_ pad:SwallowCanvas) throws {
        let b=pad.board, s=pad.session, window=b.window!
        func point(_ x:CGFloat,_ y:CGFloat) -> CGPoint { CGPoint(x:x,y:y) }
        func note(_ text:String,_ x:CGFloat,_ y:CGFloat) {
            b.edit(point(x,y),initial:text)
            b.finishEditing()
        }
        func gesture(_ points:[CGPoint],shift:Bool=false) {
            func event(_ type:NSEvent.EventType,_ p:CGPoint) -> NSEvent {
                let local=CGPoint(x:p.x*s.sheet.scale+s.sheet.origin.x,y:p.y*s.sheet.scale+s.sheet.origin.y)
                return NSEvent.mouseEvent(with:type,location:b.convert(local,to:nil),modifierFlags:shift ? .shift:[],
                    timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,context:nil,
                    eventNumber:1,clickCount:1,pressure:1)!
            }
            b.mouseDown(with:event(.leftMouseDown,points[0]))
            for p in points.dropFirst() { b.mouseDragged(with:event(.leftMouseDragged,p)) }
            b.mouseUp(with:event(.leftMouseUp,points.last!))
        }
        func stroke(_ color:Int,_ coords:[(Int,Int)]) {
            s.color=color
            gesture(coords.map { point(CGFloat($0.0),CGFloat($0.1)) })
            s.color=0
        }
        switch op {
        case "fixture":
            guard s.sheet.items.isEmpty else { throw CanvasError("Fixture needs an empty sheet") }
            s.renameSheet("Capture ideas")
            note("Quick capture",106,145)
            stroke(1,[(103,173),(147,170),(200,172),(244,170)])
            stroke(0,[(122,209),(110,209),(105,215),(103,261),(106,406),(110,423),(119,426),(392,423),(409,423),(414,416),(415,221),(407,211),(378,210),(125,209)])
            stroke(0,[(105,249),(199,248),(310,251),(414,248)])
            for x in [125,143,161] {
                stroke(1,[(x,226),(x-4,229),(x,234),(x+5,230),(x,226)])
            }
            note("Select a region",178,303)
            stroke(1,[(153,339),(152,290),(158,281),(342,283),(365,282),(367,295),(363,353),(356,357),(160,358),(152,353),(153,338)])
            stroke(2,[(336,334),(359,378),(371,391),(401,392),(413,387)])
            stroke(2,[(331,350),(336,334),(336,334),(350,339)])
            note("Keep the original visible",151,456)
            // The hand-drawn box and note intentionally overlap.
            stroke(3,[(156,449),(149,447),(140,454),(139,479),(146,490),(170,491),(391,490),(397,479),(396,448),(384,444),(155,446)])
            note("Leave room for feedback",638,129)
        case "personMoves":
            guard let item=s.sheet.items.first(where:{$0.text=="Leave room for feedback"}) else { throw CanvasError("Missing note") }
            let p=CGPoint(x:item.frame.midX,y:item.frame.midY)
            gesture([p,CGPoint(x:p.x+50,y:p.y+64)],shift:true)
        case "personEdits":
            guard let item=s.sheet.items.first(where:{$0.text=="Quick capture"}) else { throw CanvasError("Missing title") }
            b.edit(.zero,existing:item)
            guard let field=window.firstResponder as? NSTextView else { throw CanvasError("Editor unavailable") }
            field.insertText("  /  v2",replacementRange:NSRange(location:NSNotFound,length:0))
        case "finish": b.finishEditing()
        case "personDragsNode":
            guard let item=s.sheet.items.first(where:{$0.key=="float" && $0.isNode}) else { throw CanvasError("Missing node") }
            let p=CGPoint(x:item.frame.midX,y:item.frame.midY)
            gesture([p,CGPoint(x:p.x+105,y:p.y)],shift:true)
        case "personDeletes":
            guard let item=s.sheet.items.first(where:{$0.key=="float" && $0.isNode}) else { throw CanvasError("Missing node") }
            s.selection=[item.id]
            b.deleteItems()
        default: throw CanvasError("Unknown fixture command")
        }
    }
}
