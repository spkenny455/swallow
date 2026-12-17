import AppKit
import ScreenCaptureKit
import UniformTypeIdentifiers
import ImageIO

/// All frames here are in Quartz global points (origin at the primary display's upper left).
struct PickTarget {
    let pid: pid_t
    let bundle: String?
    let app: String
    let windowID: CGWindowID
    let windowFrame: CGRect
    let windowTitle: String
    let frame: CGRect
    let role: String
    let element: AXUIElement?
    let window: AXUIElement?
    let protected: Bool
}

enum ScreenInspector {
    private static func attribute(_ name:String,_ node:AXUIElement) -> CFTypeRef? {
        var result: CFTypeRef?
        return AXUIElementCopyAttributeValue(node,name as CFString,&result) == .success ? result : nil
    }
    private static func string(_ name:String,_ node:AXUIElement) -> String? {
        let value = attribute(name,node)
        let text = (value as? String) ?? (value as? URL)?.absoluteString ?? (value as? NSNumber)?.stringValue
        guard let clean = text?.trimmingCharacters(in:.whitespacesAndNewlines), !clean.isEmpty else { return nil }
        return String(clean.prefix(16000))
    }
    private static func element(_ name:String,_ node:AXUIElement) -> AXUIElement? {
        guard let v = attribute(name,node), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }
    private static func frame(_ node:AXUIElement) -> CGRect? {
        var position = CGPoint.zero, size = CGSize.zero
        guard let p = attribute(kAXPositionAttribute,node), CFGetTypeID(p) == AXValueGetTypeID(),
              let s = attribute(kAXSizeAttribute,node), CFGetTypeID(s) == AXValueGetTypeID(),
              AXValueGetValue(p as! AXValue,.cgPoint,&position), AXValueGetValue(s as! AXValue,.cgSize,&size) else { return nil }
        return CGRect(origin:position,size:size)
    }
    private static func secure(_ node:AXUIElement) -> Bool {
        string(kAXSubroleAttribute,node) == kAXSecureTextFieldSubrole || (attribute("AXProtectedContent",node) as? Bool == true)
    }

    // A leaf may omit AXWindow. Walk its actual parents, checking protection
    // through the window itself. A broken or cyclic chain cannot authorize capture.
    static func inspect<Node: Hashable>(_ hit: Node, secure: (Node) -> Bool,
                                        isWindow: (Node) -> Bool, parent: (Node) -> Node?)
        -> (window: Node?, protected: Bool) {
        var seen = Set<Node>()
        var node = hit
        for _ in 0..<128 {
            guard seen.insert(node).inserted else { break }
            if secure(node) { return (nil, true) }
            if isWindow(node) { return (node, false) }
            guard let next = parent(node) else { break }
            node = next
        }
        return (nil, false)
    }

