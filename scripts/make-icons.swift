// Draws the app and extension icons: swift scripts/make-icons.swift <iconset folder> <extension icons folder>
// The mark is a play triangle turned to point down, above a tray: "play" becomes "download".
import AppKit

let graphiteTop = NSColor(srgbRed: 0.20, green: 0.20, blue: 0.23, alpha: 1)
let graphiteBottom = NSColor(srgbRed: 0.09, green: 0.09, blue: 0.11, alpha: 1)
let amber = NSColor(srgbRed: 1.00, green: 0.70, blue: 0.14, alpha: 1)

/// A triangle with rounded corners, pointing down.
func triangle(in box: CGRect, radius: CGFloat) -> CGPath {
    let corners = [
        CGPoint(x: box.minX, y: box.maxY), CGPoint(x: box.maxX, y: box.maxY), CGPoint(x: box.midX, y: box.minY),
    ]
    let path = CGMutablePath()
    path.move(to: CGPoint(x: box.midX, y: box.maxY))
    for index in 0..<3 {
        path.addArc(tangent1End: corners[(index + 1) % 3], tangent2End: corners[(index + 2) % 3], radius: radius)
    }
    path.closeSubpath()
    return path
}

/// - margin: empty border as a share of the size. macOS expects one, a toolbar button does not.
func draw(size: Int, margin: CGFloat, to file: URL) throws {
    let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    let context = NSGraphicsContext.current!.cgContext
    let side = CGFloat(size)
    let tile = CGRect(x: 0, y: 0, width: side, height: side).insetBy(dx: side * margin, dy: side * margin)
    let unit = tile.width

    let shape = NSBezierPath(roundedRect: tile, xRadius: unit * 0.225, yRadius: unit * 0.225)
    if margin > 0 {
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -side * 0.01), blur: side * 0.025,
                          color: NSColor.black.withAlphaComponent(0.35).cgColor)
        graphiteBottom.setFill()
        shape.fill()
        context.restoreGState()
    }
    NSGradient(starting: graphiteTop, ending: graphiteBottom)!.draw(in: shape, angle: -90)

    amber.setFill()
    let arrow = CGRect(x: tile.midX - unit * 0.26, y: tile.minY + unit * 0.37, width: unit * 0.52, height: unit * 0.43)
    context.addPath(triangle(in: arrow, radius: unit * 0.055))
    context.fillPath()
    let tray = CGRect(x: tile.midX - unit * 0.26, y: tile.minY + unit * 0.205, width: unit * 0.52, height: unit * 0.09)
    NSBezierPath(roundedRect: tray, xRadius: tray.height / 2, yRadius: tray.height / 2).fill()

    try bitmap.representation(using: .png, properties: [:])!.write(to: file)
}

let iconset = URL(filePath: CommandLine.arguments[1], directoryHint: .isDirectory)
let toolbar = URL(filePath: CommandLine.arguments[2], directoryHint: .isDirectory)
for folder in [iconset, toolbar] {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
}
for points in [16, 32, 128, 256, 512] {
    try draw(size: points, margin: 0.098, to: iconset.appending(path: "icon_\(points)x\(points).png"))
    try draw(size: points * 2, margin: 0.098, to: iconset.appending(path: "icon_\(points)x\(points)@2x.png"))
}
for size in [16, 32, 48, 128] {
    try draw(size: size, margin: 0, to: toolbar.appending(path: "\(size).png"))
}
