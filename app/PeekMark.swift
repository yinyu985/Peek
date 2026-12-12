import AppKit

// Original Pe monogram. The e's upper counter forms an eyelid around its pupil.
enum PeekMark {
    static func draw(in rect: NSRect, ink: NSColor, pupil: NSColor) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        let scale = min(rect.width / 760,rect.height / 570)
        let transform = AffineTransform(translationByX:rect.midX-520*scale,byY:rect.midY-500*scale)
        var scaled = transform; scaled.scale(scale); (scaled as NSAffineTransform).concat()
        ink.setStroke()
        let p = NSBezierPath()
        p.move(to:NSPoint(x:205,y:265)); p.line(to:NSPoint(x:205,y:735)); p.line(to:NSPoint(x:350,y:735))
        p.curve(to:NSPoint(x:350,y:480),controlPoint1:NSPoint(x:540,y:735),controlPoint2:NSPoint(x:540,y:480))
        p.line(to:NSPoint(x:205,y:480)); p.lineWidth = 78; p.lineCapStyle = .round; p.lineJoinStyle = .round; p.stroke()
        let e = NSBezierPath()
        e.move(to:NSPoint(x:827,y:353))
        e.curve(to:NSPoint(x:558,y:466),controlPoint1:NSPoint(x:704,y:255),controlPoint2:NSPoint(x:558,y:326))
        e.curve(to:NSPoint(x:850,y:466),controlPoint1:NSPoint(x:558,y:650),controlPoint2:NSPoint(x:839,y:650))
        e.line(to:NSPoint(x:561,y:466)); e.lineWidth = 64; e.lineCapStyle = .round; e.lineJoinStyle = .round; e.stroke()
        pupil.setFill(); NSBezierPath(ovalIn:NSRect(x:687,y:500,width:52,height:52)).fill()
    }
    // Bundle lookup plus a repo-relative fallback: test binaries run unbundled,
    // so Bundle.main has no Resources and previously fell through to a different
    // drawing. Both paths must resolve to the SAME shipped PNG.
    private static func resourceURL(_ name: String,_ ext: String) -> URL? {
        if let url = Bundle.main.url(forResource:name,withExtension:ext) { return url }
        var dir = URL(fileURLWithPath:CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent()
        for _ in 0..<6 {
            let candidate = dir.appendingPathComponent("Resources/\(name).\(ext)")
            if FileManager.default.fileExists(atPath:candidate.path) { return candidate }
            dir = dir.deletingLastPathComponent()
        }
        return nil
    }
    // The sidebar uses two inks on a transparent background. Only the menu bar uses a template.
    static func sidebarImage(size: NSSize,ink: NSColor,accent: NSColor) -> NSImage {
        let result = NSImage(size:size)
        result.accessibilityDescription = "Peek"
        if let mark = sidebarMark(ink:ink,accent:accent) {
            // Render the source independently at each backing scale. This keeps
            // AppKit from reducing an 800px mask directly into a small layer.
            for scale in [1,2] {
                let width = Int(size.width)*scale, height = Int(size.height)*scale
                guard let context = bitmap(width:width,height:height) else { continue }
                let fit = min(CGFloat(width)/CGFloat(mark.width),CGFloat(height)/CGFloat(mark.height))
                let w = CGFloat(mark.width)*fit, h = CGFloat(mark.height)*fit
                context.interpolationQuality = .high
                context.draw(mark,in:CGRect(x:(CGFloat(width)-w)/2,y:(CGFloat(height)-h)/2,width:w,height:h))
                guard let image = context.makeImage() else { continue }
                let rep = NSBitmapImageRep(cgImage:image)
                rep.size = size
                result.addRepresentation(rep)
            }
        }
        if !result.representations.isEmpty { return result }
        return NSImage(size:size,flipped:false) { rect in
            draw(in:rect,ink:ink,pupil:accent)
            return true
        }
    }
    private static func bitmap(width: Int,height: Int) -> CGContext? {
        CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:width*4,
                  space:CGColorSpace(name:CGColorSpace.sRGB)!,
                  bitmapInfo:CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue)
    }
    private static func sidebarMark(ink: NSColor,accent: NSColor) -> CGImage? {
        guard let url = resourceURL("AppIcon-1024","png"),let source = NSImage(contentsOf:url),
              let image = source.cgImage(forProposedRect:nil,context:nil,hints:nil),
              let crop = image.cropping(to:CGRect(x:128,y:192,width:800,height:640)),
              let context = bitmap(width:crop.width,height:crop.height),let data = context.data else { return nil }
        context.draw(crop,in:CGRect(x:0,y:0,width:crop.width,height:crop.height))

        // In the source, the letters are dark (G ≈ 48), the green strokes
        // have G − R ≈ 102, and the plate is nearly white. Recover fractional
        // coverage for both inks before scaling, without the plate's pale fringe.
        let pixels = data.assumingMemoryBound(to:SIMD4<UInt8>.self)
        let light = SIMD4<Double>(ink.redComponent,ink.greenComponent,ink.blueComponent,1)
        let green = SIMD4<Double>(accent.redComponent,accent.greenComponent,accent.blueComponent,1)
        for i in 0..<(crop.width*crop.height) {
            let r = Double(pixels[i].x),g = Double(pixels[i].y)
            let stroke = min(1,max(0,(g-r-18)/80))
            let letter = min(1-stroke,max(0,(205-g)/150))
            let rgba = (letter*light + stroke*green)*255
            pixels[i] = SIMD4<UInt8>(rgba.rounded(.toNearestOrEven))
        }
        return context.makeImage()
    }
    static func image(size: NSSize = NSSize(width:22,height:22),template: Bool = true) -> NSImage {
        if let url = resourceURL("MenuBarIcon-64","png"),let image = NSImage(contentsOf:url) {
            image.size = size
            image.isTemplate = template
            image.accessibilityDescription = "Peek"
            return image
        }
        let image = NSImage(size:size,flipped:false) { rect in
            draw(in:rect.insetBy(dx:1,dy:1),ink:template ? .black:.labelColor,pupil:template ? .black:.labelColor); return true
        }
        image.isTemplate = template; image.accessibilityDescription = "Peek"; return image
    }
}
