import AppKit
import CoreText
import Metal
import simd

/// A glyph atlas: every (character, weight) rasterised once into a single
/// channel texture, cell-sized, so a quad can map 1:1 to a terminal cell.
final class GlyphAtlas {
    static let size = 2048

    let texture: MTLTexture
    let whiteUV: SIMD4<Float>

    /// Pixels per terminal cell, without the one-pixel border around each slot.
    private let cellW: Int
    private let cellH: Int
    private let ascent: CGFloat
    private let descent: CGFloat
    private let regular: CTFont
    private let bold: CTFont
    private let shapes: CTFont
    let ligatures: Ligatures
    private let context: CGContext
    private let rowBytes: Int

    private var nextX = 0
    private var nextY = 0
    private var rowHeight = 0
    private var cache: [Key: SIMD4<Float>] = [:]

    /// Rasterised cells waiting to be copied into the texture. Uploading on the
    /// GPU timeline keeps a new glyph from landing in a texture a frame in
    /// flight is still sampling.
    private var pending: [(region: MTLRegion, offset: Int, bytesPerRow: Int)] = []
    private var staging = Data()

    private struct Key: Hashable {
        var scalar: UInt32
        var bold: Bool
        var italic: Bool
        var wide: Bool
        /// Set when the cell holds more than `scalar` alone.
        var cluster: String?
        /// Set when the cell shows its part of a ligature.
        var ligature: [Ligatures.Piece]?
    }

    init?(device: MTLDevice, font: NSFont, boldFont: NSFont, cellW: CGFloat, cellH: CGFloat, scale: CGFloat) {
        self.cellW = Int(ceil(cellW * scale))
        self.cellH = Int(ceil(cellH * scale))
        self.regular = font as CTFont
        self.bold = boldFont as CTFont
        self.shapes = Fonts.mono(size: font.pointSize) as CTFont
        self.ligatures = Ligatures(regular: font as CTFont, bold: boldFont as CTFont)
        self.ascent = CTFontGetAscent(font as CTFont)
        self.descent = CTFontGetDescent(font as CTFont)

        rowBytes = Self.size
        guard let context = CGContext(
            data: nil,
            width: Self.size,
            height: Self.size,
            bitsPerComponent: 8,
            bytesPerRow: rowBytes,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else { return nil }
        self.context = context
        // Font smoothing thickens strokes to suit old displays. Without it the
        // text keeps the weight the typeface was drawn at.
        context.setAllowsFontSmoothing(false)
        context.setShouldSmoothFonts(false)

        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r8Unorm,
            width: Self.size,
            height: Self.size,
            mipmapped: false
        )
        descriptor.usage = [.shaderRead]
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        self.texture = texture

        // A 4×4 block of white for solid quads: backgrounds, the cursor, rules.
        // It sits at the context's origin, which is the bottom-left of the
        // image, so its texture coordinate is near v = 1.
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        // Both corners are the block's centre: a range would blend with the empty
        // texels beside it and shade every background along one edge.
        let middle = 2 / Float(Self.size)
        whiteUV = SIMD4<Float>(middle, 1 - middle, middle, 1 - middle)
        // The block is at the context's origin, i.e. the last rows of memory.
        upload(x: 0, y: Self.size - 4, width: 4, height: 4)

        nextX = 8
        nextY = 0
        rowHeight = 8
    }

    /// Queue a region rather than writing the texture directly.
    private func upload(x: Int, y: Int, width: Int, height: Int) {
        guard let data = context.data else { return }
        // The context is full width; copy just these rows of the columns we
        // need so the staging buffer stays compact.
        let base = data.advanced(by: y * rowBytes + x)
        let copyRowBytes = rowBytes
        var local = Data(count: copyRowBytes * height)
        local.withUnsafeMutableBytes { raw in
            guard let target = raw.baseAddress else { return }
            for row in 0..<height {
                target.advanced(by: row * copyRowBytes)
                    .copyMemory(from: base.advanced(by: row * rowBytes), byteCount: copyRowBytes)
            }
        }
        let offset = staging.count
        staging.append(local)
        pending.append((
            MTLRegionMake2D(x, y, width, height),
            offset,
            copyRowBytes
        ))
    }

