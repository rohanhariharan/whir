import Accelerate
import Foundation
import GhosttyVt
import ImageIO
import Metal

/// The pixels of an image a program sent, until they are on the GPU. Frames
/// hold on to these, and the last one to let go frees it.
final class Picture {
    let width: Int
    let height: Int
    private var pixels: [UInt8]
    private var texture: MTLTexture?

    /// Four bytes a pixel, with the colour already multiplied by the alpha.
    init(width: Int, height: Int, pixels: [UInt8]) {
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    /// Copied over the first time it is drawn.
    func texture(on device: MTLDevice, using command: MTLCommandBuffer) -> MTLTexture? {
        if let texture { return texture }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: true
        )
        descriptor.usage = .shaderRead
        guard let made = device.makeTexture(descriptor: descriptor) else { return nil }
        made.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: pixels, bytesPerRow: width * 4)
        // Smaller copies, so a photo shown at a fraction of its size isn't rough.
        if made.mipmapLevelCount > 1, let blit = command.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: made)
            blit.endEncoding()
        }
        pixels = []
        texture = made
        return made
    }
}

/// One image on screen, in pixels from the top left of the grid. It may start
/// above the grid or run past its edges.
struct GridImage {
    /// In the order they are drawn.
    enum Layer: UInt32 {
        case belowBackground, belowText, aboveText
    }

    var picture: Picture
    var layer: Layer
    var z: Int32
    var column: Int
    var row: Int
    var offset: SIMD2<Float>
    var size: SIMD2<Float>
    /// The part of the picture to show: two corners, from 0 to 1.
    var source: SIMD4<Float>
}

extension GhosttyVT {
    /// For each of a terminal's two screens. A full 5K screenshot takes 59 MB.
    static var imageLimit: UInt64 = 128 << 20

    /// What a cell that stands in for a piece of an image holds.
    static let placeholder: UInt32 = 0x10EEEE

    /// The library leaves PNG to its host. For the whole process, and before
    /// the first terminal.
    static let decodesPNG: Void = {
        ghostty_sys_set(GHOSTTY_SYS_OPT_DECODE_PNG, unsafeBitCast(decodePNG, to: UnsafeRawPointer.self))
    }()

