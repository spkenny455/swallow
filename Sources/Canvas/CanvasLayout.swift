import AppKit

struct DiagramTag: Codable {
    let key:String
    var role:String = "node"
    var held:Bool? = nil
    var from:String?
    var to:String?
}
struct CanvasError:Error,CustomStringConvertible {
    let description:String
    init(_ reason:String) { description = reason }
}
extension CanvasItem {
    var key:String { diagram?.key ?? id.uuidString }
    var isNode:Bool { diagram?.role == "node" }
    var bounds:CGRect { isNode ? frame.insetBy(dx:-19,dy:-13) : frame }
}

@MainActor enum CanvasLayout {
    static func expand(_ ids:Set<UUID>,_ items:[CanvasItem]) -> Set<UUID> {
        let keys = Set(items.filter { ids.contains($0.id) && $0.diagram?.role == "outline" }.map(\.key))
        return ids.union(items.filter { $0.isNode && keys.contains($0.key) }.map(\.id))
    }

    static func ink(_ item:inout CanvasItem,_ points:[CGPoint]) {
        let rect = points.reduce(CGRect.null) { $0.union(CGRect(x:$1.x,y:$1.y,width:0.01,height:0.01)) }.insetBy(dx:-1.5,dy:-1.5)
        item.frame=rect
        item.points=points.map { CGPoint(x:$0.x-rect.minX,y:$0.y-rect.minY) }
    }
    static func outline(_ b:CGRect) -> [CGPoint] {
        let r:CGFloat = 12
        let centers=[CGPoint(x:b.maxX-r,y:b.minY+r),CGPoint(x:b.maxX-r,y:b.maxY-r),
                     CGPoint(x:b.minX+r,y:b.maxY-r),CGPoint(x:b.minX+r,y:b.minY+r)]
        var path = [CGPoint(x:b.midX,y:b.minY)]
        for (i,c) in centers.enumerated() {
            for j in 0...6 {
                let t = (CGFloat(i-1)+CGFloat(j)/6) * .pi / 2
                path.append(CGPoint(x:c.x+r*cos(t),y:c.y+r*sin(t)))
            }
        }
        path.append(path[0])
        return path
    }

    // Topological layers, ordered by average parent position. A back edge is
    // routed separately and never forces the entire cycle into one layer.
    static func arrange(_ items:inout [CanvasItem]) {
        let nodes = items.indices.filter { items[$0].isNode }
        guard !nodes.isEmpty else { return }
        var parents=[String:[String]]()
        for tag in items.compactMap(\.diagram) {
            if let a=tag.from, let b=tag.to { parents[b,default:[]].append(a) }
        }
        var left=nodes, level=[String:Int](), rows=[[Int]]()
        while !left.isEmpty {
            var ready=left.filter { i in (parents[items[i].key] ?? []).allSatisfy { level[$0] != nil } }
            if ready.isEmpty { ready=[left[0]] }
            for i in ready { level[items[i].key]=rows.count }
            rows.append(ready)
            left.removeAll { ready.contains($0) }
        }
        let fixed=items.filter { $0.diagram==nil || $0.diagram?.role=="note" || $0.diagram?.role=="stroke" }.map(\.bounds)
        var y:CGFloat=64
        var centers=[String:CGFloat]()
        let axis:CGFloat=490
        for row in rows {
            let ordered=row.sorted { a,b in
                func average(_ index:Int) -> CGFloat {
                    let p=(parents[items[index].key] ?? []).compactMap { centers[$0] }
                    return p.isEmpty ? axis : p.reduce(0,+)/CGFloat(p.count)
                }
                return average(a)<average(b)
            }
            let column=rows.filter { $0.count==ordered.count }.flatMap { $0 }.map { items[$0].bounds.width }.max()!+84
            let width=CGFloat(ordered.count)*column-84
            let h=row.map { items[$0].bounds.height }.max()!
            var x0=axis-width/2
            if row.count==1,let inputs=parents[items[row[0]].key],inputs.count==1,let parent=centers[inputs[0]] {
                x0=parent-width/2
            }
            // A handwritten note or a pre-existing sketch is never moved.
            while let block=fixed.first(where:{ $0.insetBy(dx:-24,dy:-24).intersects(CGRect(x:x0,y:y,width:width,height:h)) }) {
                y=block.maxY+25
            }
            var x=x0
            for i in ordered {
                let b=items[i].bounds
                items[i].frame.origin=CGPoint(x:x+(column-84-b.width)/2+19,y:y+(h-b.height)/2+13)
                centers[items[i].key]=items[i].frame.midX
                x += column
            }
            y += h+78
        }
        refresh(&items)
    }