    /// Copy everything queued into the atlas, ordered before this frame's draw.
    func flush(using command: MTLCommandBuffer, device: MTLDevice) {
        guard !pending.isEmpty, !staging.isEmpty else { return }
        guard let buffer = device.makeBuffer(length: staging.count, options: .storageModeShared) else {
            pending.removeAll()
            staging.removeAll(keepingCapacity: true)
            return
        }
        staging.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                buffer.contents().copyMemory(from: base, byteCount: raw.count)
            }
        }
        guard let blit = command.makeBlitCommandEncoder() else { return }
        for item in pending {
            blit.copy(
                from: buffer,
                sourceOffset: item.offset,
                sourceBytesPerRow: item.bytesPerRow,
                sourceBytesPerImage: item.bytesPerRow * item.region.size.height,
                sourceSize: MTLSize(width: item.region.size.width,
                                    height: item.region.size.height,
                                    depth: 1),
                to: texture,
                destinationSlice: 0,
                destinationLevel: 0,
                destinationOrigin: MTLOrigin(x: item.region.origin.x,
                                             y: item.region.origin.y,
                                             z: 0)
            )
        }
        blit.endEncoding()
        pending.removeAll(keepingCapacity: true)
        staging.removeAll(keepingCapacity: true)
    }

    /// UV rect for a character, rasterising it on first sight. The slot is one
    /// pixel larger than the cell on each side so linear sampling never clips an
    /// edge.
    func uv(
        for scalar: Unicode.Scalar, bold: Bool, italic: Bool, wide: Bool, cluster: String? = nil,
        ligature: [Ligatures.Piece]? = nil
    ) -> SIMD4<Float> {
        let key = Key(
            scalar: ligature == nil ? scalar.value : 0, bold: bold, italic: italic, wide: wide,
            cluster: cluster, ligature: ligature
        )
        if let cached = cache[key] { return cached }

        let slotW = (wide ? cellW * 2 : cellW) + 2
        let slotH = cellH + 2

        if nextX + slotW > Self.size {
            nextX = 0
            nextY += rowHeight
            rowHeight = 0
        }
        if nextY + slotH > Self.size {
            // Full: start over rather than grow. Rare, and cheap to recover.
            nextX = 8
            nextY = 0
            rowHeight = 0
            cache.removeAll(keepingCapacity: true)
        }

        let x = nextX
        let y = nextY
        let slot = CGRect(x: x, y: Self.size - y - slotH, width: slotW, height: slotH)

        context.saveGState()
        context.clip(to: slot)
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(slot)
        context.setFillColor(gray: 1, alpha: 1)
        // From here the origin is the cell's bottom-left corner.
        context.translateBy(x: slot.minX + 1, y: slot.minY + 1)
        // Drawing a line of text leaves the pen at its end, and saving the state
        // doesn't cover the pen: the next glyph would land outside its slot.
        context.textMatrix = .identity
        context.textPosition = .zero
        let font = bold ? self.bold : regular
        if let ligature { draw(ligature, font: font, italic: italic) }
        else if let cluster { draw(cluster, font: font, italic: italic, width: CGFloat(slotW - 2)) }
        else { draw(scalar, font: font, italic: italic, width: CGFloat(slotW - 2)) }
        context.restoreGState()
        upload(x: x, y: y, width: slotW, height: slotH)

        let rect = SIMD4<Float>(
            Float(x) / Float(Self.size),
            Float(y) / Float(Self.size),
            Float(x + slotW) / Float(Self.size),
            Float(y + slotH) / Float(Self.size)
        )
        cache[key] = rect
        nextX += slotW
        rowHeight = max(rowHeight, slotH)
        return rect
    }

    /// A letter with its accents, or any other text that only makes sense drawn
    /// together. Core Text knows how to place the parts.
    private func draw(_ cluster: String, font: CTFont, italic: Bool, width: CGFloat) {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: cluster, attributes: [
            .init(kCTFontAttributeName as String): font,
            .init(kCTForegroundColorFromContextAttributeName as String): true,
        ]))
        let natural = ascent + descent
        let advance = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        let fit = advance > width ? width / advance : 1
        context.translateBy(
            x: (width - advance * fit) / 2, y: ((CGFloat(cellH) - natural) / 2 + descent).rounded()
        )
        context.scaleBy(x: fit, y: fit)
        if italic { context.concatenate(Self.slant) }
        context.textPosition = .zero
        CTLineDraw(line, context)
    }

    /// The part of a ligature that falls in one cell. Its glyphs are widened to
    /// the cell, which is snapped to whole pixels, so that the parts meet.
    private func draw(_ pieces: [Ligatures.Piece], font: CTFont, italic: Bool) {
        context.translateBy(x: 0, y: ((CGFloat(cellH) - ascent - descent) / 2 + descent).rounded())
        if italic { context.concatenate(Self.slant) }
        for piece in pieces {
            var glyphs = [piece.glyph]
            var advance = CGSize.zero
            CTFontGetAdvancesForGlyphs(font, .horizontal, &glyphs, &advance, 1)
            context.saveGState()
            context.translateBy(x: CGFloat(piece.offset) * CGFloat(cellW), y: 0)
            let cells = (advance.width / ligatures.advance).rounded()
            if cells > 0 { context.scaleBy(x: cells * CGFloat(cellW) / advance.width, y: 1) }
            CTFontDrawGlyphs(font, glyphs, [.zero], 1, context)
            context.restoreGState()
        }
    }

    private func draw(_ scalar: Unicode.Scalar, font: CTFont, italic: Bool, width: CGFloat) {
        let height = CGFloat(cellH)
        let natural = ascent + descent
        let baseline = ((height - natural) / 2 + descent).rounded()

        // Box lines and powerline arrows have to meet their neighbours, so they
        // fill the cell exactly instead of sitting on the baseline. They come
        // from our own font, whose shapes are known to fill its line.
        if Self.tiles(scalar), let glyph = Self.glyph(for: String(scalar), in: shapes) {
            let descent = CTFontGetDescent(shapes)
            var glyphs = [glyph]
            var advance = CGSize.zero
            CTFontGetAdvancesForGlyphs(shapes, .horizontal, &glyphs, &advance, 1)
            context.scaleBy(
                x: advance.width > 0 ? width / advance.width : 1, y: height / (CTFontGetAscent(shapes) + descent)
            )
            CTFontDrawGlyphs(shapes, [glyph], [CGPoint(x: 0, y: descent)], 1, context)
            return
        }

        if let glyph = Self.glyph(for: String(scalar), in: font) {
            context.translateBy(x: 0, y: baseline)
            if italic { context.concatenate(Self.slant) }
            CTFontDrawGlyphs(font, [glyph], [.zero], 1, context)
            return
        }

        // Not in our typeface: ask the system who has it. Agent CLIs lean on
        // symbols no coding font ships, and a blank there reads as a bug. The
        // variation selector asks for the text form rather than the emoji.
        let text = String(scalar) + "\u{FE0E}"
        let fallback = CTFontCreateForString(font, text as CFString, CFRange(location: 0, length: text.utf16.count))
        guard let glyph = Self.glyph(for: String(scalar), in: fallback) else { return }

        var glyphs = [glyph]
        var advance = CGSize.zero
        CTFontGetAdvancesForGlyphs(fallback, .horizontal, &glyphs, &advance, 1)
        let fit = advance.width > width ? width / advance.width : 1
        context.translateBy(x: (width - advance.width * fit) / 2, y: baseline + natural * (1 - fit) * 0.3)
        context.scaleBy(x: fit, y: fit)
        CTFontDrawGlyphs(fallback, [glyph], [.zero], 1, context)
    }

    static let slant = CGAffineTransform(a: 1, b: 0, c: 0.2, d: 1, tx: 0, ty: 0)

    private static func glyph(for text: String, in font: CTFont) -> CGGlyph? {
        var utf16 = Array(text.utf16)
        var glyphs = [CGGlyph](repeating: 0, count: utf16.count)
        guard CTFontGetGlyphsForCharacters(font, &utf16, &glyphs, utf16.count), glyphs[0] != 0 else { return nil }
        return glyphs[0]
    }

    private static func tiles(_ scalar: Unicode.Scalar) -> Bool {
        (0x2500...0x257F).contains(scalar.value) || (0xE0B0...0xE0BF).contains(scalar.value)
    }
}

