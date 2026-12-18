import AppKit

struct CanvasPatch:Decodable {
    struct Node:Decodable {
        let id:String
        var text:String?
        var kind:String?
        var size:Int?
        var color:Int?
        var x:CGFloat?
        var y:CGFloat?
        var points:[[CGFloat]]?
        var styles:[NoteRun]?
    }
    struct Move:Decodable { let id:String; let x:CGFloat; let y:CGFloat }
    let revision:String
    var nodes:[Node]?
    var edges:[[String]]?
    var anchors:[String]?
    var moves:[Move]?
    var edits:[String:String]?

    @MainActor func apply(to old:[CanvasItem],view:CGRect) throws -> [CanvasItem] {
        var items=old,group=[CanvasItem]()
        var keys=Set(old.map(\.key))
        let nodes=nodes ?? [],edges=edges ?? [],moves=moves ?? [],edits=edits ?? [:]
        guard !nodes.isEmpty || !moves.isEmpty || !edits.isEmpty,
              nodes.count<=40,edges.count<=48,moves.count<=50,edits.count<=50 else {throw CanvasError("Empty or oversized edit")}
        func measure(_ item:inout CanvasItem) {
            let value=NoteStyle.render(item)
            value.append(NSAttributedString(string:"\u{200b}",attributes:NoteStyle.attributes(item.color,1)))
            let r=value.boundingRect(with:CGSize(width:420,height:CGFloat.greatestFiniteMagnitude),options:[.usesLineFragmentOrigin,.usesFontLeading])
            item.frame.size=CGSize(width:min(420,ceil(r.width)+2),height:max(26,ceil(r.height)+2))
        }
        let automatic=nodes.allSatisfy { $0.x==nil && $0.y==nil && $0.points==nil }
        var y:CGFloat=64
        for n in nodes {
            let text=n.text ?? "",color=n.color ?? 0,kind=n.kind ?? (n.points==nil ? "box":"ink")
            guard !n.id.isEmpty,n.id.utf8.count<=96,keys.insert(n.id).inserted,text.utf16.count<=8000,
                  (0...3).contains(color),[21,27,34].contains(n.size ?? 21),["note","box","ink"].contains(kind)
                  else {throw CanvasError("Invalid or duplicate node \(n.id)")}
            var item=CanvasItem(kind:.note,frame:.zero,text:text,color:color)
            if let points=n.points {
                guard kind=="ink",points.count>=2,points.count<=1000,points.allSatisfy({ $0.count==2 && $0.allSatisfy { abs($0)<1_000_000 } })
                    else {throw CanvasError("Invalid ink")}
                item.kind = .ink
                item.diagram=DiagramTag(key:n.id,role:"stroke")
                CanvasLayout.ink(&item,points.map { CGPoint(x:$0[0],y:$0[1]) })
                group.append(item)
                continue
            }
            guard kind != "ink",!text.isEmpty else {throw CanvasError("Supply text or stroke points")}
            item.diagram=DiagramTag(key:n.id,role:kind=="box" ? "node":"note")
            if let styles=n.styles {
                guard kind=="note",n.size==nil,styles.count<=256,styles.allSatisfy({ r in
                    r.start>=0 && r.length>0 && r.length<=text.utf16.count && r.start<=text.utf16.count-r.length &&
                    r.size==21 && Range(NSRange(location:r.start,length:r.length),in:text) != nil
                }) else { throw CanvasError("Invalid body formatting") }
                item.styles=styles
            } else if kind=="box" || n.size != nil {
                let first=text.prefix(while:{ !$0.isNewline })
                guard n.size==nil || (!first.hasPrefix("• ") && !first.hasPrefix("1. ")) else {throw CanvasError("Headings cannot be lists")}
                item.styles=[NoteRun(start:0,length:first.utf16.count,size:n.size ?? 21,bold:true,italic:false,underline:false)]
            }
            measure(&item)
            if automatic {
                item.frame.origin=CGPoint(x:280,y:y)
                y += item.frame.height+32
            } else {
                guard let x=n.x,let top=n.y,abs(x)<1_000_000,abs(top)<1_000_000 else {throw CanvasError("Set x and y for every label in a manual layout")}
                item.frame.origin=CGPoint(x:x,y:top)
            }
            if item.isNode {
                var outline=CanvasItem(kind:.ink,frame:.zero,color:color)
                outline.diagram=DiagramTag(key:n.id,role:"outline")
                group.append(outline)
            }
            group.append(item)
        }

        let ids=Set(group.filter(\.isNode).map(\.key))
        for pair in edges {
            guard pair.count==2,pair[0] != pair[1],Set(pair).isSubset(of:ids) else {throw CanvasError("Connect two new boxes")}
            var edge=CanvasItem(kind:.ink,frame:.zero,color:1)
            edge.diagram=DiagramTag(key:edge.id.uuidString,role:"edge",from:pair[0],to:pair[1])
            group.append(edge)
        }
        var affected=Set<UUID>()
        func index(_ id:String) throws -> Int {
            guard let i=items.firstIndex(where:{ $0.key==id && $0.diagram?.role != "outline" && $0.diagram?.role != "edge" })
                else {throw CanvasError("Missing item \(id)")}
            return i
        }
        for m in moves {
            guard abs(m.x)<1_000_000,abs(m.y)<1_000_000 else {throw CanvasError("Invalid position")}
            let i=try index(m.id)
            items[i].frame.origin=CGPoint(x:m.x,y:m.y)
            affected.insert(items[i].id)
        }
        for (id,text) in edits {
            let i=try index(id)
            guard items[i].kind == .note,!text.isEmpty,text.utf16.count<=8000 else {throw CanvasError("Invalid note edit")}
            let previous=items[i]
            if let styles=previous.styles,!styles.isEmpty {
                guard styles.count==1,var run=styles.first,run.start==0,run.length==previous.text.utf16.count else {
                    throw CanvasError("Mixed formatting. Add a separate note to preserve this one.")
                }
                run.length=text.utf16.count
                items[i].styles=[run]
            }
            items[i].text=text
            measure(&items[i])
            affected.insert(items[i].id)
        }
        if !affected.isEmpty { CanvasLayout.refresh(&items) }
        if !group.isEmpty {
            if automatic {
                CanvasLayout.arrange(&group)
                let chosen=Set(anchors ?? [])
                let targets=items.filter { chosen.contains($0.key) && $0.diagram?.role != "outline" }
                guard targets.count==chosen.count,items.count<500 else {throw CanvasError("Unknown anchors or crowded sheet")}
                let rect=targets.reduce(CGRect.null) { $0.union($1.frame) }
                try CanvasLayout.place(&group,near:rect.isNull ? CGRect(x:view.midX-64,y:view.midY,width:0,height:0) : rect,
                    among:items,within:view,preferredOrigin:rect.isNull ? CGPoint(x:view.minX+72,y:view.minY+100) : nil)
            } else { CanvasLayout.refresh(&group) }
            affected.formUnion(group.map(\.id))
            items += group
        }
        let boxes=items.filter { $0.diagram?.role != "outline" && $0.diagram?.role != "edge" }
        for a in boxes where affected.contains(a.id) {
            for b in boxes where a.id != b.id && a.bounds.intersects(b.bounds) {
                if a.kind == .ink && b.kind == .ink && affected.contains(b.id) { continue }
                throw CanvasError("Overlap between \(a.key) and \(b.key)")
            }
        }
        for edge in items where edge.diagram?.role=="edge" {
            if boxes.contains(where:{ edge.intersects($0.bounds.insetBy(dx:-2,dy:-2)) }) { throw CanvasError("Connector blocked. Adjust the placement.") }
        }
        return items
    }
}
