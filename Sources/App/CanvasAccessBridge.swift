import AppKit

@MainActor final class CanvasAccessBridge:NSObject {
    nonisolated private static var name:CFString {
        let path=URL(fileURLWithPath:CommandLine.arguments[0]).resolvingSymlinksInPath()
        let bundle=Bundle(url:path.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent())
        return "\(bundle?.bundleIdentifier ?? Bundle.main.bundleIdentifier ?? "local.siderail.overlay").canvas.\(getuid())" as CFString
    }
    let access:CanvasAgentAccess
    let canvas:() throws -> SwallowCanvas
    private var port:CFMessagePort?
    private var previous:(page:Int,items:[CanvasItem],revision:String)?
    private let sessionID=UUID().uuidString
    init(menu:NSMenu,defaults:UserDefaults,canvas:@escaping () throws -> SwallowCanvas) {
        self.canvas=canvas
        var home=FileManager.default.homeDirectoryForCurrentUser
        #if SWALLOW_UI_TESTS
        if let location=ProcessInfo.processInfo.environment["SWALLOW_TEST_HOME"] { home=URL(fileURLWithPath:location) }
        #endif
        access=CanvasAgentAccess(menu:menu,defaults:defaults,home:home)
        super.init()
        var context=CFMessagePortContext(version:0,info:Unmanaged.passUnretained(self).toOpaque(),retain:nil,release:nil,copyDescription:nil)
        port=CFMessagePortCreateLocal(nil,Self.name,{ _,_,data,info in
            guard let info,let data else {return nil}
            let server=Unmanaged<CanvasAccessBridge>.fromOpaque(info).takeUnretainedValue()
            let reply=MainActor.assumeIsolated { server.reply(data as Data) }
            return Unmanaged.passRetained(reply as CFData)
        },&context,nil)
        if let port { CFMessagePortSetDispatchQueue(port,.main) }
        else { NSLog("Swallow Canvas CLI unavailable. Check for another running copy.") }
    }
    deinit { if let port { CFMessagePortInvalidate(port) } }

    private func reply(_ data:Data) -> Data {
        func json(_ value:Any) -> Data { (try? JSONSerialization.data(withJSONObject:value)) ?? Data() }
        func fail(_ message:String) -> Data { json(["error":message]) }
        guard access.enabled else { return fail("Access is off. Open Swallow → Agent Access…") }
        guard data.count<=2_000_000,let args=try? JSONDecoder().decode([String].self,from:data),
              let op=args.first else {return fail("Invalid request")}
        guard ["list","read","selection","view","create","apply","undo"].contains(op) else {return fail("Unknown operation")}
        guard access.alert==nil else {return fail("Waiting for your access choice.")}
        do {
            let pad=try canvas(),s=pad.session
            func title(_ i:Int) -> String {s.book.sheets[i].name ?? "Sheet \(i+1)"}
            func revision(_ i:Int) -> String { "\(sessionID)-\(i+1)-\(s.version)" }
            if op=="list" {
                return json(["sheets":s.book.sheets.indices.map { ["number":$0+1,"name":title($0)] as [String:Any] }])
            }
            guard !pad.board.agentBusy else {return fail("Finish editing in Canvas first.")}
            if op=="create" {
                let name=args.dropFirst().first?.trimmingCharacters(in:.whitespacesAndNewlines) ?? ""
                guard args.count==2,!name.isEmpty,name.utf8.count<=256 else {return fail("Supply one short sheet name.")}
                let page=try s.createAgentSheet(name)
                previous=nil
                return json(["number":page+1,"name":name,"revision":revision(page)])
            }
            var i=s.book.page
            if args.count>1 {
                guard op != "selection" else {return fail("Selection uses the current sheet.")}
                if let n=Int(args[1]),n>0,n<=s.book.sheets.count { i=n-1 }
                else {
                    let matches=s.book.sheets.indices.filter { title($0)==args[1] }
                    guard matches.count==1 else {return fail("Use a unique name or sheet number from list.")}
                    i=matches[0]
                }
            }
            if op=="apply" || op=="undo" {
                guard args.count==3 else {return fail("Specify the sheet and edit file or undo revision.")}
                if op=="undo" {
                    guard let prior=previous,prior.page==i,prior.revision==args[2],args[2]==revision(i) else {
                        return fail("No matching agent edit. Read the sheet again.")
                    }
                    try s.commitAgent(prior.items,page:i)
                    previous=nil
                } else {
                    let change=try JSONDecoder().decode(CanvasPatch.self,from:Data(args[2].utf8))
                    guard change.revision==revision(i) else {return fail("Stale revision. Read the sheet again.")}
                    let sheet=s.book.sheets[i]
                    let size=pad.visible ? pad.frame.size : NSScreen.main?.visibleFrame.size ?? CGSize(width:1050,height:700)
                    let view=CGRect(x:-sheet.origin.x/sheet.scale,y:-sheet.origin.y/sheet.scale,width:size.width/sheet.scale,height:size.height/sheet.scale)
                    let result=try change.apply(to:sheet.items,view:view)
                    try s.commitAgent(result,page:i)
                    previous=(i,sheet.items,revision(i))
                }
                return json(["number":i+1,"name":title(i),"revision":revision(i)])
            }
            guard args.count<=2 else {return fail("Unexpected arguments")}
            let items=s.book.sheets[i].items.filter { op != "selection" || s.selection.contains($0.id) }
            if op=="view" {
                guard let image=pad.board.renderItems(items),let bytes=NSBitmapImageRep(cgImage:image).representation(using:.png,properties:[:]) else {return fail("Nothing to render.")}
                return bytes
            }
            let content=items.filter { $0.diagram?.role != "outline" }.map { item -> [String:Any] in
                let r=item.frame
                var obj:[String:Any]=["id":item.key,"kind":item.diagram?.role ?? item.kind.rawValue,"frame":[r.minX,r.minY,r.width,r.height],"color":item.color]
                if let tag=item.diagram,let a=tag.from,let b=tag.to { obj["edge"]=[a,b] }
                if item.kind == .note {
                    obj["text"]=item.text
                    if let styles=item.styles,let encoded=try? JSONEncoder().encode(styles) { obj["styles"]=try? JSONSerialization.jsonObject(with:encoded) }
                }
                if item.kind == .ink { obj["points"]=item.points.map { [$0.x+r.minX,$0.y+r.minY] } }
                return obj
            }
            return json(["number":i+1,"name":title(i),"revision":revision(i),"items":content])
        } catch {return fail((error as? CanvasError)?.description ?? error.localizedDescription)}
    }