final class MetalSurface {
    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let imagePipeline: MTLRenderPipelineState
    /// Three buffers, so the frame being written never lands on one the GPU is
    /// still reading. A single buffer here produces exactly the kind of
    /// transient tearing you see as streaks under a fast TUI.
    private let inFlight = DispatchSemaphore(value: 3)
    private var buffers: [MTLBuffer?] = [nil, nil, nil]
    private var capacities: [Int] = [0, 0, 0]
    private var frameIndex = 0
    private var floats: [Float] = []
    /// Behind the text, and behind any image that goes between the two.
    private var backgrounds: [Float] = []
    private var images: [PlacedImage] = []
    /// The grid. Images may reach past it, and are cut off there.
    private var grid = CGRect.zero

    private struct PlacedImage {
        var picture: Picture
        var layer: GridImage.Layer
        /// The same twelve numbers as any other quad.
        var floats: [Float]
        var texture: MTLTexture?
    }

    private(set) var atlas: GlyphAtlas?

    struct Metrics {
        var cellW: CGFloat
        var cellH: CGFloat
        var padX: CGFloat
        var padY: CGFloat
        var scale: CGFloat
    }

    private struct Uniforms {
        var size: SIMD2<Float>
    }

    init?(device: MTLDevice) {
        guard let queue = device.makeCommandQueue() else { return nil }
        self.device = device
        self.queue = queue

        let source = """
        #include <metal_stdlib>
        using namespace metal;

        struct Uniforms { float2 size; };

        struct Instance {
            float4 rect;
            float4 uv;
            float4 color;
        };

        struct Varyings {
            float4 position [[position]];
            float2 uv;
            float4 color;
        };

        vertex Varyings vertex_main(uint vid [[vertex_id]],
                                    uint iid [[instance_id]],
                                    const device Instance *instances [[buffer(0)]],
                                    constant Uniforms &u [[buffer(1)]]) {
            Instance item = instances[iid];
            float2 corner = float2(float(vid & 1u), float(vid >> 1u));
            float2 px = item.rect.xy + corner * item.rect.zw;
            float2 ndc = float2(px.x / u.size.x * 2.0 - 1.0, 1.0 - px.y / u.size.y * 2.0);
            Varyings out;
            out.position = float4(ndc, 0.0, 1.0);
            out.uv = mix(item.uv.xy, item.uv.zw, corner);
            out.color = item.color;
            return out;
        }

        fragment float4 fragment_main(Varyings in [[stage_in]],
                                      texture2d<float> atlas [[texture(0)]]) {
            constexpr sampler s(filter::linear, address::clamp_to_edge);
            float coverage = atlas.sample(s, in.uv).r;
            if (in.uv.x >= 1.5) {
                // A wavy underline: how far this pixel is from the line.
                float off = in.uv.y - (0.5 + 0.3 * cos(in.uv.x * 2.0 * M_PI_F));
                float pixel = max(length(float2(dfdx(off), dfdy(off))), 1e-4);
                float thick = 0.25 / max(abs(dfdy(in.uv.y)), 1e-4);
                return float4(in.color.rgb, in.color.a * saturate(thick * 0.5 + 0.5 - abs(off) / pixel));
            }
            // Blending happens in sRGB, where dark text on a light page comes
            // out thinner than light text on a dark one. Even them up.
            float luma = dot(in.color.rgb, float3(0.2126, 0.7152, 0.0722));
            coverage = pow(coverage, mix(0.72, 1.0, luma));
            return float4(in.color.rgb, in.color.a * coverage);
        }

        fragment float4 image_main(Varyings in [[stage_in]],
                                   texture2d<float> image [[texture(0)]]) {
            constexpr sampler s(filter::linear, mip_filter::linear, address::clamp_to_edge);
            return image.sample(s, in.uv);
        }
        """

        guard
            let library = try? device.makeLibrary(source: source, options: nil),
            let vertex = library.makeFunction(name: "vertex_main"),
            let fragment = library.makeFunction(name: "fragment_main"),
            let image = library.makeFunction(name: "image_main")
        else { return nil }

        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragment
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm

        let attachment = descriptor.colorAttachments[0]!
        attachment.isBlendingEnabled = true
        attachment.rgbBlendOperation = .add
        attachment.alphaBlendOperation = .add
        attachment.sourceRGBBlendFactor = .sourceAlpha
        attachment.sourceAlphaBlendFactor = .sourceAlpha
        attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
        attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha

        guard let pipeline = try? device.makeRenderPipelineState(descriptor: descriptor) else {
            return nil
        }
        self.pipeline = pipeline

        // An image's colours come already multiplied by their alpha.
        descriptor.fragmentFunction = image
        attachment.sourceRGBBlendFactor = .one
        attachment.sourceAlphaBlendFactor = .one
        guard let imagePipeline = try? device.makeRenderPipelineState(descriptor: descriptor) else { return nil }
        self.imagePipeline = imagePipeline
    }

