import AppKit
import SQLite3

// Use a disposable CODEX_HOME with a synthetic rollout. This exercises the
// installed Codex queue protocol without starting a turn or loading user chats.
@main struct ConversationRouteCheck {
    static func main() throws {
        guard let path = ProcessInfo.processInfo.environment["CODEX_HOME"],
              URL(fileURLWithPath:path).lastPathComponent.hasPrefix("swallow-router-test.") else { exit(2) }
        let root = URL(fileURLWithPath:path)
        let destinations = ConversationRouter.codex(at:root)
        guard destinations.count == 1, let dest = destinations.first, dest.matches("codex") else { exit(3) }
        let rect = CGRect(x:0,y:0,width:4,height:3)
        let target = PickTarget(pid:0,bundle:nil,app:"Fixture",windowID:1,windowFrame:rect,windowTitle:"Test window",frame:rect,role:"button",element:nil,window:nil,protected:false)
        let cg = CGContext(data:nil,width:4,height:3,bitsPerComponent:8,bytesPerRow:16,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)!
        cg.setFillColor(red:1,green:0,blue:1,alpha:1); cg.fill(rect)
        let capture = SelectionAttachment(.init(target:target,fields:[("Clicked text","Selected control")],image:cg.makeImage()))
        let second = SelectionAttachment(.init(target:target,fields:[("Clicked text","Second control")],image:cg.makeImage()))
        let file = root.appendingPathComponent("File from Downloads.txt")
        let contents = "Fixture body on two lines.\nA second line with Ω."
        try contents.write(to:file,atomically:true,encoding:.utf8)
        let selectedFile = try SelectionAttachment(file:file)
        let selections = [capture,second,selectedFile]
        let words = "  Keep these words.\n“Exactly.”  "
        try ConversationRouter.queue(dest,input:words,captures:selections)
        var db: OpaquePointer?, stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt); sqlite3_close(db) }
        guard sqlite3_open_v2(root.appendingPathComponent("queue_1.sqlite").path,&db,SQLITE_OPEN_READONLY,nil) == SQLITE_OK,
              sqlite3_prepare_v2(db,"SELECT thread_id,payload_json FROM queued_items",-1,&stmt,nil) == SQLITE_OK,
              sqlite3_step(stmt) == SQLITE_ROW, String(cString:sqlite3_column_text(stmt,0)) == dest.id else { exit(4) }
        let data = Data(String(cString:sqlite3_column_text(stmt,1)).utf8)
        let payload = try JSONSerialization.jsonObject(with:data) as? [String:Any]
        guard let envelope = payload?["UserInput"] as? [String:Any], let items = envelope["content"] as? [[String:Any]], items.count == 3,
              items[0]["text"] as? String == ConversationRouter.message(words,selections),
              (items[0]["text"] as? String)?.hasPrefix(words + "\n\n") == true,
              let text = items[0]["text"] as? String, text.contains("Selection 1"), text.contains("Second control"), text.contains("File from Downloads.txt"), text.contains(contents),
              items[2]["image_url"] as? String == items[1]["image_url"] as? String,
              let url = items[1]["image_url"] as? String, url.hasPrefix("data:image/png;base64,"),
              let png = Data(base64Encoded:String(url.dropFirst("data:image/png;base64,".count))),
              let image = NSBitmapImageRep(data:png), image.pixelsWide == 4, image.pixelsHigh == 3,
              let pixel = image.colorAt(x:1,y:1)?.usingColorSpace(.sRGB) else { print("Unexpected text or image format"); exit(5) }
        guard pixel.redComponent > 0.8, pixel.blueComponent > 0.8,
              min(pixel.blueComponent,pixel.redComponent)-pixel.greenComponent > 0.5 else {
            print("Unexpected fixture color:",pixel); exit(6)
        }
        guard sqlite3_step(stmt) == SQLITE_DONE else { print("Duplicate queue record"); exit(7) }
        print("Verified one queued message in the exact disposable thread, verbatim input, two captures with their selected text and decoded PNG pixels and the selected file contents. The picker excluded the internal review thread.")
    }
}
