import AppKit
import SwiftUI
import ScreenCaptureKit

private final class PickerPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    var escape: () -> Void = {}
    override func cancelOperation(_ sender:Any?) { escape() }
}

private final class PickSurface: NSView {
    var highlight: CGRect? {
        didSet {
            guard oldValue != highlight else { return }
            if let oldValue { setNeedsDisplay(oldValue.insetBy(dx:-2,dy:-2)) }
            if let highlight { setNeedsDisplay(highlight.insetBy(dx:-2,dy:-2)) }
        }
    }
    var choose: (CGPoint,CGRect?) -> Void = { _,_ in }
    private var anchor:CGPoint?
    private(set) var cropping = false
    override func mouseDown(with event:NSEvent) {
        anchor = window?.convertPoint(toScreen:event.locationInWindow)
        cropping = false
    }
    private func region(_ a:CGPoint,_ b:CGPoint) -> CGRect {
        CGRect(x:min(a.x,b.x),y:min(a.y,b.y),width:abs(a.x-b.x),height:abs(a.y-b.y))
    }
    override func mouseDragged(with event:NSEvent) {
        guard let anchor, let window else { return }
        let rect = region(anchor,window.convertPoint(toScreen:event.locationInWindow))
        guard cropping || max(rect.width,rect.height) > 5 else { return }
        cropping = true
        highlight = window.convertFromScreen(rect)
    }
    override func acceptsFirstMouse(for event:NSEvent?) -> Bool { true }
    override func mouseUp(with event:NSEvent) {
        guard let location = window?.convertPoint(toScreen:event.locationInWindow) else { return }
        let origin = anchor ?? location
        choose(origin,cropping ? region(origin,location) : nil)
        cropping = false
        anchor = nil
    }
    override func resetCursorRects() { addCursorRect(bounds,cursor:.crosshair) }
    override func draw(_ dirtyRect:NSRect) {
        guard let rect = highlight, !rect.isEmpty else { return }
        let path = NSBezierPath(roundedRect:rect.insetBy(dx:1,dy:1),xRadius:6,yRadius:6)
        NSColor.controlAccentColor.withAlphaComponent(0.08).setFill(); path.fill()
        NSColor.controlAccentColor.setStroke(); path.lineWidth = 2; path.stroke()
    }
}