    func rebuildAtlas(font: NSFont, boldFont: NSFont, cellW: CGFloat, cellH: CGFloat, scale: CGFloat) {
        atlas = GlyphAtlas(
            device: device, font: font, boldFont: boldFont,
            cellW: cellW, cellH: cellH, scale: scale
        )
    }

    private func instance(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat,
                          _ uv: SIMD4<Float>, _ color: SIMD4<Float>) {
        floats.append(contentsOf: [
            Float(x), Float(y), Float(w), Float(h),
            uv.x, uv.y, uv.z, uv.w,
            color.x, color.y, color.z, color.w,
        ])
    }

    private func background(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat,
                            _ uv: SIMD4<Float>, _ color: SIMD4<Float>) {
        backgrounds.append(contentsOf: [
            Float(x), Float(y), Float(w), Float(h),
            uv.x, uv.y, uv.z, uv.w,
            color.x, color.y, color.z, color.w,
        ])
    }

    /// Everything a frame needs, gathered from libghostty's render state.
    func render(
        snapshot: GridSnapshot,
        theme: Theme,
        metrics: Metrics,
        hasKeyboard: Bool,
        drawable: CAMetalLayer,
        bounds: CGRect
    ) {
        let scale = metrics.scale
        let width = Float(bounds.width * scale)
        let height = Float(bounds.height * scale)
        build(snapshot: snapshot, theme: theme, metrics: metrics, hasKeyboard: hasKeyboard)
        present(width: width, height: height, pane: snapshot.pane ?? theme.pane.simd, drawable: drawable)
    }

