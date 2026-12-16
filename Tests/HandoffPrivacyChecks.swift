import AppKit

@main @MainActor struct HandoffPrivacyChecks {
    static func main() throws {
        let root = URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
        let rect = CGRect(x:0,y:0,width:4,height:3)
        func target(protected:Bool) -> PickTarget {
            PickTarget(pid:0,bundle:nil,app:"App marker",windowID:1,windowFrame:rect,windowTitle:"Window marker",
                       frame:rect,role:"button",element:nil,window:nil,protected:protected)
        }
        let fields = [("Selected text","Public line"),("Value","Other lines"),("Page URL","https://example.invalid/?ref=query"),
                      ("Document","/tmp/private-document")]
        let bitmap = CGContext(data:nil,width:4,height:3,bitsPerComponent:8,bytesPerRow:16,space:CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)!.makeImage()!
        let selected = SelectionAttachment(.init(target:target(protected:false),fields:fields,image:bitmap))
        let copy = ConversationRouter.message("Explain", [selected])
        precondition(copy == "Explain\n\n— Captured selection —\nPublic line")
        var detailed = selected
        detailed.includeDetails = true
        precondition(selected.outgoingImage == nil && detailed.outgoingImage === bitmap)
        let enriched = ConversationRouter.message("Explain",[detailed])
        for marker in ["Public line","Other lines","Window marker","ref=query","private-document"] {
            precondition(enriched.contains(marker))
        }
        let protected = SelectionAttachment(.init(target:target(protected:true),fields:fields,image:bitmap,includeDetails:true))
        precondition(protected.image == nil && protected.fields.isEmpty && protected.windowTitle.isEmpty)
        precondition(ConversationRouter.message("Explain",[protected]) == "Explain")
        do {
            try ConversationRouter.validate("Explain",[protected])
            preconditionFailure("A protected attachment could be delivered")
        } catch {}
        let document = root.appendingPathComponent("document.txt")
        try "Original text\nFinal line".write(to:document,atomically:true,encoding:.utf8)
        let explicit = try SelectionAttachment(file:document)
        precondition(ConversationRouter.message("Explain",[explicit]) == "Explain\n\n— File: document.txt —\nOriginal text\nFinal line")
        let nested = root.appendingPathComponent("sessions",isDirectory:true)
        try FileManager.default.createDirectory(at:nested,withIntermediateDirectories:false)
        let real = nested.appendingPathComponent("real.jsonl")
        try Data("fixture".utf8).write(to:real)
        precondition(PrivateInput.containedFile(real,in:nested,type:"jsonl") != nil)
        let outside = root.appendingPathComponent("outside.jsonl")
        let link = nested.appendingPathComponent("linked.jsonl")
        try Data("outside marker".utf8).write(to:outside)
        try FileManager.default.createSymbolicLink(at:link,withDestinationURL:outside)
        precondition(PrivateInput.containedFile(link,in:nested,type:"jsonl") == nil)
        do {
            _ = try PrivateInput.read(document,limit:8)
            preconditionFailure("Reading an oversized input succeeded")
        } catch {}
        precondition(AttachmentLimits.validImageSize(width:8_000,height:4_000))
        precondition(!AttachmentLimits.validImageSize(width:8_001,height:4_000))
        precondition(!AttachmentLimits.validImageSize(width:Int.max,height:Int.max))
        let export = SelectionAttachment(canvas:bitmap,notes:"Keep Canvas notes")
        precondition(ConversationRouter.message("Explain",[export]).hasSuffix("\nKeep Canvas notes") && export.image === bitmap)
        print("PASS outgoing selection, explicit extra context, protected rejection, file bounds, image bounds and retained Canvas content")
    }
}
