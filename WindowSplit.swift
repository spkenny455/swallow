import AppKit
import ApplicationServices

struct WindowSplit {
    let original: CGRect
    let tiled: CGRect

    func preservingOriginal(from previous: WindowSplit?) -> WindowSplit {
        // A subsequent split can observe a different half or a frame still settling.
        // Only a solo selection ends this window's chain.
        WindowSplit(original:previous?.original ?? original,tiled:tiled)
    }

    @MainActor func restore(_ window: AXUIElement) -> Bool {
        let attributes = Self.read(window,Self.layoutAttributes)
        guard attributes[2] as? Bool != true, let current = Self.rect(attributes) else { return false }
        guard !Self.closeEnough(current,original) else { return true }
        // Allow edge insets on either half, while respecting a manual layout away from the tiles.
        if !Self.closeEnough(current,tiled) {
            guard let (left,right) = Self.halves(for:current),
                  [left,right].contains(where:{ Self.closeEnough(current,$0,tolerance:16) }) else { return true }
        }
        guard let top = NSScreen.screens.first?.frame.maxY else { return false }
        let titlePoint = NSPoint(x:original.midX,y:top-original.minY-12)
        guard NSScreen.screens.contains(where:{ $0.frame.contains(titlePoint) }) else { return false }
        if Self.write(window,from:current,to:original), Self.verify(window,original) { return true }
        if let partial = Self.frame(of:window) {
            _ = Self.write(window,from:partial,to:current)
        }
        return false
    }

    private static let geometry = [kAXPositionAttribute,kAXSizeAttribute]
    private static let layoutAttributes = geometry + ["AXFullScreen",kAXMinimizedAttribute]

    private static func read(_ window:AXUIElement,_ keys:[String]) -> [CFTypeRef?] {
        WindowTarget.attributes(keys,of:window)
    }

    private static func rect(_ values:[CFTypeRef?]) -> CGRect? {
        var point = CGPoint.zero
        var size = CGSize.zero
        guard let pos = values[0], CFGetTypeID(pos) == AXValueGetTypeID(),
              let dim = values[1], CFGetTypeID(dim) == AXValueGetTypeID(),
              AXValueGetValue(pos as! AXValue,.cgPoint,&point),
              AXValueGetValue(dim as! AXValue,.cgSize,&size) else { return nil }
        return CGRect(origin:point,size:size)
    }

    static func frame(of window:AXUIElement) -> CGRect? { rect(read(window,geometry)) }

    @MainActor static func halves(for frame:CGRect) -> (CGRect,CGRect)? {
        guard let top = NSScreen.screens.first?.frame.maxY else { return nil }
        func desktopRect(_ r:CGRect) -> CGRect { CGRect(x:r.minX,y:top-r.maxY,width:r.width,height:r.height) }
        func overlap(_ screen:NSScreen) -> CGFloat {
            let r = frame.intersection(desktopRect(screen.frame))
            return r.isNull ? 0 : r.width*r.height
        }
        guard let screen = NSScreen.screens.max(by:{ overlap($0)<overlap($1) }) else { return nil }
        let area = desktopRect(screen.visibleFrame)
        return area.divided(atDistance:floor(area.width/2),from:.minXEdge)
    }

    private static func write(_ window:AXUIElement,from old:CGRect,to target:CGRect) -> Bool {
        if old.size != target.size {
            var size = target.size
            guard let value = AXValueCreate(.cgSize,&size),
                  AXUIElementSetAttributeValue(window,kAXSizeAttribute as CFString,value) == .success else { return false }
        }
        if old.origin != target.origin || old.size != target.size {
            var point = target.origin
            guard let value = AXValueCreate(.cgPoint,&point),
                  AXUIElementSetAttributeValue(window,kAXPositionAttribute as CFString,value) == .success else { return false }
        }
        return true
    }

    private static func closeEnough(_ actual:CGRect,_ wanted:CGRect,tolerance:CGFloat = 2) -> Bool {
        abs(actual.minX-wanted.minX)<=tolerance && abs(actual.minY-wanted.minY)<=tolerance &&
        abs(actual.width-wanted.width)<=tolerance && abs(actual.height-wanted.height)<=tolerance
    }

    private static func verify(_ window:AXUIElement,_ wanted:CGRect) -> Bool {
        guard let actual = frame(of:window) else { return false }
        if closeEnough(actual,wanted) { return true }
        // Crossing displays can change size constraints after the position write.
        return write(window,from:actual,to:wanted) && frame(of:window).map { closeEnough($0,wanted) } == true
    }

    @MainActor static func apply(_ left:Entry,_ right:Entry) -> (left:WindowSplit,right:WindowSplit)? {
        guard let a = left.element, let b = right.element, !CFEqual(a,b) else { return nil }
        let first = read(a,layoutAttributes), second = read(b,layoutAttributes)
        guard first[2] as? Bool != true, second[2] as? Bool != true,
              let originalA = rect(first), let originalB = rect(second),
              let (lhs,rhs) = halves(for:originalA) else { return nil }
        let windows = [(a,originalA,first[3] as? Bool == true),(b,originalB,second[3] as? Bool == true)]
        for (window,_,minimized) in windows where minimized {
            _ = AXUIElementSetAttributeValue(window,kAXMinimizedAttribute as CFString,kCFBooleanFalse)
        }
        guard write(a,from:originalA,to:lhs), write(b,from:originalB,to:rhs),
              verify(a,lhs), verify(b,rhs) else {
            for (window,original,minimized) in windows {
                if let current = frame(of:window) { _ = write(window,from:current,to:original) }
                if minimized { _ = AXUIElementSetAttributeValue(window,kAXMinimizedAttribute as CFString,kCFBooleanTrue) }
            }
            return nil
        }
        return (WindowSplit(original:originalA,tiled:lhs),WindowSplit(original:originalB,tiled:rhs))
    }
}
