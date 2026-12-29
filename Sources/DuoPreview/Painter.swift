import AppKit
import Metal
import WebKit

/// Turns the running page and Safari's controls into the picture on a piece of glass.
@MainActor
final class Painter {
    private struct Surface {
        let context: CGContext
        let textures: [MTLTexture]
        var next = 0
        var fingerprint = 0
    }

    private let device: MTLDevice
    private var surfaces: [Display: Surface] = [:]
    private struct Layer {
        let layout: ScreenLayout, state: ScreenChrome.State, scale: CGFloat, image: CGImage
    }
    /// Kept apart so a sliding keyboard is drawn once and then only moved.
    private var layers: [ScreenChrome.Part: Layer] = [:]
    private static let scale: CGFloat = 2

    init(device: MTLDevice) { self.device = device }

    static func glassSize(_ display: Display) -> CGSize {
        switch display {
        case .cover: CGSize(width: 466, height: 678)
        case .inner: CGSize(width: 951, height: 669)
        case .main: CGSize(width: 390, height: 844)
        }
    }

    /// Stands in for the page while something covers it.
    static let empty: CGImage = {
        let pixel = context(1, 1)!
        pixel.setFillColor(.white)
        pixel.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        return pixel.makeImage()!
    }()

    static func snapshot(_ site: WKWebView, settled: Bool) async throws -> CGImage {
        let configuration = WKSnapshotConfiguration()
        configuration.afterScreenUpdates = settled
        let image = try await site.takeSnapshot(configuration: configuration)
        guard let bitmap = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            throw PreviewError("WebKit did not return an image of the page.")
        }
        return bitmap
    }

    /// Draws the page image and controls in the glass's own orientation. `texture` is nil if nothing changed.
    func paint(_ page: CGImage, _ phone: PhoneScreen, on display: Display, turned: Bool) -> MTLTexture? {
        guard var surface = surfaces[display] ?? makeSurface(display) else { return nil }
        let context = surface.context, size = Self.glassSize(display)
        context.saveGState()
        context.translateBy(x: 0, y: CGFloat(context.height))
        context.scaleBy(x: Self.scale, y: -Self.scale)
        if turned { context.concatenate(CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: size.height)) }
        draw(page, phone, in: context, scale: Self.scale)
        context.restoreGState()

        // Sampling a few thousand words is enough to notice change, and far cheaper than another upload.
        var hasher = Hasher()
        let words = context.data!.assumingMemoryBound(to: UInt32.self)
        let count = context.bytesPerRow / 4 * context.height
        for index in stride(from: 0, to: count, by: 61) { hasher.combine(words[index]) }
        let fingerprint = hasher.finalize()
        guard fingerprint != surface.fingerprint else { return nil }
        surface.fingerprint = fingerprint
        surface.next = (surface.next + 1) % surface.textures.count
        let texture = surface.textures[surface.next]
        texture.replace(region: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0,
                        withBytes: context.data!, bytesPerRow: context.bytesPerRow)
        surfaces[display] = surface
        return texture
    }

    /// The screen the right way up, for screenshots.
    func image(_ page: CGImage, _ phone: PhoneScreen, scale: CGFloat) throws -> CGImage {
        let size = phone.layout.size
        guard let context = Self.context(Int(size.width * scale), Int(size.height * scale)) else {
            throw PreviewError("Could not allocate the screenshot.")
        }
        context.translateBy(x: 0, y: size.height * scale)
        context.scaleBy(x: scale, y: -scale)
        draw(page, phone, in: context, scale: scale)
        guard let image = context.makeImage() else { throw PreviewError("Could not create the screenshot.") }
        return image
    }

    /// Frees everything; the next paint makes what it needs again.
    func release() { (surfaces, layers) = ([:], [:]) }

    private func draw(_ page: CGImage, _ phone: PhoneScreen, in context: CGContext, scale: CGFloat) {
        let layout = phone.layout, bounds = CGRect(origin: .zero, size: layout.size)
        context.setFillColor(phone.chromeState.background.cgColor)
        context.fill(bounds)
        context.saveGState()
        context.clip(to: layout.page)
        Self.upright(page, in: layout.page.offsetBy(dx: 0, dy: -phone.shownPan), context)
        context.restoreGState()
        let chrome = phone.chrome
        if let still = layer(.still, of: chrome, scale) { Self.upright(still, in: bounds, context) }
        if chrome.board != nil || chrome.card != nil, let riding = layer(.riding, of: chrome, scale) {
            // On whole pixels, so the letters stay sharp.
            Self.upright(riding, in: bounds.offsetBy(dx: 0, dy: (chrome.sunk * scale).rounded() / scale), context)
        }
        if phone.showsFinger, let finger = phone.finger {
            let spot = CGRect(x: finger.x - 17, y: finger.y - 17, width: 34, height: 34)
            context.setFillColor(gray: 0.55, alpha: 0.45)
            context.fillEllipse(in: spot)
            context.setStrokeColor(gray: 1, alpha: 0.8)
            context.setLineWidth(1.5)
            context.strokeEllipse(in: spot)
        }
    }

    private func layer(_ part: ScreenChrome.Part, of chrome: ScreenChrome, _ scale: CGFloat) -> CGImage? {
        let layout = chrome.layout
        var state = chrome.state
        // How far the keyboard has come only matters to what doesn't move with it: a typed address, the shade behind a card, and the pill that appears at the end.
        if part == .riding { state.rise = 1 } else if chrome.board?.address != true, chrome.card == nil { state.rise = max(state.rise, 0.97) }
        if let old = layers[part], old.layout == layout, old.state == state, old.scale == scale { return old.image }
        guard let context = Self.context(Int(layout.size.width * scale), Int(layout.size.height * scale), opaque: false) else { return nil }
        context.translateBy(x: 0, y: CGFloat(context.height))
        context.scaleBy(x: scale, y: -scale)
        let previous = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        chrome.draw(part)
        NSGraphicsContext.current = previous
        guard let image = context.makeImage() else { return nil }
        layers[part] = Layer(layout: layout, state: state, scale: scale, image: image)
        return image
    }

    private static func upright(_ image: CGImage, in rect: CGRect, _ context: CGContext) {
        context.saveGState()
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.interpolationQuality = .low
        context.draw(image, in: CGRect(origin: .zero, size: rect.size))
        context.restoreGState()
    }

    private static func context(_ width: Int, _ height: Int, opaque: Bool = true) -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue
                      | (opaque ? CGImageAlphaInfo.noneSkipFirst : .premultipliedFirst).rawValue)
    }

    private func makeSurface(_ display: Display) -> Surface? {
        let size = Self.glassSize(display)
        let width = Int(size.width * Self.scale), height = Int(size.height * Self.scale)
        guard let context = Self.context(width, height) else { return nil }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm_srgb, width: width, height: height, mipmapped: false)
        descriptor.usage = .shaderRead
        // Two, so the GPU never reads the one being written.
        let textures = (0..<2).compactMap { _ in device.makeTexture(descriptor: descriptor) }
        guard textures.count == 2 else { return nil }
        return Surface(context: context, textures: textures)
    }
}