    private func build(snapshot: GridSnapshot, theme: Theme, metrics: Metrics, hasKeyboard: Bool) {
        guard let atlas else { return }
        let scale = metrics.scale
        floats.removeAll(keepingCapacity: true)
        backgrounds.removeAll(keepingCapacity: true)

        let cellW = metrics.cellW * scale
        let cellH = metrics.cellH * scale
        let padX = metrics.padX * scale
        let padY = metrics.padY * scale

        grid = CGRect(x: padX, y: padY, width: cellW * CGFloat(snapshot.cols), height: cellH * CGFloat(snapshot.rows))
        images = snapshot.images.map { image in
            PlacedImage(picture: image.picture, layer: image.layer, floats: [
                Float(padX + CGFloat(image.column) * cellW) + image.offset.x,
                Float(padY + CGFloat(image.row) * cellH) + image.offset.y,
                image.size.x, image.size.y,
                image.source.x, image.source.y, image.source.z, image.source.w,
                1, 1, 1, 1,
            ])
        }

        let white = atlas.whiteUV
        let ink = snapshot.ink ?? theme.ink.simd
        let pane = snapshot.pane ?? theme.pane.simd
        let accent = snapshot.accent ?? theme.cursor.simd
        let selection = theme.selection.simd
        let match = theme.match.simd
        let currentMatch = theme.currentMatch.simd
        let onCurrentMatch = Palette.hex(0x1c1c1e).simd
        let plainInk = ink
        let joins = Preferences.ligatures
        let texel = 1 / Float(GlyphAtlas.size)

        for row in 0..<snapshot.rows {
            let y = padY + CGFloat(row) * cellH
            let joined = joins ? atlas.ligatures.parts(in: snapshot, row: row) : [:]
            for column in 0..<snapshot.cols {
                let cell = snapshot[column, row]
                if cell.continuation { continue }
                let x = padX + CGFloat(column) * cellW

                let width = cell.wide ? cellW * 2 : cellW

                let hasBackground = cell.bg.w > 0
                let hasForeground = cell.fg.w > 0
                // Prompts often set a background and leave the text at its
                // default, assuming a dark terminal. Keep that text readable.
                let ink = hasBackground && !hasForeground && !cell.inverse
                    ? Self.readable(ink, or: pane, on: cell.bg)
                    : ink

                // A selection or a match covers the program's own colours, so
                // the text on it is readable whatever they were.
                var highlight: (fill: SIMD4<Float>, text: SIMD4<Float>)?
                switch cell.match {
                case .current: highlight = (currentMatch, onCurrentMatch)
                case .other: highlight = (match, plainInk)
                case .none: break
                }
                if cell.selected { highlight = (selection, plainInk) }

                if let highlight {
                    background(x, y, width, cellH, white, highlight.fill)
                } else if cell.inverse {
                    background(x, y, width, cellH, white, hasForeground ? cell.fg : ink)
                } else if hasBackground {
                    background(x, y, width, cellH, white, cell.bg)
                }

                let textColor = highlight?.text ?? (cell.inverse
                    ? (hasBackground ? cell.bg : pane)
                    : (hasForeground ? cell.fg : ink))

                if cell.codepoint > 32 {
                    var color = textColor
                    if cell.faint, highlight == nil { color.w *= theme.isDark ? 0.6 : 0.72 }

                    // Block elements are geometry, not letterforms. Fonts draw
                    // them a hairline short of the advance, which leaves a seam
                    // between every pair — so they are filled as quads instead.
                    if Self.drawBlockElement(cell.codepoint, x: x, y: y, w: cellW, h: cellH,
                                              color: color, white: white,
                                              instance: instance) {
                        continue
                    }

                    if let part = joined[column] {
                        var uv = atlas.uv(
                            for: " ", bold: cell.bold, italic: cell.italic, wide: false, ligature: part.pieces
                        )
                        // Inside a ligature the parts meet edge to edge. If the
                        // borders overlapped, soft edges would be drawn twice.
                        let left: CGFloat = part.isFirst ? 1 : 0, right: CGFloat = part.isLast ? 1 : 0
                        if !part.isFirst { uv.x += texel }
                        if !part.isLast { uv.z -= texel }
                        instance(x - left, y - 1, width + left + right, cellH + 2, uv, color)
                    } else if let scalar = Unicode.Scalar(cell.codepoint) {
                        let uv = atlas.uv(
                            for: scalar, bold: cell.bold, italic: cell.italic, wide: cell.wide,
                            cluster: snapshot.cluster(column, row)
                        )
                        instance(x - 1, y - 1, width + 2, cellH + 2, uv, color)
                    }
                }

                if cell.underline != .none {
                    let color = cell.underlineColor.w > 0 && highlight == nil ? cell.underlineColor : textColor
                    drawUnderline(cell.underline, x: x, bottom: y + cellH, width: width, cellW: cellW, scale: scale, white: white, color: color)
                }
            }
        }

        if snapshot.cursorVisible,
           snapshot.cursorX < snapshot.cols, snapshot.cursorY < snapshot.rows {
            let x = padX + CGFloat(snapshot.cursorX) * cellW
            let y = padY + CGFloat(snapshot.cursorY) * cellH
            let cell = snapshot[snapshot.cursorX, snapshot.cursorY]
            let width = cell.wide ? cellW * 2 : cellW
            let line = max(1, scale.rounded())

            switch hasKeyboard ? snapshot.cursorShape : .hollow {
            case .block:
                instance(x, y, width, cellH, white, accent)
                if cell.codepoint > 32, let scalar = Unicode.Scalar(cell.codepoint) {
                    let uv = atlas.uv(
                        for: scalar, bold: cell.bold, italic: cell.italic, wide: cell.wide,
                        cluster: snapshot.cluster(snapshot.cursorX, snapshot.cursorY)
                    )
                    instance(x - 1, y - 1, width + 2, cellH + 2, uv, pane)
                }
            case .bar:
                instance(x, y, line * 2, cellH, white, accent)
            case .underline:
                instance(x, y + cellH - line * 2, width, line * 2, white, accent)
            case .hollow:
                instance(x, y, width, line, white, accent)
                instance(x, y + cellH - line, width, line, white, accent)
                instance(x, y + line, line, cellH - line * 2, white, accent)
                instance(x + width - line, y + line, line, cellH - line * 2, white, accent)
            }
        }
        floats.insert(contentsOf: backgrounds, at: 0)
    }