    /// Programs may only send images in their output. The other ways have the
    /// terminal open a file they name, which a program on another machine could
    /// use to find out about this one. They ask first, and send it instead.
    func allowImages() {
        ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_KITTY_IMAGE_STORAGE_LIMIT, &Self.imageLimit)
    }

    /// Move animations along. The seconds until the next frame is due, if any
    /// are playing.
    func advanceAnimations() -> Double? {
        guard let graphics else { return nil }
        let now = UInt64(ProcessInfo.processInfo.systemUptime * 1000)
        var next: UInt64 = 0
        guard ghostty_kitty_graphics_animation_tick(graphics, now, &next) == GHOSTTY_SUCCESS else { return nil }
        return Double(max(next, now + 8) - now) / 1000
    }

    /// The images on screen, in drawing order. `known` are the pictures already
    /// read, by the generation of their pixels.
    func images(
        in state: GhosttyRenderState, iterator: GhosttyRenderStateImageIterator, known: inout [UInt64: Picture]
    ) -> [GridImage] {
        var iterator: GhosttyRenderStateImageIterator? = iterator
        guard let graphics,
              ghostty_render_state_get(state, GHOSTTY_RENDER_STATE_DATA_IMAGE_ITERATOR, &iterator) == GHOSTTY_SUCCESS
        else { known = [:]; return [] }

        var images: [GridImage] = []
        var used: [UInt64: Picture] = [:]
        while ghostty_render_state_image_iterator_next(iterator) {
            func read<T>(_ kind: GhosttyRenderStateImageData, _ value: T) -> T {
                var value = value
                _ = ghostty_render_state_image_get(iterator, kind, &value)
                return value
            }
            func number(_ kind: GhosttyRenderStateImageData) -> Float { Float(read(kind, UInt32(0))) }

            guard read(GHOSTTY_RENDER_STATE_IMAGE_DATA_PROTOCOL, GHOSTTY_IMAGE_PROTOCOL_MAX_VALUE) == GHOSTTY_IMAGE_PROTOCOL_KITTY,
                  let layer = GridImage.Layer(rawValue: UInt32(read(GHOSTTY_RENDER_STATE_IMAGE_DATA_LAYER, GHOSTTY_IMAGE_LAYER_ABOVE_TEXT).rawValue))
            else { continue }
            let generation = read(GHOSTTY_RENDER_STATE_IMAGE_DATA_IMAGE_GENERATION, UInt64(0))
            guard let picture = used[generation] ?? known[generation]
                ?? Self.picture(read(GHOSTTY_RENDER_STATE_IMAGE_DATA_IMAGE_ID, UInt32(0)), in: graphics)
            else { continue }
            used[generation] = picture

            let x = number(GHOSTTY_RENDER_STATE_IMAGE_DATA_SOURCE_X), y = number(GHOSTTY_RENDER_STATE_IMAGE_DATA_SOURCE_Y)
            let across = number(GHOSTTY_RENDER_STATE_IMAGE_DATA_SOURCE_WIDTH), down = number(GHOSTTY_RENDER_STATE_IMAGE_DATA_SOURCE_HEIGHT)
            let whole = SIMD2(Float(picture.width), Float(picture.height))
            images.append(GridImage(
                picture: picture, layer: layer,
                z: read(GHOSTTY_RENDER_STATE_IMAGE_DATA_Z, Int32(0)),
                column: Int(read(GHOSTTY_RENDER_STATE_IMAGE_DATA_VIEWPORT_COL, Int32(0))),
                row: Int(read(GHOSTTY_RENDER_STATE_IMAGE_DATA_VIEWPORT_ROW, Int32(0))),
                offset: SIMD2(number(GHOSTTY_RENDER_STATE_IMAGE_DATA_CELL_OFFSET_X), number(GHOSTTY_RENDER_STATE_IMAGE_DATA_CELL_OFFSET_Y)),
                size: SIMD2(number(GHOSTTY_RENDER_STATE_IMAGE_DATA_PIXEL_WIDTH), number(GHOSTTY_RENDER_STATE_IMAGE_DATA_PIXEL_HEIGHT)),
                source: SIMD4(x / whole.x, y / whole.y, (x + across) / whole.x, (y + down) / whole.y)
            ))
        }
        known = used
        // Sorting may swap equals, so those keep the order they came in.
        return images.enumerated().sorted {
            ($0.element.layer.rawValue, $0.element.z, $0.offset) < ($1.element.layer.rawValue, $1.element.z, $1.offset)
        }.map(\.element)
    }

    private var graphics: GhosttyKittyGraphics? {
        var graphics: GhosttyKittyGraphics?
        guard let terminal, ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_KITTY_GRAPHICS, &graphics) == GHOSTTY_SUCCESS
        else { return nil }
        return graphics
    }

    private static func picture(_ id: UInt32, in graphics: GhosttyKittyGraphics) -> Picture? {
        guard let image = ghostty_kitty_graphics_image(graphics, id) else { return nil }
        var wide: UInt32 = 0, high: UInt32 = 0
        var format = GHOSTTY_KITTY_IMAGE_FORMAT_MAX_VALUE
        var data = GhosttyString()
        guard ghostty_kitty_graphics_image_get(image, GHOSTTY_KITTY_GRAPHICS_IMAGE_DATA_WIDTH, &wide) == GHOSTTY_SUCCESS,
              ghostty_kitty_graphics_image_get(image, GHOSTTY_KITTY_GRAPHICS_IMAGE_DATA_HEIGHT, &high) == GHOSTTY_SUCCESS,
              ghostty_kitty_graphics_image_get(image, GHOSTTY_KITTY_GRAPHICS_IMAGE_DATA_FORMAT, &format) == GHOSTTY_SUCCESS,
              ghostty_kitty_graphics_image_get(image, GHOSTTY_KITTY_GRAPHICS_IMAGE_DATA_PIXELS, &data) == GHOSTTY_SUCCESS,
              let bytes = data.ptr
        else { return nil }
        // Metal makes nothing larger than this.
        guard 1...16384 ~= wide, 1...16384 ~= high else { return nil }

        let width = Int(wide), height = Int(high), count = width * height
        let size: Int
        switch format {
        case GHOSTTY_KITTY_IMAGE_FORMAT_RGBA: size = 4
        case GHOSTTY_KITTY_IMAGE_FORMAT_RGB: size = 3
        case GHOSTTY_KITTY_IMAGE_FORMAT_GRAY_ALPHA: size = 2
        case GHOSTTY_KITTY_IMAGE_FORMAT_GRAY: size = 1
        default: return nil
        }
        guard data.len >= count * size else { return nil }

        let pixels = [UInt8](unsafeUninitializedCapacity: count * 4) { out, filled in
            func buffer(_ data: UnsafeMutableRawPointer?, _ size: Int) -> vImage_Buffer {
                vImage_Buffer(data: data, height: UInt(height), width: UInt(width), rowBytes: width * size)
            }
            var from = buffer(UnsafeMutableRawPointer(mutating: bytes), size), to = buffer(out.baseAddress, 4)
            switch size {
            case 4: vImagePremultiplyData_RGBA8888(&from, &to, 0)
            case 3: vImageConvert_RGB888toRGBA8888(&from, nil, 255, &to, false, 0)
            default:
                for index in 0..<count {
                    let alpha = size == 2 ? Int(bytes[index * 2 + 1]) : 255
                    let gray = UInt8((Int(bytes[index * size]) * alpha + 127) / 255)
                    out[index * 4] = gray
                    out[index * 4 + 1] = gray
                    out[index * 4 + 2] = gray
                    out[index * 4 + 3] = UInt8(alpha)
                }
            }
            filled = count * 4
        }
        return Picture(width: width, height: height, pixels: pixels)
    }
}

private let decodePNG: @convention(c) (
    UnsafeMutableRawPointer?, UnsafePointer<GhosttyAllocator>?, UnsafePointer<UInt8>?, Int, UnsafeMutablePointer<GhosttySysImage>?
) -> Bool = { _, allocator, bytes, length, out in
    guard let bytes, let out else { return false }
    // ImageIO reads many kinds of file. A program gets the one it asked for.
    guard let source = CGImageSourceCreateWithData(Data(bytes: bytes, count: length) as CFData, nil),
          CGImageSourceGetType(source) as String? == "public.png",
          let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary),
          1...10_000 ~= image.width, 1...10_000 ~= image.height,
          let space = CGColorSpace(name: CGColorSpace.sRGB)
    else { return false }

    let size = image.width * image.height * 4
    guard let pixels = ghostty_alloc(allocator, size) else { return false }
    memset(pixels, 0, size)
    guard let context = CGContext(
        data: pixels, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        ghostty_free(allocator, pixels, size)
        return false
    }
    context.setBlendMode(.copy)
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    context.flush()
    // The library wants colours as they were before the alpha.
    var whole = vImage_Buffer(data: pixels, height: UInt(image.height), width: UInt(image.width), rowBytes: image.width * 4)
    vImageUnpremultiplyData_RGBA8888(&whole, &whole, 0)

    out.pointee.width = UInt32(image.width)
    out.pointee.height = UInt32(image.height)
    out.pointee.data = pixels
    out.pointee.data_len = size
    return true
}
