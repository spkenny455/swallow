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

struct ScreenContext {
    let target: PickTarget
    let fields: [(String,String)]
    var image: CGImage?
    var imageStatus = ""
    var includeDetails = false
}

/// A snapshot contains only captured values. Inspecting an earlier message never queries its source app.
struct SelectionAttachment {
    let app: String
    let bundle: String?
    let windowTitle: String
    let windowID: CGWindowID
    let bounds: CGRect
    let role: String
    let fields: [(String,String)]
    let image: CGImage?
    let imageStatus: String
    let protected: Bool
    var includeDetails = false

    var selectionText: String? {
        fields.first { $0.0 == "Selected text" || $0.0 == "Clicked text" }?.1
    }
    // A selected text range may occupy only one line of a much larger element.
    // The full element screenshot and whole-window fallbacks need explicit consent.
    var imageNeedsConsent: Bool {
        fileName == nil && image != nil && (role == "Window" || fields.contains { $0.0 == "Selected text" })
    }
    var outgoingImage: CGImage? {
        protected || (imageNeedsConsent && !includeDetails) ? nil : image
    }
    var hasExtraDetails: Bool {
        imageNeedsConsent || !windowTitle.isEmpty || fields.contains { $0.0 != "Selected text" && $0.0 != "Clicked text" }
    }

    var fileName: String?
    var fileText: String?

    init(canvas:CGImage,notes:String) {
        app = "Swallow Canvas"; bundle = nil; windowTitle = ""; windowID = 0; bounds = .zero
        role = notes.isEmpty ? "Canvas image" : "Canvas image and notes"
        image = canvas; fields = []; imageStatus = ""
        protected = false
        fileName = "Canvas selection.png"
        fileText = notes.isEmpty ? nil : notes
    }

    init(file url:URL) throws {
        let contentType = UTType(filenameExtension:url.pathExtension)
        fileName = url.lastPathComponent
        app = "File"; bundle = nil; windowTitle = ""; windowID = 0; bounds = .zero
        fields = []; imageStatus = ""; protected = false
        if contentType?.conforms(to:.image) == true {
            role = "Image"
            image = try AttachmentLimits.decodeImage(PrivateInput.read(url,limit:AttachmentLimits.imageBytes))
        } else {
            let data = try PrivateInput.read(url,limit:AttachmentLimits.textBytes)
            guard let content = String(data:data,encoding:.utf8), !content.contains("\0") else {
                throw NSError(domain:"Swallow.Attachments",code:1,userInfo:[NSLocalizedDescriptionKey:"Choose a UTF-8 text file or an image."])
            }
            role = "Text contents"; image = nil; fileText = content
        }
    }

    init(_ context:ScreenContext) {
        let target = context.target
        protected = target.protected
        guard !protected else {
            app = ""; bundle = nil; windowTitle = ""; windowID = 0; bounds = .zero
            role = "Protected selection"; fields = []; image = nil; imageStatus = ""
            return
        }
        app = target.app
        bundle = target.bundle
        windowTitle = target.windowTitle
        windowID = target.windowID
        bounds = target.frame
        role = target.role
        fields = context.fields
        image = context.image
        imageStatus = context.imageStatus
        includeDetails = context.includeDetails
    }

    var title: String {
        if let fileName { return fileName }
        for key in ["Selected text","Clicked text","Label","Description","Value","Page","Document"] {
            if let value = fields.first(where:{ $0.0 == key })?.1 {
                return String(value.prefix(120)).split(whereSeparator:{ $0.isWhitespace }).joined(separator:" ")
            }
        }
        return windowTitle.isEmpty ? role.capitalized : windowTitle
    }
}

struct SelectionMessage: Identifiable {
    let id = UUID()
    let text: String
    let attachments: [SelectionAttachment]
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

