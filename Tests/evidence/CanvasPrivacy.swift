import AppKit
@main @MainActor struct Privacy {
 static func main() throws {
 NSApplication.shared.setActivationPolicy(.prohibited)
 let url=URL(fileURLWithPath:FileManager.default.currentDirectoryPath+"/build/isolated-sheet/Canvas.plist")
 let s=try CanvasSession(store:CanvasStore(url:url))
 let v=CanvasView(s)
 let note=CanvasItem(kind:.note,frame:CGRect(x:20,y:20,width:200,height:40),text:"Public")
 let secret=CanvasItem(kind:.note,frame:CGRect(x:40,y:20,width:190,height:40),text:"PRIVATE")
 s.changeItems{$0=[note]};s.selection=[note.id]
 let a=v.attachment()!
 s.changeItems{$0.append(secret)};s.selection=[note.id]
 let b=v.attachment()!
 precondition(a.fileText=="Public" && b.fileText=="Public")
 precondition((a.image!.dataProvider!.data! as Data)==(b.image!.dataProvider!.data! as Data))
 s.selection=[];precondition(v.attachment()==nil)
 s.selection=[secret.id];precondition(v.attachment()!.fileText=="PRIVATE")
 print("PASS text, pixels, empty selection, alternate selection")
 }
}
