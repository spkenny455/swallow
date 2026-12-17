import AppKit
import ScreenCaptureKit
import CoreImage
import SwiftUI

// Only changed frames travel to the panel. Keep at most one frame in transit.
private final class LiveFrames: NSObject, SCStreamOutput, SCStreamDelegate {
    private static let renderer = CIContext(options:[.cacheIntermediates:false])
    private static let colorSpace = CGColorSpace(name:CGColorSpace.sRGB)!
    private let pending = NSLock()
    private var latest:CGImage?
    private var scheduled = false
    private func enqueue(_ frame:CGImage?) {
        pending.lock()
        latest = frame
        let post = !scheduled
        scheduled = true
        pending.unlock()
        guard post else { return }
        DispatchQueue.main.async {
            self.pending.lock()
            let image = self.latest
            self.latest = nil
            self.scheduled = false
            self.pending.unlock()
            self.receive(image)
        }
    }
    private let crop:CGRect
    private let receive:@MainActor (CGImage?) -> Void
    private let stopped:@MainActor () -> Void
    init(crop:CGRect,receive:@escaping @MainActor (CGImage?) -> Void,stopped:@escaping @MainActor () -> Void) {
        self.crop = crop
        self.receive = receive
        self.stopped = stopped
    }
    func stream(_ stream:SCStream,didStopWithError error:Error) {
        DispatchQueue.main.async { self.stopped() }
    }
    func stream(_ stream:SCStream,didOutputSampleBuffer sample:CMSampleBuffer,of type:SCStreamOutputType) {
        guard type == .screen, let info = (CMSampleBufferGetSampleAttachmentsArray(sample,createIfNecessary:false)
                as? [[SCStreamFrameInfo:Any]])?.first, let raw = info[.status] as? Int,
              let status = SCFrameStatus(rawValue:raw) else { return }
        if status == .suspended || status == .blank || status == .stopped {
            enqueue(nil)
            return
        }
        guard status == .complete || status == .started, let buffer = sample.imageBuffer else { return }
        autoreleasepool { render(buffer) }
    }
    private func render(_ buffer:CVPixelBuffer) {
        let source = CIImage(cvPixelBuffer:buffer)
        let size = source.extent.size
        let rect = CGRect(x:crop.minX*size.width,y:(1-crop.maxY)*size.height,
                          width:crop.width*size.width,height:crop.height*size.height).integral.intersection(source.extent)
        guard !rect.isEmpty else { enqueue(nil); return }
        let image = Self.renderer.createCGImage(source,from:rect,format:.BGRA8,colorSpace:Self.colorSpace,deferred:false)
        enqueue(image)
    }
}

private struct MiniGlyph: View {
    let name:String
    var body: some View {
        Image(systemName:name).font(.system(size:12,weight:.semibold))
            .foregroundStyle(.primary).frame(width:30,height:30).glass(15)
    }
}

@MainActor final class TearPanel: NSPanel {
    let source:WindowTarget
    let crop:CGRect
    let number:CGWindowID
    private let ratio:CGFloat
    private let picture = NSView()
    private let pause = NSTextField(labelWithString:"Paused")
    private var controls = [NSView]()
    private var stream:SCStream?
    private var receiver:LiveFrames?
    private var launch:Task<Void,Never>?
    private var drag:(CGPoint,CGRect,Bool,Bool)?
    private var moved = false
    private var closed = false
    private(set) var paused = false
    func minimized(_ value:Bool) {
        guard paused != value else { return }
        paused = value
        if value {
            pause.stringValue = "Paused"
            pause.isHidden = false
            displayedFrame = nil
        }
    }
    var expand:() -> Void = {}
    var remove:() -> Void = {}
    var failed:() -> Void = {}
    private(set) var displayedFrame:CGImage? {
        didSet { picture.layer?.contents = displayedFrame }
    }
    var hasFrame:Bool { displayedFrame != nil }
    override var canBecomeKey:Bool { false }
    override var canBecomeMain:Bool { false }