    /// Before anything is drawn, since making the smaller copies is a pass of
    /// its own.
    private func prepareImages(using command: MTLCommandBuffer) {
        for index in images.indices { images[index].texture = images[index].picture.texture(on: device, using: command) }
    }

    /// Every pattern repeats once a cell, so a long one has no seams.
    private func drawUnderline(
        _ style: GridCell.Underline, x: CGFloat, bottom: CGFloat, width: CGFloat, cellW: CGFloat, scale: CGFloat,
        white: SIMD4<Float>, color: SIMD4<Float>
    ) {
        let line = max(1, scale.rounded()), y = bottom - 2 * scale
        switch style {
        case .none: break
        case .single: instance(x, y, width, line, white, color)
        case .double:
            instance(x, y - line, width, line, white, color)
            instance(x, y + line, width, line, white, color)
        case .curly:
            // Past 2 the shader draws a wave: a cell across for each unit.
            let height = line * 4
            instance(x, bottom - height, width, height, SIMD4(2, 0, 2 + Float((width / cellW).rounded()), 1), color)
        case .dotted:
            let count = max(1, (width / (line * 2)).rounded(.down)), step = width / count
            for index in 0..<Int(count) { instance((x + CGFloat(index) * step).rounded(), y, line, line, white, color) }
        case .dashed:
            // Half a gap at each end, so dashes run on from cell to cell.
            for cell in 0..<Int((width / cellW).rounded()) {
                let start = x + CGFloat(cell) * cellW, third = (cellW / 3).rounded()
                instance(start, y, third, line, white, color)
                instance(start + cellW - third, y, third, line, white, color)
            }
        }
    }