    static func target(at point:CGPoint, onlyOwner:pid_t? = nil) -> PickTarget? {
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],kCGNullWindowID) as? [[String:Any]] else { return nil }
        for row in windows {
            guard let pid = row[kCGWindowOwnerPID as String] as? pid_t, pid != getpid(),
                  let layer = row[kCGWindowLayer as String] as? Int, layer == 0,
                  let id = row[kCGWindowNumber as String] as? CGWindowID,
                  let bounds = row[kCGWindowBounds as String] as? NSDictionary,
                  let windowFrame = CGRect(dictionaryRepresentation:bounds), windowFrame.contains(point) else { continue }
            if let onlyOwner, onlyOwner != pid { return nil }
            let app = NSRunningApplication(processIdentifier:pid)
            let root = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(root,0.12)
            var hit: AXUIElement?
            AXUIElementCopyElementAtPosition(root,Float(point.x),Float(point.y),&hit)
            let inspection = hit.map { leaf in
                inspect(leaf, secure: secure, isWindow: {
                    string(kAXRoleAttribute,$0) == kAXWindowRole
                }, parent: { element(kAXParentAttribute,$0) })
            }
            let window = inspection?.window
            let title = window.flatMap { string(kAXTitleAttribute,$0) } ?? row[kCGWindowName as String] as? String ?? ""
            let hitFrame = hit.flatMap(frame)?.intersection(windowFrame)
            let hasHit = hitFrame?.contains(point) == true
            return PickTarget(pid:pid,bundle:app?.bundleIdentifier,app:app?.localizedName ?? "Application",
                              windowID:id,windowFrame:windowFrame,windowTitle:title,
                              frame:hasHit ? hitFrame! : windowFrame,role:hasHit ? (hit.flatMap { string(kAXRoleDescriptionAttribute,$0) } ?? "Element") : "Window",
                              element:hasHit ? hit : nil,window:window,protected:inspection?.protected ?? false)
        }
        return nil
    }

    // Electron often returns the individual word or button under the pointer.
    // Prefer a scrollable pane and fall back to a substantial accessible group.
    static func pane(_ target:PickTarget) -> CGRect {
        let window = target.windowFrame
        var node = target.element, group:CGRect?
        for _ in 0..<18 {
            guard let current = node, let role = string(kAXRoleAttribute,current), role != kAXWindowRole else { break }
            if let rect = frame(current)?.intersection(window),
               rect.width >= min(230,window.width*0.35), rect.height >= min(220,window.height*0.45) {
                if [kAXScrollAreaRole,kAXListRole,kAXTableRole,"AXWebArea"].contains(role) {
                    if let group, role == "AXWebArea" { return chatColumn(group,target) }
                    return chatColumn(rect,target)
                }
                if role == kAXGroupRole, rect.height >= window.height*0.55, group == nil { group = rect }
            }
            node = element(kAXParentAttribute,current)
        }
        return chatColumn(group ?? window,target)
    }

    private static func chatColumn(_ pane:CGRect,_ target:PickTarget) -> CGRect {
        guard target.bundle == "com.anthropic.claudefordesktop", pane.width > 840,
              pane.height > target.windowFrame.height*0.65 else { return pane }
        // Probe the composer beneath the transcript. Read only roles and geometry.
        let root = AXUIElementCreateApplication(target.pid)
        AXUIElementSetMessagingTimeout(root,0.08)
        var field:AXUIElement?
        guard AXUIElementCopyElementAtPosition(root,Float(pane.midX),Float(target.windowFrame.maxY-48),&field) == .success,
              let field, let owner = element(kAXWindowAttribute,field), let window = target.window, CFEqual(owner,window),
              !secure(field), string(kAXRoleAttribute,field) == kAXTextAreaRole, let rect = frame(field),
              rect.width > 250, rect.width < pane.width*0.8, abs(rect.midX-pane.midX)<100 else { return pane }
        let width = min(pane.width,rect.width+190)
        return CGRect(x:pane.midX-width/2,y:pane.minY,width:width,height:pane.height)
    }

    static func capture(window:SCWindow,selection:CGRect) async throws -> CGImage? {
        let filter = SCContentFilter(desktopIndependentWindow:window)
        let config = SCStreamConfiguration()
        let scale = min(CGFloat(filter.pointPixelScale),4096 / max(window.frame.width,window.frame.height))
        config.width = max(1,Int((window.frame.width*scale).rounded()))
        config.height = max(1,Int((window.frame.height*scale).rounded()))
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        let image = try await SCScreenshotManager.captureImage(contentFilter:filter,configuration:config)
        return ImageCrop.crop(image,selection:selection,window:window.frame)
    }
}

enum AttachmentLimits {
    static let textBytes = 8 * 1024 * 1024
    static let imageBytes = 25 * 1024 * 1024
    static let imagePixels = 32_000_000

    static func validImageSize(width:Int, height:Int) -> Bool {
        width > 0 && height > 0 && width <= imagePixels / height
    }

    static func decodeImage(_ data:Data) throws -> CGImage {
        guard data.count <= imageBytes else { throw error("The image exceeds the 25 MiB size limit.") }
        guard let source = CGImageSourceCreateWithData(data as CFData,[kCGImageSourceShouldCache:false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { throw CocoaError(.fileReadCorruptFile) }
        guard validImageSize(width:width,height:height) else { throw error("The image exceeds the 32 megapixel limit.") }
        guard let image = CGImageSourceCreateImageAtIndex(source,0,nil),
              validImageSize(width:image.width,height:image.height) else { throw CocoaError(.fileReadCorruptFile) }
        return image
    }

    static func png(_ image:CGImage) throws -> Data {
        guard validImageSize(width:image.width,height:image.height) else { throw error("The image exceeds the 32 megapixel limit.") }
        guard let data = NSBitmapImageRep(cgImage:image).representation(using:.png,properties:[:]) else {
            throw error("Couldn’t prepare the selected image.")
        }
        guard data.count <= imageBytes else { throw error("The encoded image exceeds the 25 MiB size limit.") }
        return data
    }

    private static func error(_ detail:String) -> NSError {
        NSError(domain:"Swallow.Attachments",code:2,userInfo:[NSLocalizedDescriptionKey:detail])
    }
}