/// A session lives only from invocation to dismissal. Picking never sends input to the source window.
@MainActor final class ContextPicker {
    private var panels: [PickerPanel] = []
    private var timer: Timer?
    private var hoverTask: Task<Void,Never>?
    private var selectionTask: Task<Void,Never>?
    private var keyMonitor: Any?
    private var lastPoint: CGPoint?
    private var generation = 0
    private(set) var hovered: PickTarget?
    var ended: () -> Void = {}
    var tearOff: ((PickTarget,CGRect) -> Void)?
    var active: Bool { !panels.isEmpty || selectionTask != nil }
    var onlyOwner: pid_t?
    private static func flip(_ rect:CGRect) -> CGRect {
        CGRect(x:rect.minX,y:CGDisplayBounds(CGMainDisplayID()).height-rect.maxY,width:rect.width,height:rect.height)
    }
    private func panel(_ rect:NSRect) -> PickerPanel {
        let style:NSWindow.StyleMask = [.borderless,.nonactivatingPanel]
        let p = PickerPanel(contentRect:rect,styleMask:style,backing:.buffered,defer:false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.level = .popUpMenu
        p.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary,.ignoresCycle]
        p.appearance = NSAppearance(named:.aqua)
        p.escape = { [weak self] in self?.close() }
        return p
    }
    func start() {
        guard !active else { return }
        generation += 1
        beginPicking()
    }
    private func beginPicking() {
        for screen in NSScreen.screens {
            let p = panel(screen.frame)
            p.hasShadow = false
            // A tiny nonzero alpha on the surface makes the clear area hit-testable by WindowServer.
            p.backgroundColor = NSColor.white.withAlphaComponent(0.005)
            let surface = PickSurface(frame:NSRect(origin:.zero,size:screen.frame.size))
            surface.choose = { [weak self] point,crop in self?.pickLive(point,crop:crop) }
            let hint = "Click to tear off   ·   Drag to crop   ·   Esc to cancel"
            let guide = NSHostingView(rootView:HStack(spacing:8) {
                Image(nsImage:NSImage(named:"SwallowMenu") ?? NSImage()).resizable().frame(width:17,height:17)
                Text(hint).font(.system(size:12,weight:.medium))
            }.padding(.horizontal,14).padding(.vertical,8).glass(18))
            let size = guide.fittingSize
            guide.frame = NSRect(x:surface.bounds.midX-size.width/2,y:screen.visibleFrame.minY-screen.frame.minY+18,width:size.width,height:size.height)
            surface.addSubview(guide)
            p.contentView = surface
            panels.append(p)
            p.orderFrontRegardless()
        }
        let underPointer = panels.first { $0.frame.contains(NSEvent.mouseLocation) }
        (underPointer ?? panels.first)?.makeKey()
        if keyMonitor == nil { installPickerKeys() }
        let clock = Timer(timeInterval:1/30,repeats:true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        RunLoop.main.add(clock,forMode:.common)
        timer = clock
        poll()
    }
    private func installPickerKeys() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching:.keyDown) { [weak self] event in
            guard let self else { return event }
            if event.keyCode == 53 { self.close(); return nil }
            return event
        }
    }
    private func poll() {
        let point = NSEvent.mouseLocation
        guard hoverTask == nil, lastPoint != point,
              !panels.contains(where:{ ($0.contentView as? PickSurface)?.cropping == true }) else { return }
        lastPoint = point
        let q = Self.flip(CGRect(origin:point,size:.zero)).origin, owner = onlyOwner, token = generation
        hoverTask = Task {
            let (hit,area) = await Task.detached(priority:.userInitiated) {
                let hit = ScreenInspector.target(at:q,onlyOwner:owner)
                return (hit,hit.map { ScreenInspector.pane($0) })
            }.value
            guard !Task.isCancelled, generation == token else { return }
            hoverTask = nil
            guard abs(point.x-NSEvent.mouseLocation.x)+abs(point.y-NSEvent.mouseLocation.y) < 6 else { return }
            hovered = hit
            for p in panels {
                guard let surface = p.contentView as? PickSurface, !surface.cropping else { continue }
                surface.highlight = area.map { p.convertFromScreen(Self.flip($0)) }
            }
        }
    }
    private func stopPicking() {
        timer?.invalidate(); timer = nil
        hoverTask?.cancel(); hoverTask = nil
        lastPoint = nil; hovered = nil
        panels.forEach { $0.orderOut(nil) }; panels.removeAll()
    }
    private func pickLive(_ point:CGPoint,crop:CGRect?) {
        guard selectionTask == nil, let tearOff else { return }
        let q = Self.flip(CGRect(origin:point,size:.zero)).origin, owner = onlyOwner, token = generation
        let requested = crop.map(Self.flip)
        selectionTask = Task {
            let result = await Task.detached(priority:.userInitiated) { () -> (PickTarget,CGRect)? in
                guard let hit = ScreenInspector.target(at:q,onlyOwner:owner) else { return nil }
                let rect = requested?.intersection(hit.windowFrame) ?? ScreenInspector.pane(hit)
                return (hit,rect)
            }.value
            guard !Task.isCancelled, token == generation else { return }
            guard let (hit,rect) = result else { selectionTask = nil; lastPoint = nil; return }
            close()
            tearOff(hit,rect)
        }
    }
    func enableImage() {
        // Ask through the same API as Tear Off. This does not start a stream.
        Task {
            do {
                _ = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            } catch {
                NSLog("Swallow Screen Recording request failed (%@ %ld)", (error as NSError).domain, (error as NSError).code)
                if let url = URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                    NSWorkspace.shared.open(url)
                }
            }
        }
    }
    func close() {
        guard active else { return }
        generation += 1
        selectionTask?.cancel(); selectionTask = nil
        stopPicking()
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor); self.keyMonitor = nil }
        ended()
    }
}