    private static func protectedAncestor(of hit:AXUIElement) -> Bool {
        var node:AXUIElement? = hit
        for _ in 0..<24 {
            guard let current = node else { return false }
            if secure(current) { return true }
            node = element(kAXParentAttribute,current)
        }
        return node != nil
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
            let window = hit.flatMap { element(kAXWindowAttribute,$0) ?? (string(kAXRoleAttribute,$0) == kAXWindowRole ? $0 : nil) }
            let title = window.flatMap { string(kAXTitleAttribute,$0) } ?? row[kCGWindowName as String] as? String ?? ""
            let hitFrame = hit.flatMap(frame)?.intersection(windowFrame)
            let hasHit = hitFrame?.contains(point) == true
            return PickTarget(pid:pid,bundle:app?.bundleIdentifier,app:app?.localizedName ?? "Application",
                              windowID:id,windowFrame:windowFrame,windowTitle:title,
                              frame:hasHit ? hitFrame! : windowFrame,role:hasHit ? (hit.flatMap { string(kAXRoleDescriptionAttribute,$0) } ?? "Element") : "Window",
                              element:hasHit ? hit : nil,window:window,protected:hit.map(protectedAncestor) ?? false)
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

    static func context(for target:PickTarget) -> ScreenContext {
        var fields: [(String,String)] = []
        func add(_ label:String,_ text:String?) {
            if let text, !text.isEmpty, !fields.contains(where:{ $0.1 == text }) { fields.append((label,text)) }
        }
        guard !target.protected else { return ScreenContext(target:target,fields:[],imageStatus:"Protected field") }
        if let node = target.element {
            add("Selected text",string(kAXSelectedTextAttribute,node))
            if fields.isEmpty {
                let role = string(kAXRoleAttribute,node)
                if role == kAXStaticTextRole { add("Clicked text",string(kAXValueAttribute,node) ?? string(kAXTitleAttribute,node)) }
                else if role == kAXButtonRole || role == kAXCheckBoxRole || role == kAXRadioButtonRole {
                    add("Clicked text",string(kAXTitleAttribute,node))
                }
            }
            add("Label",string(kAXTitleAttribute,node))
            add("Description",string(kAXDescriptionAttribute,node))
            add("Value",string(kAXValueAttribute,node))
            add("Link",string(kAXURLAttribute,node))
            var ancestor: AXUIElement? = node
            for _ in 0..<18 {
                guard let current = ancestor else { break }
                if string(kAXRoleAttribute,current) == "AXWebArea" {
                    add("Page",string(kAXTitleAttribute,current))
                    add("Page URL",string(kAXURLAttribute,current))
                    break
                }
                ancestor = element(kAXParentAttribute,current)
            }

            // Only inspect descendants of the selected object. Bound AX round trips for large documents.
            var queue = [node], cursor = 0, lines: [String] = []
            let deadline = ProcessInfo.processInfo.systemUptime + 0.3
            while cursor < queue.count, ProcessInfo.processInfo.systemUptime < deadline, !Task.isCancelled {
                let current = queue[cursor]; cursor += 1
                if secure(current) { continue }
                if cursor > 1 {
                    for key in [kAXTitleAttribute,kAXValueAttribute,kAXDescriptionAttribute] {
                        if let line = string(key,current), !lines.contains(line) { lines.append(String(line.prefix(2000))); break }
                    }
                }
                var children: CFArray?
                let remaining = 48 - queue.count
                if remaining > 0, AXUIElementCopyAttributeValues(current,kAXChildrenAttribute as CFString,0,remaining,&children) == .success,
                   let nodes = children as? [AXUIElement] { queue.append(contentsOf:nodes.prefix(remaining)) }
            }
            add("Contents",String(lines.joined(separator:"\n").prefix(16000)))
        }
        if let window = target.window { add("Document",string(kAXDocumentAttribute,window)) }
        return ScreenContext(target:target,fields:fields)
    }

    static func snapshot(for target:PickTarget) async -> CGImage? {
        guard !target.protected, target.element.map(protectedAncestor) != true,
              CGPreflightScreenCaptureAccess(), !Task.isCancelled else { return nil }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true,onScreenWindowsOnly:true)
            guard let window = content.windows.first(where:{ $0.windowID == target.windowID && $0.owningApplication?.processID == target.pid }),
                  target.windowFrame.equalTo(window.frame), !Task.isCancelled else { return nil }
            let image = try await capture(window:window,selection:target.frame)
            return target.element.map(protectedAncestor) == true ? nil : image
        } catch { return nil }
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
    static let messageBytes = 64 * 1024 * 1024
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