    nonisolated static func run(_ arguments:[String]) -> Never {
        func fail(_ message:String) -> Never {fputs(message+"\n",stderr);exit(1)}
        var args=arguments
        if args.isEmpty || args.contains("--help") {
            print("""
            swallow canvas list | read [SHEET] | selection | view [SHEET] > sheet.png
            swallow canvas create NAME
            swallow canvas apply SHEET --file PATCH.json  (use - for stdin)
            swallow canvas undo SHEET REVISION
            SHEET accepts a number or unique name. Read returns a revision for apply.
            Patch fields include revision, nodes, edges, anchors, edits and moves.
            Swallow → Agent Access… controls access to all sheets.
            """)
            exit(0)
        }
        if args.first=="apply" {
            guard args.count==4,args[2]=="--file" else {fail("Use swallow canvas apply SHEET --file PATCH.json")}
            do {
                let handle=args[3]=="-" ? FileHandle.standardInput : try FileHandle(forReadingFrom:URL(fileURLWithPath:args[3]))
                var data=Data()
                while let chunk=try handle.read(upToCount:65536),!chunk.isEmpty {
                    data+=chunk
                    if data.count>512000 {fail("Patch too large")}
                }
                guard let patch=String(data:data,encoding:.utf8) else {fail("Expected UTF-8 JSON")}
                args=[args[0],args[1],patch]
            } catch {fail(error.localizedDescription)}
        }
        guard let port=CFMessagePortCreateRemote(nil,name) else {fail("Cannot reach Swallow. Check that the app is running. An agent sandbox may also block local app communication.")}
        guard let data=try? JSONEncoder().encode(args) else {fail("Invalid arguments.")}
        var reply:Unmanaged<CFData>?
        let status=CFMessagePortSendRequest(port,1,data as CFData,2,10,CFRunLoopMode.defaultMode.rawValue,&reply)
        guard status==kCFMessagePortSuccess,let out=reply?.takeRetainedValue() as Data? else {fail("Swallow did not respond. Check the app before retrying.")}
        if out.first==123 {
            if let value=try? JSONSerialization.jsonObject(with:out) as? [String:Any],let message=value["error"] as? String {fail(message)}
            print(String(decoding:out,as:UTF8.self))
        } else {
            guard isatty(STDOUT_FILENO)==0 else { fail("Redirect the PNG to a file.") }
            FileHandle.standardOutput.write(out)
        }
        exit(0)
    }
}
