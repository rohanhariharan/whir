// Turns the splotches into pixels, and cuts the bright ones to the jet. draw.py runs it.
import AppKit
let assets = URL(fileURLWithPath: CommandLine.arguments[1])
func picture(_ name: String) -> NSImage { NSImage(contentsOf: assets.appendingPathComponent(name + ".svg"))! }
func write(_ name: String, _ draw: (NSRect) -> Void) {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    draw(NSRect(x: 0, y: 0, width: 1024, height: 1024))
    NSGraphicsContext.current?.flushGraphics()
    try! rep.representation(using: .png, properties: [:])!.write(to: assets.appendingPathComponent(name + ".png"))
}
write("sky") { picture("sky").draw(in: $0) }
// The bright splotches, kept only where the jet is.
write("color") { picture("lit").draw(in: $0); picture("white").draw(in: $0, from: .zero, operation: .destinationIn, fraction: 1) }
for extra in ["sky.svg", "lit.svg"] { try? FileManager.default.removeItem(at: assets.appendingPathComponent(extra)) }
