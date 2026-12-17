import AppKit

@MainActor enum ClaudeDelivery {
    private static func attr(_ node:AXUIElement,_ key:String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(node,key as CFString,&value) == .success ? value : nil
    }
    private static func text(_ node:AXUIElement,_ key:String) -> String {
        let value = attr(node,key)
        if let url = value as? URL { return url.absoluteString }
        return value as? String ?? ""
    }
    private static func children(_ node:AXUIElement) -> [AXUIElement] {
        attr(node,kAXChildrenAttribute) as? [AXUIElement] ?? []
    }
    private static func focusedWindow(_ app:NSRunningApplication) -> AXUIElement? {
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root,0.25)
        guard let value = attr(root,kAXFocusedWindowAttribute), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }
    private static func scopedPage(_ node:AXUIElement, id:String) -> AXUIElement? {
        if text(node,kAXRoleAttribute) == "AXWebArea" {
            let raw = text(node,kAXURLAttribute)
            guard let url = URL(string:raw), url.scheme == "https", url.host == "claude.ai", url.pathComponents == ["/","epitaxy",id] else { return nil }
            return node
        }
        for child in children(node) {
            if let page = scopedPage(child,id:id) { return page }
        }
        return nil
    }

    private static func find(_ root:AXUIElement, _ match:(AXUIElement,String)->Bool) -> AXUIElement? {
        var queue = children(root), i = 0
        while i < queue.count && i < 5500 {
            let node = queue[i]; i += 1
            let role = text(node,kAXRoleAttribute)
            if role == "AXWebArea" { continue }
            if match(node,role) { return node }
            // Transcript text cannot contain the destination composer.
            if role != "AXStaticText" { queue.append(contentsOf:children(node)) }
        }
        return nil
    }
    private static func prompt(_ page:AXUIElement) -> AXUIElement? {
        find(page) { node,role in
            role == "AXTextArea" && (text(node,kAXTitleAttribute) == "Prompt" || text(node,kAXDescriptionAttribute) == "Prompt")
        }
    }
    private static func page(_ app:NSRunningApplication,_ id:String) -> AXUIElement? {
        focusedWindow(app).flatMap { scopedPage($0,id:id) }
    }
    private static func key(_ code:CGKeyCode,command:Bool,to app:NSRunningApplication) throws {
        for down in [true,false] {
            guard let event = CGEvent(keyboardEventSource:nil,virtualKey:code,keyDown:down) else {
                throw fail("Couldn’t type into Claude.")
            }
            event.flags = command ? .maskCommand : []
            event.postToPid(app.processIdentifier)
        }
    }
    private static func fail(_ detail:String) -> ConversationRouter.RouteError { .init(detail:detail) }
    private static func focused(_ node:AXUIElement) -> Bool { attr(node,kAXFocusedAttribute) as? Bool == true }
    private static func pause() async throws { try await Task.sleep(nanoseconds:120_000_000) }

    private static func transcript(_ file:URL,id:String) -> URL? {
        guard let data = try? PrivateInput.read(file,limit:8 * 1024 * 1024), let row = try? JSONSerialization.jsonObject(with:data) as? [String:Any],
              row["sessionId"] as? String == id, let cli = row["cliSessionId"] as? String, UUID(uuidString:cli) != nil else { return nil }
        let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects")
        let dirs = (try? FileManager.default.contentsOfDirectory(at:root,includingPropertiesForKeys:nil)) ?? []
        return dirs.lazy.compactMap { PrivateInput.containedFile($0.appendingPathComponent(cli + ".jsonl"),in:root,type:"jsonl") }.first
    }

    // Electron exposes one AX line per nonempty paragraph of its contenteditable.
    private static func editorLines(_ string:String) -> [Substring] {
        string.split(whereSeparator:{ $0.isNewline })
    }

    private static func imageButtons(_ area:AXUIElement) -> [AXUIElement] {
        var buttons:[AXUIElement] = []
        _ = find(area) { node,role in
            if role == "AXButton" && text(node,kAXDescriptionAttribute).hasPrefix("Remove image.png") { buttons.append(node) }
            return false
        }
        return buttons
    }

    #if SWALLOW_UI_TESTS
    static func verifyFixtureReceipt(_ id:String) throws {
        let home = FileManager.default.homeDirectoryForCurrentUser
        guard let item = ClaudeStatus.read(home:home,forRouting:true).destinations.first(where:{ $0.id == id }),
              let meta = item.claudeRecord, let data = try? Data(contentsOf:meta),
              let row = try JSONSerialization.jsonObject(with:data) as? [String:Any],
              let dir = row["cwd"] as? String, dir.hasPrefix("/private/tmp/swallow-claude-delivery."),
              let file = transcript(meta,id:id) else { throw fail("Disposable fixture is missing.") }
        let message = "Swallow delivery check. Use no tools. Reply only with SWALLOW-DELIVERED followed by the color in the attached image."
        let bounds = CGRect(x:0,y:0,width:48,height:48)
        let cg = CGContext(data:nil,width:48,height:48,bitsPerComponent:8,bytesPerRow:192,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)!
        cg.setFillColor(red:1,green:0,blue:1,alpha:1); cg.fill(bounds)
        let target = PickTarget(pid:0,bundle:nil,app:"Swallow fixture",windowID:1,windowFrame:bounds,windowTitle:"Color swatch",frame:bounds,role:"image",element:nil,window:nil,protected:false)
        let attachment = SelectionAttachment(.init(target:target,fields:[],image:cg.makeImage()))
        let content = try Data(contentsOf:file)
        let expected = ConversationRouter.message(message,[attachment])
        guard ClaudeReceipt.accepted(content,text:expected,imageCount:1),
              !ClaudeReceipt.accepted(content,text:expected + "!",imageCount:1),
              !ClaudeReceipt.accepted(content,text:expected,imageCount:0) else { throw fail("Disposable receipt mismatch.") }
    }

    #endif
    static func send(_ destination:ConversationDestination,input:String,captures:[SelectionAttachment]) async throws {
        try ConversationRouter.validate(input,captures)
        let message = ConversationRouter.message(input,captures)
        var size = message.utf8.count
        guard size <= AttachmentLimits.messageBytes else { throw ConversationRouter.messageTooLarge }
        let images = try captures.compactMap(\.outgoingImage).map { image in
            let png = try AttachmentLimits.png(image)
            size += png.count
            guard size <= AttachmentLimits.messageBytes else { throw ConversationRouter.messageTooLarge }
            return png
        }
        try Task.checkCancellation()
        let id = destination.id
        guard AXIsProcessTrusted(), let meta = destination.chat.claudeRecord,
              let file = transcript(meta,id:id), let history = try? PrivateInput.openRegularFile(file) else {
            throw fail("Swallow couldn’t verify this local Claude session or its Accessibility access.")
        }
        defer { try? history.close() }
        _ = try history.seekToEnd()
        guard let url = destination.chat.agent.url, let appURL = TrustedProviders.app(destination.chat.agent.bundle) else {
            throw fail("Claude Desktop is unavailable.")
        }
        let app = try await NSWorkspace.shared.open([url],withApplicationAt:appURL,configuration:.init())
        guard TrustedProviders.running(app,id:destination.chat.agent.bundle) else {
            throw fail("Couldn’t verify the running Claude app. Nothing was pasted.")
        }
        var editor:AXUIElement?
        for _ in 0..<45 {
            if let target = page(app,id), let match = prompt(target) { editor = match; break }
            try await pause()
        }
        guard let editor else { throw fail("Claude didn’t open the selected conversation. Your message is still here.") }
        guard let area = page(app,id) else { throw fail("Claude changed conversations.") }
        let staged = editorLines(text(editor,kAXValueAttribute))
        let stagedImages = imageButtons(area).count
        guard staged.isEmpty, stagedImages == 0 else {
            throw fail("Claude already has a draft in this chat. Send or clear it in Claude first.")
        }
        _ = AXUIElementSetAttributeValue(editor,kAXFocusedAttribute as CFString,kCFBooleanTrue)
        guard focused(editor) else { throw fail("Claude’s message field couldn’t receive focus.") }
        func ensureTarget() throws {
            try Task.checkCancellation()
            guard app.isActive, focused(editor), let current = page(app,id),
                  let currentEditor = prompt(current), CFEqual(currentEditor,editor) else {
                throw fail("Claude’s active conversation changed. Check its draft before trying again.")
            }
        }
        let board = NSPasteboard.general
        let initialChange = board.changeCount
        var saved = [NSPasteboardItem]()
        var savedBytes = 0
        for item in board.pasteboardItems ?? [] {
            let copy = NSPasteboardItem()
            for type in item.types {
                guard let data = item.data(forType:type),
                      data.count <= AttachmentLimits.messageBytes - savedBytes,
                      copy.setData(data,forType:type) else {
                    throw fail("Swallow couldn’t safely preserve the clipboard. Use the Claude composer directly.")
                }
                savedBytes += data.count
            }
            saved.append(copy)
        }
        var owned:Int?
        func ensureClipboard() throws {
            guard board.changeCount == (owned ?? initialChange) else {
                throw fail("The clipboard changed during delivery. Check the draft in Claude before retrying.")
            }
        }
        func restoreClipboard() {
            if let owned, owned == board.changeCount {
                board.clearContents()
                if !saved.isEmpty { board.writeObjects(saved) }
            }
            owned = nil
        }
        defer { restoreClipboard() }
        func paste(_ setValue:() -> Bool) throws {
            try ensureTarget()
            try ensureClipboard()
            owned = board.clearContents()
            guard setValue() else { throw fail("Couldn’t stage the attachment on the clipboard.") }
            owned = board.changeCount
            try key(9,command:true,to:app)
        }
        for (index,png) in images.enumerated() {
            try paste { board.setData(png,forType:.png) }
            for _ in 0..<32 {
                try ensureClipboard()
                guard let area = page(app,id) else { throw fail("Claude changed conversations.") }
                if imageButtons(area).count == index+1 { break }
                try await pause()
            }
            try ensureTarget()
            try ensureClipboard()
            guard let area = page(app,id), imageButtons(area).count == index+1 else {
                throw fail("Claude hasn’t confirmed the attachment. Check its draft before trying again.")
            }
        }
        try paste { board.setString(message,forType:.string) }
        let expected = editorLines(message)
        for _ in 0..<32 {
            try ensureClipboard()
            if editorLines(text(editor,kAXValueAttribute)) == expected { break }
            try await pause()
        }
        guard editorLines(text(editor,kAXValueAttribute)) == expected else {
            throw fail("Couldn’t verify the draft in Claude. Check the conversation before sending.")
        }
        try ensureTarget()
        try ensureClipboard()
        restoreClipboard()
        try ensureTarget()
        guard editorLines(text(editor,kAXValueAttribute)) == expected,
              let current = page(app,id), imageButtons(current).count == images.count,
              let sendButton = find(current,{ node,role in role == "AXButton" && text(node,kAXDescriptionAttribute) == "Send" }),
              AXUIElementPerformAction(sendButton,kAXPressAction as CFString) == .success else {
            throw fail("Claude couldn’t send this draft. Check the message and attachments in Claude.")
        }
        var receipt = ClaudeReceipt()
        for _ in 0..<100 {
            try await pause()
            if let data = try history.read(upToCount:2_000_000), !data.isEmpty {
                if receipt.accept(data,text:message,imageCount:images.count) { return }
                if receipt.exceededLimit { break }
            }
        }
        throw fail("Claude hasn’t confirmed this message. Check the conversation before retrying.")
    }
}
