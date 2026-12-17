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
 let a=v.selectionImage()!
 s.changeItems{$0.append(secret)};s.selection=[note.id]
 let b=v.selectionImage()!
 precondition((a.dataProvider!.data! as Data)==(b.dataProvider!.data! as Data))
 s.selection=[];precondition(v.selectionImage()==nil)
 s.selection=[secret.id];precondition((v.selectionImage()!.dataProvider!.data! as Data) != (a.dataProvider!.data! as Data))
 print("PASS selection pixels, empty selection, alternate selection")
 }
}