    init(target:PickTarget,window:AXUIElement,rect:CGRect,free:CGRect,other:CGRect?) {
        source = WindowTarget(owner:target.pid,element:window,title:target.windowTitle,rawTitle:target.windowTitle,document:nil,menuItem:false)
        number = target.windowID
        let base = target.windowFrame
        crop = CGRect(x:(rect.minX-base.minX)/base.width,y:(rect.minY-base.minY)/base.height,
                      width:rect.width/base.width,height:rect.height/base.height)
        ratio = min(4,max(0.35,rect.width/rect.height))
        let width = min(390,free.width*0.36,free.height*0.46*ratio)
        let size = CGSize(width:width+8,height:width/ratio+8)
        var initial = CGRect(x:free.maxX-size.width-14,y:free.maxY-size.height-14,width:size.width,height:size.height)
        if let other, initial.intersects(other) {
            initial.origin.y = free.minY+14
            if initial.intersects(other) { initial.origin.x = free.minX+14 }
        }
        super.init(contentRect:initial,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        title = "Tear Off · " + target.app
        isOpaque = false
        hasShadow = true
        backgroundColor = .clear
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary,.ignoresCycle]
        appearance = NSAppearance(named:.aqua)
        acceptsMouseMovedEvents = true
        let root = NSView(frame:CGRect(origin:.zero,size:size))
        contentView = root
        let rim:NSView
        if #available(macOS 26,*) {
            let glass = NSGlassEffectView(frame:root.bounds)
            glass.cornerRadius = 21
            rim = glass
        } else {
            let blur = NSVisualEffectView(frame:root.bounds)
            blur.state = .active
            blur.material = .popover
            blur.wantsLayer = true
            blur.layer?.cornerRadius = 21
            blur.layer?.masksToBounds = true
            rim = blur
        }
        rim.autoresizingMask = [.width,.height]
        root.addSubview(rim)
        picture.frame = root.bounds.insetBy(dx:4,dy:4)
        picture.autoresizingMask = [.width,.height]
        picture.wantsLayer = true
        picture.layer?.contentsGravity = .resizeAspect
        picture.layer?.cornerRadius = 17
        picture.layer?.cornerCurve = .continuous
        picture.layer?.masksToBounds = true
        picture.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        root.addSubview(picture)
        pause.font = .systemFont(ofSize:13,weight:.medium)
        pause.textColor = .secondaryLabelColor
        pause.alignment = .center
        pause.frame = CGRect(x:0,y:size.height/2-9,width:size.width,height:18)
        pause.autoresizingMask = [.width,.minYMargin,.maxYMargin]
        pause.stringValue = "Connecting…"
        root.addSubview(pause)
        for (i,symbol) in ["xmark","arrow.up.left.and.arrow.down.right","arrow.down.right"].enumerated() {
            let glyph = NSHostingView(rootView:MiniGlyph(name:symbol))
            glyph.frame = CGRect(x:i == 0 ? 11 : size.width-41,y:i == 2 ? 11 : size.height-41,width:30,height:30)
            glyph.autoresizingMask = [i == 0 ? .maxXMargin : .minXMargin,i == 2 ? .maxYMargin : .minYMargin]
            glyph.toolTip = ["Close preview","Open window","Drag to resize"][i]
            glyph.alphaValue = 0
            root.addSubview(glyph)
            controls.append(glyph)
        }
        let area = NSTrackingArea(rect:.zero,options:[.activeAlways,.inVisibleRect,.mouseEnteredAndExited],owner:self)
        root.addTrackingArea(area)
    }

    func start() {
        orderFrontRegardless()
        hover(frame.contains(NSEvent.mouseLocation))
        launch = Task { [weak self] in
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(true,onScreenWindowsOnly:false)
                guard let self, !closed else { return }
                guard let window = content.windows.first(where:{ $0.windowID == self.number && $0.owningApplication?.processID == self.source.owner })
                else { failed(); return }
                let filter = SCContentFilter(desktopIndependentWindow:window)
                let config = SCStreamConfiguration()
                let scale = min(CGFloat(filter.pointPixelScale),2048/max(window.frame.width,window.frame.height))
                config.width = max(2,Int(window.frame.width*scale))
                config.height = max(2,Int(window.frame.height*scale))
                config.showsCursor = false
                config.ignoreShadowsSingleWindow = true
                config.preservesAspectRatio = false
                config.scalesToFit = true
                config.pixelFormat = kCVPixelFormatType_32BGRA
                config.minimumFrameInterval = CMTime(value:1,timescale:20)
                config.queueDepth = 3
                let listener = LiveFrames(crop:crop,receive:{ [weak self] image in
                    guard let self, !self.closed else { return }
                    if image != nil { self.paused = false }
                    if image == nil, self.pause.stringValue != "Paused" { self.pause.stringValue = "Paused" }
                    if self.pause.isHidden != (image != nil) { self.pause.isHidden = image != nil }
                    self.displayedFrame = image
                },stopped:{ [weak self] in self?.remove() })
                let capture = SCStream(filter:filter,configuration:config,delegate:listener)
                try capture.addStreamOutput(listener,type:.screen,sampleHandlerQueue:DispatchQueue(label:"swallow.live.frames",qos:.userInitiated))
                receiver = listener
                stream = capture
                try await capture.startCapture()
                if closed { try? await capture.stopCapture(); return }
                // Static windows may never issue a second dirty frame. Seed just the crop once.
                if !hasFrame && !paused {
                    try? await Task.sleep(nanoseconds:350_000_000)
                    if !hasFrame && !closed && !paused,
                       let still = try? await SCScreenshotManager.captureImage(contentFilter:filter,configuration:config),
                       !hasFrame && !closed && !paused {
                        displayedFrame = ImageCrop.crop(still,selection:crop,window:CGRect(x:0,y:0,width:1,height:1))
                        pause.stringValue = "Paused"
                        pause.isHidden = hasFrame
                    }
                }
            } catch {
                if let self, !self.closed { self.failed() }
            }
        }
    }
    func stop() {
        closed = true
        launch?.cancel()
        launch = nil
        orderOut(nil)
        if let stream { stream.stopCapture(completionHandler:nil) }
        stream = nil
        receiver = nil
        displayedFrame = nil
    }
    func hover(_ on:Bool) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.1
            controls.forEach { $0.animator().alphaValue = on ? 1 : 0 }
        }
    }
    override func mouseEntered(with event:NSEvent) { hover(true) }
    override func mouseExited(with event:NSEvent) { hover(false) }
    override func sendEvent(_ event:NSEvent) {
        let local = event.locationInWindow
        switch event.type {
        case .leftMouseDown:
            moved = false
            let left = local.x < 38 && local.y < 38
            drag = (convertPoint(toScreen:local),frame,left || (local.x > frame.width-38 && local.y < 38),left)
        case .leftMouseDragged:
            guard let (start,original,resize,left) = drag else { return }
            let point = convertPoint(toScreen:local)
            let dx = point.x-start.x, dy = point.y-start.y
            guard moved || hypot(dx,dy)>3 else { return }
            moved = true
            guard let free = (NSScreen.screens.first { $0.frame.contains(point) } ?? screen)?.visibleFrame else { return }
            var next = original.offsetBy(dx:dx,dy:dy)
            if resize {
                let delta = abs(dx) > abs(dy) ? (left ? -dx : dx) : -dy*ratio
                let limit = min(free.width-8,(original.maxY-free.minY-8)*ratio)
                let w = min(max(max(150,100*ratio),original.width-8+delta),max(1,limit))
                let x = left ? original.maxX-w-8 : original.minX
                next = CGRect(x:max(free.minX,min(free.maxX-w-8,x)),y:original.maxY-8-w/ratio,width:8+w,height:8+w/ratio)
            } else {
                let safe = free.insetBy(dx:12,dy:12)
                if next.minX < safe.minX+15 { next.origin.x = safe.minX }
                if next.maxX > safe.maxX-15 { next.origin.x = safe.maxX-next.width }
                if next.minY < safe.minY+15 { next.origin.y = safe.minY }
                if next.maxY > safe.maxY-15 { next.origin.y = safe.maxY-next.height }
            }
            setFrame(next,display:true)
        case .leftMouseUp:
            guard drag != nil else { return }
            drag = nil
            if !moved {
                if controls[0].frame.contains(local) && controls[0].alphaValue > 0 { remove() }
                else { expand() }
            }
        default: super.sendEvent(event)
        }
    }
}