    /// Whichever of the theme's two ends stands out on `background`, preferring
    /// the usual text colour unless it is close to invisible there.
    private static func readable(
        _ ink: SIMD4<Float>, or pane: SIMD4<Float>, on background: SIMD4<Float>
    ) -> SIMD4<Float> {
        func luma(_ c: SIMD4<Float>) -> Float { 0.2126 * c.x + 0.7152 * c.y + 0.0722 * c.z }
        let level = luma(background)
        guard abs(luma(ink) - level) < 0.35 else { return ink }
        return abs(luma(pane) - level) > abs(luma(ink) - level) ? pane : ink
    }

    /// Fills the block-element range with quads. Returns false for anything
    /// that should be drawn as a glyph.
    private static func drawBlockElement(
        _ codepoint: UInt32,
        x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat,
        color: SIMD4<Float>,
        white: SIMD4<Float>,
        instance: (CGFloat, CGFloat, CGFloat, CGFloat, SIMD4<Float>, SIMD4<Float>) -> Void
    ) -> Bool {
        func fill(_ rect: (CGFloat, CGFloat, CGFloat, CGFloat), _ alpha: Float = 1) {
            let tinted = alpha >= 1 ? color : SIMD4<Float>(color.x, color.y, color.z, color.w * alpha)
            instance(rect.0, rect.1, rect.2, rect.3, white, tinted)
        }

        switch codepoint {
        case 0x2588: fill((x, y, w, h)); return true                     // █
        case 0x2580: fill((x, y, w, h / 2)); return true                 // ▀
        case 0x2584: fill((x, y + h / 2, w, h / 2)); return true         // ▄
        case 0x258C: fill((x, y, w / 2, h)); return true                 // ▌
        case 0x2590: fill((x + w / 2, y, w / 2, h)); return true         // ▐
        case 0x2591: fill((x, y, w, h), 0.25); return true               // ░
        case 0x2592: fill((x, y, w, h), 0.50); return true               // ▒
        case 0x2593: fill((x, y, w, h), 0.75); return true               // ▓
        case 0x2581...0x2587:                                            // ▁..▇
            let eighths = CGFloat(codepoint - 0x2580)
            let height = h * eighths / 8
            fill((x, y + h - height, w, height))
            return true
        case 0x2589...0x258F:                                            // ▉..▏
            let eighths = CGFloat(0x2590 - codepoint)
            let width = w * eighths / 8
            fill((x, y, width, h))
            return true
        default:
            return false
        }
    }

