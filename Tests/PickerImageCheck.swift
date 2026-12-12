import AppKit
import ScreenCaptureKit

@main struct PickerImageCheck {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let window = NSWindow(contentRect:NSRect(x:160,y:170,width:280,height:160),styleMask:[.titled],backing:.buffered,defer:false)
        window.backgroundColor = .white
        let box = NSView(frame:NSRect(x:25,y:110,width:52,height:26))
        box.wantsLayer = true
        box.layer?.backgroundColor = NSColor.magenta.cgColor
        window.contentView?.addSubview(box)
        window.orderFrontRegardless()
        Task { @MainActor in
            do {
                try await Task.sleep(nanoseconds:350_000_000)
                let content = try await SCShareableContent.currentProcess
                guard let source = content.windows.first(where:{ Int($0.windowID) == window.windowNumber }) else {
                    print("Fixture window missing"); exit(2)
                }
                let rect = window.convertToScreen(box.convert(box.bounds,to:nil))
                let selection = CGRect(x:rect.minX,y:CGDisplayBounds(CGMainDisplayID()).height-rect.maxY,width:rect.width,height:rect.height)
                guard let crop = try await ScreenInspector.capture(window:source,selection:selection) else { exit(3) }
                let target = PickTarget(pid:getpid(),bundle:nil,app:"Fixture",windowID:source.windowID,
                                        windowFrame:source.frame,windowTitle:"Image fixture",frame:selection,
                                        role:"swatch",element:nil,window:nil,protected:false)
                let capture = ScreenContext(target:target,fields:[("Label","Color sample")],image:crop)
                let message = SelectionMessage(text:"Which color is this?",attachments:[SelectionAttachment(capture)])
                guard let attached = message.attachments[0].image, message.attachments[0].fields.first?.1 == "Color sample" else { exit(6) }
                let image = NSBitmapImageRep(cgImage:attached)
                let color = image.colorAt(x:crop.width/2,y:crop.height/2)?.usingColorSpace(.sRGB)
                guard let color, color.redComponent > 0.8, color.blueComponent > 0.8, min(color.redComponent,color.blueComponent)-color.greenComponent > 0.5,
                      abs(Double(crop.width)-rect.width * window.backingScaleFactor) <= 1,
                      abs(Double(crop.height)-rect.height * window.backingScaleFactor) <= 1 else { print("Pixel mismatch",String(describing:color)); exit(4) }
                print("Verified pixels in the local message attachment from an off-center control:",crop.width,"×",crop.height,"magenta pixels.")
                app.terminate(nil)
            } catch { print("Screenshot fixture failed:",error.localizedDescription); exit(5) }
        }
        app.run()
    }
}
