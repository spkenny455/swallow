import AppKit
@main struct Probe {
 static func main() throws {
 let root=URL(fileURLWithPath:FileManager.default.currentDirectoryPath)
 let target=PickTarget(pid:0,bundle:nil,app:"Fixture",windowID:1,windowFrame:.zero,windowTitle:"WINDOW_MARKER",frame:.zero,role:"text",element:nil,window:nil,protected:false)
 let fields=[("Selected text","PUBLIC_LINE"),("Value","OTHER_LINES"),("Page URL","https://example.invalid/?ref=QUERY_MARKER"),("Document","/tmp/DOCUMENT_MARKER")]
 let bitmap=CGContext(data:nil,width:2,height:2,bitsPerComponent:8,bytesPerRow:8,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)!.makeImage()!
 let selection=SelectionAttachment(ScreenContext(target:target,fields:fields,image:bitmap))
 let input="Explain this line"
 let text=ConversationRouter.message(input,[selection])
 precondition(text.contains("PUBLIC_LINE"))
 print("Extra fields included",["WINDOW_MARKER","OTHER_LINES","QUERY_MARKER","DOCUMENT_MARKER"].filter{text.contains($0)})
 let file=root.appendingPathComponent("build/fixture.txt")
 try "START\nEND_MARKER".write(to:file,atomically:true,encoding:.utf8)
 let attachment=try SelectionAttachment(file:file)
 precondition(ConversationRouter.message(input,[attachment]).contains("END_MARKER"))
 print("Full explicit file included")
 let dest=ConversationDestination(chat:AttentionItem(id:"11111111-2222-4333-8444-555555555555",name:"fixture",status:"",activity:0))
 let sink=root.appendingPathComponent("Tests/evidence/sink.py")
 for mode in ["ok","ok-details","wrong","decline","closed"] {
 print(mode);fflush(stdout);var accepted=false;var item=selection;item.includeDetails=(mode=="ok-details")
 do {try ConversationRouter.queue(dest,input:mode,captures:[item],executable:sink);accepted=true}
 catch {print("rejected",mode,error.localizedDescription)}
 precondition(accepted == (mode.hasPrefix("ok")))
 }
 let early=root.appendingPathComponent("Tests/evidence/closed/sink.py")
 do {
    try ConversationRouter.queue(dest,input:"closed",captures:[selection],executable:early)
    preconditionFailure("An interrupted initialization was accepted")
 } catch { print("PASS early pipe closure") }
 let extra=Data(#"{"type":"user","message":{"content":[{"type":"text","text":"ok"},{"type":"text","text":"extra"}]}}"#.utf8)
 print("Claude receipt accepted extra text:",ClaudeReceipt.accepted(extra,text:"ok",imageCount:0))
 let locked=PickTarget(pid:0,bundle:nil,app:"Fixture",windowID:1,windowFrame:.zero,windowTitle:"WINDOW_MARKER",frame:.zero,role:"text",element:nil,window:nil,protected:true)
 let protected=ScreenInspector.context(for:locked)
 precondition(protected.fields.isEmpty && protected.image==nil)
 print("Protected target empty; title in serialized payload:",ConversationRouter.message(input,[SelectionAttachment(protected)]).contains("WINDOW_MARKER"))
 }
}