    static func refresh(_ items:inout [CanvasItem]) {
        let objects=items.filter { $0.isNode || $0.diagram?.role=="note" || $0.diagram?.role=="stroke" || $0.diagram==nil }
        let frames=Dictionary(objects.map { ($0.key,$0.bounds) },uniquingKeysWith:{ first,_ in first })
        var used=[[CGPoint]]()
        for i in items.indices {
            guard let tag=items[i].diagram else { continue }
            if tag.role=="outline", let frame=frames[tag.key] {
                ink(&items[i],outline(frame))
            } else if let a=tag.from, let b=tag.to, let start=frames[a], let end=frames[b] {
                let outgoing=items.compactMap(\.diagram).filter { $0.from==a && frames[$0.to ?? ""] != nil && frames[$0.to!]!.minY>start.maxY }.sorted { frames[$0.to!]!.midX < frames[$1.to!]!.midX }
                let incoming=items.compactMap(\.diagram).filter { $0.to==b && frames[$0.from ?? ""] != nil && frames[$0.from!]!.maxY<end.minY }.sorted { frames[$0.from!]!.midX < frames[$1.from!]!.midX }
                func offset(_ group:[DiagramTag],_ width:CGFloat) -> CGFloat {
                    guard let index=group.firstIndex(where:{ $0.key==tag.key }) else { return 0 }
                    return (CGFloat(index+1)/CGFloat(group.count+1)-0.5)*width
                }
                let path=route(start,end,objects.map(\.bounds).filter { $0.intersects(start.union(end).insetBy(dx:-100,dy:-100)) },used,offset(outgoing,start.width),offset(incoming,end.width))
                if end.maxY < start.minY { items[i].color=2 } else { items[i].color=1 }
                used.append(path)
                let tip=path.last!, prev=path[path.count-2]
                let t=atan2(tip.y-prev.y,tip.x-prev.x)
                func wing(_ angle:CGFloat) -> CGPoint { CGPoint(x:tip.x-10*cos(angle),y:tip.y-10*sin(angle)) }
                // Duplicate corner samples to keep Canvas's ink smoothing local.
                let samples=path.flatMap { [$0,$0] } + [wing(t-0.58),wing(t-0.58),tip,tip,wing(t+0.58)]
                ink(&items[i],samples)
            }
        }
    }

    static func segment(_ a:CGPoint,_ b:CGPoint) -> CGRect {
        CGRect(x:min(a.x,b.x),y:min(a.y,b.y),width:abs(a.x-b.x),height:abs(a.y-b.y)).insetBy(dx:-1,dy:-1)
    }
    static func route(_ a:CGRect,_ b:CGRect,_ obstacles:[CGRect],_ used:[[CGPoint]],_ out:CGFloat,_ into:CGFloat) -> [CGPoint] {
        // Score straight lines, elbows and doglegs at clearances around each object.
        func ports(_ r:CGRect) -> [CGPoint] {
            [CGPoint(x:r.midX,y:r.maxY+7),CGPoint(x:r.midX,y:r.minY-7),CGPoint(x:r.maxX+7,y:r.midY),CGPoint(x:r.minX-7,y:r.midY)]
        }
        let forward=b.minY-a.maxY>40
        let cycle=a.minY-b.maxY>40
        var best=[CGPoint](), score=CGFloat.infinity
        let old=used.flatMap { zip($0,$0.dropFirst()).map { segment($0,$1) } }
        func consider(_ points:[CGPoint],_ start:Int,_ end:Int) {
            var p=[CGPoint]()
            for q in points where p.last != q { p.append(q) }
            guard p.count>1 else { return }
            func leaves(_ a:CGPoint,_ b:CGPoint,_ port:Int) -> Bool {
                switch port {
                case 0:return b.x==a.x && b.y-a.y>=12
                case 1:return b.x==a.x && a.y-b.y>=12
                case 2:return b.y==a.y && b.x-a.x>=12
                default:return b.y==a.y && a.x-b.x>=12
                }
            }
            guard leaves(p[0],p[1],start),leaves(p.last!,p[p.count-2],end) else { return }
            var cost=CGFloat(p.count-2)*22
            if forward {
                if start != 0 { cost += 160 }
                if end != 1 { cost += 160 }
            }
            if cycle && (start<2 || end<2) { cost += 2000 }
            if cycle && p.count==4 && p[1].x<obstacles.map(\.maxX).max()! && p[1].x>obstacles.map(\.minX).min()! { cost += 1800 }
            for (u,v) in zip(p,p.dropFirst()) {
                let s=segment(u,v)
                cost += abs(u.x-v.x)+abs(u.y-v.y)
                if cost>=score { return }
                if obstacles.contains(where:{ $0.insetBy(dx:-4,dy:-4).intersects(s) }) { cost += 100000 }
                for other in old where other.intersects(s) {
                    let overlap=other.intersection(s)
                    cost += max(overlap.width,overlap.height)>3 ? 12000 : 280
                }
            }
            if cost<score { score=cost; best=p }
        }
        var source=ports(a), target=ports(b)
        source[0].x += out
        target[1].x += into
        for (i,s) in source.enumerated() {
            for (j,t) in target.enumerated() {
                consider([s,t],i,j)
                consider([s,CGPoint(x:s.x,y:t.y),t],i,j)
                consider([s,CGPoint(x:t.x,y:s.y),t],i,j)
                if i<2 && j<2 {
                    for y in [(s.y+t.y)/2,(s.y+t.y)/2-12,(s.y+t.y)/2+12]+obstacles.flatMap({[$0.minY-25,$0.maxY+25]}) {
                        consider([s,CGPoint(x:s.x,y:y),CGPoint(x:t.x,y:y),t],i,j)
                    }
                } else if i>=2 && j>=2 {
                    for x in [(s.x+t.x)/2,obstacles.map(\.maxX).max()!+55,obstacles.map(\.minX).min()!-55]+obstacles.flatMap({[$0.minX-25,$0.maxX+25]}) {
                        consider([s,CGPoint(x:x,y:s.y),CGPoint(x:x,y:t.y),t],i,j)
                    }
                }
            }
        }
        return best.isEmpty ? [CGPoint(x:a.midX,y:a.midY),CGPoint(x:b.midX,y:b.midY)] : best
    }
}