@MainActor final class TearOff {
    private(set) var panels = [TearPanel]()
    private(set) var expanded:TearPanel?
    private var previous:WindowTarget?
    private var watch:Timer?
    private var probe:Task<Void,Never>?
    private var entered = false
    private var deadline:TimeInterval = 0
    private var transition:NSPanel?

    private func notice(_ title:String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.runModal()
    }
    func add(_ hit:PickTarget,_ rect:CGRect) {
        guard panels.count < 2 else { notice("Close a preview before opening another."); return }
        guard AXIsProcessTrusted() else {
            notice("Allow Swallow in System Settings → Privacy & Security → Accessibility to use Tear Off."); return
        }
        guard !hit.protected else {
            notice("Tear Off can’t show protected content."); return
        }
        guard let window = hit.window else {
            notice("Swallow couldn’t identify the window. Try selecting another part of it."); return
        }
        guard CGPreflightScreenCaptureAccess() else {
            notice("Allow screen recording for Swallow in System Settings to use Tear Off."); return
        }
        guard !rect.isNull, rect.width >= 12, rect.height >= 12,
              let screen = NSScreen.screens.first(where:{ $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else {
            notice("Choose a larger area with room for a preview."); return
        }
        AXUIElementSetMessagingTimeout(window,0.18)
        let mini = TearPanel(target:hit,window:window,rect:rect,free:screen.visibleFrame,other:panels.first?.frame)
        mini.expand = { [weak self,weak mini] in if let mini { self?.open(mini) } }
        mini.remove = { [weak self,weak mini] in if let mini { self?.close(mini) } }
        mini.failed = { [weak self,weak mini] in
            if let mini { self?.close(mini); self?.notice("Couldn’t start a live preview of this window.") }
        }
        panels.append(mini)
        mini.start()
        if watch == nil {
            let timer = Timer(timeInterval:0.25,repeats:true) { [weak self] _ in
                MainActor.assumeIsolated { self?.check() }
            }
            timer.tolerance = 0.04
            RunLoop.main.add(timer,forMode:.common)
            watch = timer
        }
    }

    private func focused(_ mini:TearPanel) -> Bool {
        guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier == mini.source.owner,
              let current = WindowTarget.focusedElement(in:app) else { return false }
        return CFEqual(current,mini.source.element)
    }
    private func check() {
        // A slow source must not stall global shortcuts. Allow only one batch
        // in flight, and ignore results for a panel closed during the probe.
        if probe == nil {
            let minis = panels
            let sources = panels.map { $0.source.element }
            probe = Task { [weak self] in
                let results = await Task.detached(priority:.utility) {
                    sources.map { element -> (AXError,Bool) in
                        var value:CFTypeRef?
                        let status = AXUIElementCopyAttributeValue(element,kAXMinimizedAttribute as CFString,&value)
                        return (status,value as? Bool == true)
                    }
                }.value
                guard let self, !Task.isCancelled else { return }
                self.probe = nil
                for (mini,(status,minimized)) in zip(minis,results) {
                    guard self.panels.contains(where:{ $0 === mini }) else { continue }
                    if status == .invalidUIElement || NSRunningApplication(processIdentifier:mini.source.owner) == nil {
                        self.close(mini)
                    } else if status == .success { mini.minimized(minimized) }
                }
            }
        }
        guard let expanded else { return }
        if focused(expanded) { entered = true }
        else if entered || ProcessInfo.processInfo.systemUptime > deadline { collapse(restore:false) }
    }
    private func destination(_ mini:TearPanel) -> CGRect? {
        guard let rect = WindowSplit.frame(of:mini.source.element) else { return nil }
        let part = mini.crop
        return CGRect(x:rect.minX+part.minX*rect.width-4,
                      y:CGDisplayBounds(CGMainDisplayID()).height-rect.minY-part.maxY*rect.height-4,
                      width:part.width*rect.width+8,height:part.height*rect.height+8)
    }
    private func open(_ mini:TearPanel) {
        if expanded != nil { collapse(restore:false) }
        let origin = WindowTarget.foreground()
        // ScreenCaptureKit can drop the frame before the AX minimize poll runs.
        let resuming = mini.paused || !mini.hasFrame
        if resuming { AXUIElementSetMessagingTimeout(mini.source.element,0.55) }
        defer { if resuming { AXUIElementSetMessagingTimeout(mini.source.element,0.18) } }
        // Restoring a minimized window can time out in AX while the Dock is
        // still animating it. Let the existing focus check verify the result.
        let restored = mini.source.restore()
        guard restored || resuming else {
            if mini.source.isAvailable { notice("Couldn’t bring that window forward.") }
            return
        }
        previous = origin
        let home = mini.frame
        expanded = mini
        entered = !resuming && focused(mini)
        deadline = ProcessInfo.processInfo.systemUptime + (resuming ? 1.5 : 0.9)
        if resuming {
            // The Dock can finish unminimizing after AXRaise and leave the old window key.
            DispatchQueue.main.asyncAfter(deadline:.now()+0.5) { [weak self,weak mini] in
                guard let self, let mini, self.expanded === mini, !self.entered, !self.focused(mini),
                      let origin, let front = WindowTarget.focusedElement(in:NSWorkspace.shared.frontmostApplication),
                      CFEqual(origin.element,front) else { return }
                NSLog("Swallow Tear Off: restoring focus after unminimize")
                _ = mini.source.restore()
            }
        }
        mini.hover(false)
        mini.orderOut(nil)
        guard let image = mini.displayedFrame, let end = destination(mini),
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        // Only a disposable snapshot moves. An early Escape never races the live panel.
        let ghost = NSPanel(contentRect:home,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        ghost.level = .floating
        ghost.ignoresMouseEvents = true
        ghost.isOpaque = false
        ghost.backgroundColor = .clear
        ghost.hidesOnDeactivate = false
        ghost.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary,.ignoresCycle]
        let surface = NSView(frame:CGRect(origin:.zero,size:home.size))
        surface.wantsLayer = true
        surface.layer?.cornerRadius = 19
        surface.layer?.masksToBounds = true
        surface.layer?.contents = image
        ghost.contentView = surface
        transition = ghost
        ghost.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            context.timingFunction = CAMediaTimingFunction(name:.easeOut)
            ghost.animator().setFrame(end,display:true)
            ghost.animator().alphaValue = 0
        } completionHandler: {
            MainActor.assumeIsolated {
                ghost.orderOut(nil)
                if self.transition === ghost { self.transition = nil }
            }
        }
    }
    func escape() -> Bool {
        guard let expanded else { return false }
        guard focused(expanded) else { collapse(restore:false); return false }
        DispatchQueue.main.async { [weak self,weak expanded] in
            guard let self, let expanded, self.expanded === expanded else { return }
            self.collapse(restore:self.focused(expanded))
        }
        return true
    }
    private func collapse(restore:Bool) {
        guard let mini = expanded else { return }
        transition?.orderOut(nil)
        transition = nil
        expanded = nil
        let back = previous
        previous = nil
        if restore, let back, !CFEqual(back.element,mini.source.element) { _ = back.restore() }
        mini.orderFrontRegardless()
        mini.hover(mini.frame.contains(NSEvent.mouseLocation))
    }
    func close(_ mini:TearPanel) {
        if expanded === mini { transition?.orderOut(nil); transition = nil; expanded = nil; previous = nil }
        panels.removeAll { $0 === mini }
        mini.stop()
        if panels.isEmpty {
            watch?.invalidate()
            watch = nil
            probe?.cancel()
            probe = nil
        }
    }
    func stop() { for panel in panels { close(panel) } }
}
