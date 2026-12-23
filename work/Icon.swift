import AppKit
let dest = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at:dest,withIntermediateDirectories:true)
for points in [16,32,128,256,512] {
 for scale in 1...2 {
    let size = points * scale
    let bmp = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:size,pixelsHigh:size,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep:bmp)
    let ctx = NSGraphicsContext.current!.cgContext
    ctx.scaleBy(x:CGFloat(size)/1024,y:CGFloat(size)/1024)
    let square = NSBezierPath(roundedRect:NSRect(x:101,y:101,width:822,height:822),xRadius:186,yRadius:186)
    ctx.saveGState()
    ctx.setShadow(offset:CGSize(width:0,height:-16),blur:27,color:NSColor.black.withAlphaComponent(0.27).cgColor)
    NSColor.blue.setFill(); square.fill()
    ctx.restoreGState()
    square.addClip()
    NSGradient(colors:[NSColor(srgbRed:0.08,green:0.16,blue:0.63,alpha:1),NSColor(srgbRed:0.12,green:0.34,blue:0.93,alpha:1),NSColor(srgbRed:0.29,green:0.69,blue:1,alpha:1)])!.draw(in:square,angle:64)
    NSColor.white.withAlphaComponent(0.25).setStroke();square.lineWidth = 9;square.stroke()
    for (index,height) in [154.0,281,419].enumerated() {
        let rect = NSRect(x:288+CGFloat(index)*177,y:292,width:110,height:height)
        NSColor.white.withAlphaComponent(0.7+Double(index)*0.15).setFill()
        NSBezierPath(roundedRect:rect,xRadius:55,yRadius:55).fill()
    }
    let path = NSBezierPath()
    path.move(to:NSPoint(x:222,y:482))
    path.curve(to:NSPoint(x:579,y:741),controlPoint1:NSPoint(x:353,y:518),controlPoint2:NSPoint(x:510,y:640))
    path.lineCapStyle = .round
    path.lineWidth = 44
    NSColor(srgbRed:0.43,green:1,blue:0.94,alpha:1).setStroke();path.stroke()
    NSColor(srgbRed:0.61,green:1,blue:0.94,alpha:1).setFill()
    NSBezierPath(ovalIn:NSRect(x:529,y:692,width:100,height:100)).fill()
    NSGraphicsContext.restoreGraphicsState()
    let name = "icon_\(points)x\(points)" + (scale == 2 ? "@2x":"") + ".png"
    try bmp.representation(using:.png,properties:[:])!.write(to:dest.appendingPathComponent(name))
 }
}
