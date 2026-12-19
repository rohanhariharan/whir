// Takes the grey that Icon Composer puts behind a clear icon back out of it.
// What is lighter than the grey becomes white, what is darker becomes shadow,
// and the tile keeps a thin smoky frost of its own, or white would be lost on a
// light Dock.
import AppKit

let file = URL(fileURLWithPath: CommandLine.arguments[1])
let source = NSBitmapImageRep(data: try Data(contentsOf: file))!.cgImage!
let side = source.width, frost = 0.42, tone = 0.58
let context = CGContext(
    data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
)!
context.draw(source, in: CGRect(x: 0, y: 0, width: side, height: side))
let pixels = context.data!.bindMemory(to: UInt8.self, capacity: side * side * 4)
// Between the top edge and the first blade.
let grey = Double(pixels[(side / 8 * side + side / 2) * 4]) / 255
for index in 0..<side * side {
    let pixel = pixels + index * 4
    let tile = Double(pixel[3]) / 255
    guard tile > 0 else { continue }
    let light = Double(pixel[1]) / 255 / tile
    let white = max(0, (light - grey) / (1 - grey)), black = max(0, (grey - light) / grey)
    let top = max(white, black)
    let alpha = (top + frost * (1 - top)) * tile
    let value = (white + frost * tone * (1 - top)) * tile
    for channel in 0..<3 { pixel[channel] = UInt8((min(value, 1) * 255).rounded()) }
    pixel[3] = UInt8((min(alpha, 1) * 255).rounded())
}
let png = NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
try png.write(to: file)
