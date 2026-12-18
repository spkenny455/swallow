#if SWALLOW_UI_TESTS
import AppKit
import SwiftUI

extension Coordinator {
    func verifyAccessMenu(_ menu:NSMenu,_ bridge:CanvasAccessBridge) {
        guard let home=ProcessInfo.processInfo.environment["SWALLOW_TEST_HOME"],
              home.hasPrefix("/private/tmp/swallow-access."),Bundle.main.bundleIdentifier?.hasPrefix("local.swallow.test.")==true,
              menu.item(withTitle:"Agent Access…") != nil else { exit(64) }
        let root=URL(fileURLWithPath:home)
        let pad=try! bridge.canvas()
        let original=CanvasItem(kind:.note,frame:CGRect(x:100,y:160,width:180,height:31),text:"Original idea")
        let privateNote=CanvasItem(kind:.note,frame:CGRect(x:300,y:360,width:180,height:31),text:"Unselected")
        pad.session.changeItems { $0=[original,privateNote] }
        pad.session.selection=[original.id]
        let guide=NSHostingView(rootView:ShortcutGuide(lights:GuideLights(),close:{}).environment(\.colorScheme,.light).background(Color.white))
        let preview=NSWindow(contentRect:.zero,styleMask:.borderless,backing:.buffered,defer:false)
        preview.contentView=guide
        preview.setContentSize(guide.fittingSize)
        guide.frame.size=guide.fittingSize
        guide.layoutSubtreeIfNeeded()
        if let bitmap=guide.bitmapImageRepForCachingDisplay(in:guide.bounds) {
            guide.cacheDisplay(in:guide.bounds,to:bitmap)
            try! bitmap.representation(using:.png,properties:[:])!.write(to:root.appendingPathComponent("guide.png"))
        }
        let board=NSPasteboard.withUniqueName()
        board.setString("Before",forType:.string)
        bridge.access.testPasteboard=board
        let rail=EdgeRail(state:state,defaults:.standard,agentAccess:bridge.access)
        edgeRail=rail
        rail.show()
        rail.setExpanded(true,animated:false)
        @MainActor func locate(_ view:NSView) -> NSButton? {
            if view.identifier?.rawValue=="rail-copy-agent-prompt" {return view as? NSButton}
            for child in view.subviews { if let b=locate(child) {return b} }
            return nil
        }
        guard let surface=NSApp.windows.first(where:{$0.windowNumber==rail.number})?.contentView,
              let copy=locate(surface) else { exit(67) }
        precondition(copy.title=="Copy agent setup prompt" && copy.intrinsicContentSize.width<=copy.bounds.width)
        if let bitmap=surface.bitmapImageRepForCachingDisplay(in:surface.bounds) {
            surface.cacheDisplay(in:surface.bounds,to:bitmap)
            try! bitmap.representation(using:.png,properties:[:])!.write(to:root.appendingPathComponent("sidebar.png"))
        }
        setbuf(stdout,nil)
        print("ready")
        DispatchQueue.global().async {
            while let button=readLine() {
                DispatchQueue.main.sync {
                    if button=="quit" {bridge.access.testPasteboard?.releaseGlobally();exit(0)}
                    guard let board=bridge.access.testPasteboard else {exit(68)}
                    let prior=board.changeCount
                    if button=="sidebar" {
                        board.clearContents()
                        copy.performClick(nil)
                        precondition(board.string(forType:.string)==CanvasAgentAccess.setupPrompt)
                        precondition(copy.title.contains("Copied"))
                        print("Copied")
                        return
                    }
                    let timer=Timer(timeInterval:0.18,repeats:false) { _ in
                        MainActor.assumeIsolated {
                            guard let alert=bridge.access.alert,let control=alert.buttons.first(where:{ $0.title==button }) else {exit(65)}
                            control.performClick(nil)
                        }
                    }
                    RunLoop.main.add(timer,forMode:.modalPanel)
                    guard let entry=bridge.access.entry,let action=entry.action else { exit(66) }
                    if button=="Enable and Copy" || button=="Cancel" {
                        copy.performClick(nil)
                    } else { precondition(NSApp.sendAction(action,to:entry.target,from:entry)) }
                    if button=="Enable and Copy" || button=="Copy Setup Prompt" {
                        precondition(board.changeCount>prior)
                        try! board.string(forType:.string)!.write(to:root.appendingPathComponent("prompt.txt"),atomically:true,encoding:.utf8)
                    } else { precondition(board.changeCount==prior) }
                    print(bridge.access.level.rawValue)
                }
            }
            exit(0)
        }
    }
}
#endif