    private func present(width: Float, height: Float, pane: SIMD4<Float>, drawable: CAMetalLayer) {
        guard !floats.isEmpty || !images.isEmpty else {
            clear(drawable: drawable, color: pane, scale: 1, bounds: .zero)
            return
        }

        inFlight.wait()
        let slot = frameIndex % 3
        frameIndex += 1

        let needed = floats.count * MemoryLayout<Float>.stride
        if buffers[slot] == nil || capacities[slot] < needed {
            capacities[slot] = max(needed * 2, 64 * 1024)
            buffers[slot] = device.makeBuffer(length: capacities[slot], options: .storageModeShared)
        }
        guard let buffer = buffers[slot] else {
            inFlight.signal()
            return
        }
        floats.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                buffer.contents().copyMemory(from: base, byteCount: raw.count)
            }
        }

        guard
            let frame = drawable.nextDrawable(),
            let command = queue.makeCommandBuffer()
        else {
            inFlight.signal()
            return
        }
        command.addCompletedHandler { [inFlight] _ in inFlight.signal() }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = frame.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = pane.mtlClearColor

        atlas?.flush(using: command, device: device)
        prepareImages(using: command)

        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else {
            inFlight.signal()
            return
        }
        encode(encoder, buffer: buffer, width: width, height: height)
        encoder.endEncoding()
        command.present(frame)
        command.commit()
    }

    private func encode(
        _ encoder: MTLRenderCommandEncoder,
        buffer: MTLBuffer,
        width: Float,
        height: Float
    ) {
        var uniforms = Uniforms(size: SIMD2<Float>(width, height))
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)

        func quads(_ range: Range<Int>) {
            guard !range.isEmpty else { return }
            encoder.setRenderPipelineState(pipeline)
            encoder.setVertexBuffer(buffer, offset: range.lowerBound * MemoryLayout<Float>.stride, index: 0)
            encoder.setFragmentTexture(atlas?.texture, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: range.count / 12)
        }
        guard !images.isEmpty else { return quads(0..<floats.count) }

        let whole = CGRect(x: 0, y: 0, width: CGFloat(width).rounded(.down), height: CGFloat(height).rounded(.down))
        let inside = grid.intersection(whole).integral
        func draw(_ layer: GridImage.Layer) {
            guard inside.width >= 1, inside.height >= 1 else { return }
            encoder.setScissorRect(MTLScissorRect(
                x: Int(inside.minX), y: Int(inside.minY), width: Int(inside.width), height: Int(inside.height)
            ))
            encoder.setRenderPipelineState(imagePipeline)
            for image in images where image.layer == layer {
                guard let texture = image.texture else { continue }
                encoder.setVertexBytes(image.floats, length: image.floats.count * MemoryLayout<Float>.stride, index: 0)
                encoder.setFragmentTexture(texture, index: 0)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            }
            encoder.setScissorRect(MTLScissorRect(x: 0, y: 0, width: Int(whole.width), height: Int(whole.height)))
        }
        draw(.belowBackground)
        quads(0..<backgrounds.count)
        draw(.belowText)
        quads(backgrounds.count..<floats.count)
        draw(.aboveText)
    }

    /// Dev-only: render the same instances into an offscreen texture and hand
    /// back a PNG. The window server will not give us our own Metal content
    /// without screen-recording permission, so this is how we check the
    /// renderer actually drew something.
    func snapshot(snapshot: GridSnapshot, theme: Theme, metrics: Metrics, hasKeyboard: Bool) -> NSImage? {
        let scale = metrics.scale
        let width = Int((metrics.cellW * CGFloat(snapshot.cols) + metrics.padX * 2) * scale)
        let height = Int((metrics.cellH * CGFloat(snapshot.rows) + metrics.padY * 2) * scale)
        guard width > 0, height > 0 else { return nil }

        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false
        )
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .managed
        guard let target = device.makeTexture(descriptor: descriptor) else { return nil }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = (snapshot.pane ?? theme.pane.simd).mtlClearColor

        build(snapshot: snapshot, theme: theme, metrics: metrics, hasKeyboard: hasKeyboard)
        guard !floats.isEmpty || !images.isEmpty,
              let transient = device.makeBuffer(
                  length: max(1, floats.count) * MemoryLayout<Float>.stride,
                  options: .storageModeShared
              ) else { return nil }
        floats.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                transient.contents().copyMemory(from: base, byteCount: raw.count)
            }
        }

        guard let command = queue.makeCommandBuffer() else { return nil }
        atlas?.flush(using: command, device: device)
        prepareImages(using: command)
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        encode(encoder, buffer: transient, width: Float(width), height: Float(height))
        encoder.endEncoding()

        if let blit = command.makeBlitCommandEncoder() {
            blit.synchronize(resource: target)
            blit.endEncoding()
        }
        command.commit()
        command.waitUntilCompleted()

        let rowBytes = width * 4
        var bytes = [UInt8](repeating: 0, count: rowBytes * height)
        target.getBytes(&bytes, bytesPerRow: rowBytes,
                        from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)

        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let cg = CGImage(
                  width: width, height: height,
                  bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: rowBytes,
                  space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGBitmapInfo(
                      rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue
                          | CGBitmapInfo.byteOrder32Little.rawValue
                  ),
                  provider: provider, decode: nil, shouldInterpolate: false,
                  intent: .defaultIntent
              ) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: width, height: height))
    }

    private func clear(drawable: CAMetalLayer, color: SIMD4<Float>, scale: CGFloat, bounds: CGRect) {
        guard let frame = drawable.nextDrawable(),
              let command = queue.makeCommandBuffer() else { return }
        let texture = frame.texture
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = color.mtlClearColor
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.endEncoding()
        command.present(frame)
        command.commit()
    }
}

extension NSColor {
    /// Metal wants linear-ish floats; sRGB components are close enough here and
    /// keep the palette looking like it does in AppKit.
    var simd: SIMD4<Float> {
        guard let rgb = usingColorSpace(.sRGB) else { return SIMD4<Float>(1, 1, 1, 1) }
        return SIMD4<Float>(
            Float(rgb.redComponent),
            Float(rgb.greenComponent),
            Float(rgb.blueComponent),
            Float(rgb.alphaComponent)
        )
    }

}

extension SIMD4 where Scalar == Float {
    var mtlClearColor: MTLClearColor {
        MTLClearColor(red: Double(x), green: Double(y), blue: Double(z), alpha: Double(w))
    }
}
