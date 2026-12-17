import AppKit
@main @MainActor struct Privacy {
 static func main() throws {
 func inspect(_ depth: Int, protected: Int? = nil, cycle: Bool = false) -> (Int?, Bool) {
     ScreenInspector.inspect(0, secure: { $0 == protected }, isWindow: { $0 == depth },
                             parent: { cycle ? 0 : ($0 == 90 ? nil : $0 + 1) })
 }
 precondition(inspect(0) == (0, false))
 precondition(inspect(24) == (24, false))
 precondition(inspect(60) == (60, false))
 for index in [0, 23, 24, 45, 60] {
     precondition(inspect(60, protected: index) == (nil, true))
 }
 precondition(inspect(100) == (nil, false))
 precondition(inspect(60, cycle: true) == (nil, false))
 print("PASS Tear Off direct, deep, protected, incomplete and cyclic paths")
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