extension CanvasLayout {
    static func repair(_ old:[CanvasItem],_ items:inout [CanvasItem]) {
        let nodes=items.filter(\.isNode)
        let deleted=Set(old.filter(\.isNode).map(\.key)).subtracting(nodes.map(\.key))
        if !deleted.isEmpty {
            items.removeAll { item in
                guard let tag=item.diagram else { return false }
                return (tag.role=="outline" && deleted.contains(tag.key)) ||
                    (tag.role=="edge" && (deleted.contains(tag.from ?? "") || deleted.contains(tag.to ?? "")))
            }
        }
        // Native typing can resize a box. Keep the person's chosen origin.
        var edited=false
        for i in items.indices where items[i].isNode {
            if let previous=old.first(where:{ $0.id==items[i].id }), previous.text != items[i].text {
                items[i].diagram?.held=true
                edited=true
            }
        }
        if edited { refresh(&items) }
    }

    // The existing sheet is immutable input. Translate the whole new group,
    // including the paths between boxes. Respect deliberate overlaps in old work.
    static func place(_ group:inout [CanvasItem],near anchor:CGRect,among old:[CanvasItem],within view:CGRect,preferredOrigin:CGPoint?=nil) throws {
        let footprint=group.reduce(CGRect.null) { $0.union($1.frame) }
        guard !footprint.isNull else { throw CanvasError("Empty group") }
        let room=view.insetBy(dx:36,dy:85)
        guard room.width>=footprint.width,room.height>=footprint.height else { throw CanvasError("No clear space in view") }
        let pad:CGFloat=32
        let reserved=old.map { $0.frame.insetBy(dx:-pad,dy:-pad) }
        let preferred=preferredOrigin ?? CGPoint(x:anchor.maxX+64,y:anchor.midY-footprint.height/2)
        // The closest valid origin is at the preferred location or on a constraint.
        var xs:Set<CGFloat>=[preferred.x,room.minX,room.maxX-footprint.width]
        var ys:Set<CGFloat>=[preferred.y,room.minY,room.maxY-footprint.height]
        for r in reserved {
            xs.insert(r.maxX); xs.insert(r.minX-footprint.width)
            ys.insert(r.maxY); ys.insert(r.minY-footprint.height)
        }
        var best:CGPoint?,distance=CGFloat.infinity
        for x in xs.sorted() where x>=room.minX && x+footprint.width<=room.maxX {
            for y in ys.sorted() where y>=room.minY && y+footprint.height<=room.maxY {
                let box=CGRect(origin:CGPoint(x:x,y:y),size:footprint.size)
                let cost=hypot(x-preferred.x,y-preferred.y)
                guard cost<distance,!reserved.contains(where:{ $0.intersects(box) }) else { continue }
                best=box.origin; distance=cost
            }
        }
        guard let origin=best else { throw CanvasError("No clear space in view") }
        for i in group.indices {
            group[i].frame=group[i].frame.offsetBy(dx:origin.x-footprint.minX,dy:origin.y-footprint.minY)
        }
    }

}
