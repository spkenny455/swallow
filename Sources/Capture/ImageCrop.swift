import CoreGraphics

enum ImageCrop {
    static func crop(_ image:CGImage, selection:CGRect, window:CGRect) -> CGImage? {
        let rect = selection.intersection(window)
        guard !rect.isEmpty, !rect.isInfinite, !window.isInfinite, window.width > 0, window.height > 0 else { return nil }
        let sx = CGFloat(image.width)/window.width, sy = CGFloat(image.height)/window.height
        return image.cropping(to:CGRect(x:(rect.minX-window.minX)*sx,y:(rect.minY-window.minY)*sy,width:rect.width*sx,height:rect.height*sy).integral)
    }
}
