import AppKit
import Metal
import MetalFX
import MetalKit
import MetalPerformanceShaders
import SceneKit
import SpriteKit

/// Draws one picture: the world at a size the GPU can afford, enlarged by MetalFX, and the instruments on top at full sharpness.
final class Frame {
    let queue: MTLCommandQueue
    private let device: MTLDevice, world: SCNRenderer, glass: SKRenderer
    private var color: MTLTexture?, smooth: MTLTexture?, depth: MTLTexture?, large: MTLTexture?
    private var scaler: MTLFXSpatialScaler?, plain: MPSImageBilinearScale?
    /// Milliseconds the GPU spent on the last pictures.
    private(set) var cost: Double = 0
    private let lock = NSLock()

    init(_ device: MTLDevice) {
        self.device = device
        queue = device.makeCommandQueue()!
        world = SCNRenderer(device: device, options: nil)
        glass = SKRenderer(device: device)
    }
    static func canUpscale(_ d: MTLDevice) -> Bool { MTLFXSpatialScalerDescriptor.supportsDevice(d) }

    private func texture(_ f: MTLPixelFormat, _ w: Int, _ h: Int, _ usage: MTLTextureUsage, samples: Int = 1, onChip: Bool = false) -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: f, width: w, height: h, mipmapped: false)
        d.usage = usage
        // Edge samples and depth are only needed while a tile is being drawn: on Apple chips they never have to reach main memory
        d.storageMode = onChip && device.supportsFamily(.apple1) ? .memoryless : .private
        if samples > 1 { d.textureType = .type2DMultisample; d.sampleCount = samples }
        return device.makeTexture(descriptor: d)!
    }
    private func fit(_ w: Int, _ h: Int, _ samples: Int, to W: Int, _ H: Int, upscale: Bool) {
        if color?.width != w || color?.height != h || (smooth?.sampleCount ?? 1) != samples {
            color = texture(.bgra8Unorm_srgb, w, h, [.renderTarget, .shaderRead, .pixelFormatView])
            smooth = samples > 1 ? texture(.bgra8Unorm_srgb, w, h, .renderTarget, samples: samples, onChip: true) : nil
            depth = texture(.depth32Float, w, h, .renderTarget, samples: samples, onChip: true)
            scaler = nil
        }
        if w == W, h == H { large = nil; scaler = nil; return }
        if large?.width != W || large?.height != H { large = texture(.bgra8Unorm, W, H, [.renderTarget, .shaderRead, .shaderWrite]); scaler = nil }
        if upscale, scaler == nil, Frame.canUpscale(device) {
            let d = MTLFXSpatialScalerDescriptor()
            d.inputWidth = w; d.inputHeight = h; d.outputWidth = W; d.outputHeight = H
            d.colorTextureFormat = .bgra8Unorm; d.outputTextureFormat = .bgra8Unorm; d.colorProcessingMode = .perceptual
            scaler = d.makeSpatialScaler(device: device)
        } else if !upscale { scaler = nil }
        if scaler == nil, plain == nil { plain = MPSImageBilinearScale(device: device) }
    }

    /// `out` is the full-size picture (bgra8Unorm), `share` the part of its width and height the world is drawn at.
    func draw(_ g: Game, into out: MTLTexture, share: CGFloat, samples: Int, upscale: Bool, time: TimeInterval, hud: Bool = true, then: (MTLCommandBuffer) -> Void) {
        let W = out.width, H = out.height, w = max(Int((CGFloat(W) * share / 8).rounded()) * 8, 64), h = max(Int((CGFloat(H) * share / 8).rounded()) * 8, 64), whole = share > 0.985
        fit(whole ? W : min(w, W), whole ? H : min(h, H), samples, to: W, H, upscale: upscale)
        guard let color, let depth, let cb = queue.makeCommandBuffer() else { return }
        g.prepare(queue)
        let p = MTLRenderPassDescriptor()
        p.colorAttachments[0].texture = smooth ?? color
        p.colorAttachments[0].resolveTexture = smooth == nil ? nil : color
        p.colorAttachments[0].loadAction = .clear; p.colorAttachments[0].storeAction = smooth == nil ? .store : .multisampleResolve
        p.depthAttachment.texture = depth; p.depthAttachment.loadAction = .clear; p.depthAttachment.clearDepth = 1; p.depthAttachment.storeAction = .dontCare
        if world.scene !== g.scene { world.scene = g.scene }
        if world.pointOfView !== g.camera { world.pointOfView = g.camera }
        world.render(atTime: time, viewport: CGRect(x: 0, y: 0, width: color.width, height: color.height), commandBuffer: cb, passDescriptor: p)

        var last = color.makeTextureView(pixelFormat: .bgra8Unorm)!
        if let large {
            if let scaler { scaler.colorTexture = last; scaler.outputTexture = large; scaler.encode(commandBuffer: cb) } else { plain?.encode(commandBuffer: cb, sourceTexture: last, destinationTexture: large) }
            last = large
        }
        if let b = cb.makeBlitCommandEncoder() { b.copy(from: last, to: out); b.endEncoding() }

        if hud {
            if glass.scene !== g.hud { g.hud.scaleMode = .fill; glass.scene = g.hud }          // the scene keeps its size in points and fills the picture
            glass.update(atTime: time)
            let q = MTLRenderPassDescriptor()
            q.colorAttachments[0].texture = out; q.colorAttachments[0].loadAction = .load; q.colorAttachments[0].storeAction = .store
            glass.render(withViewport: CGRect(x: 0, y: 0, width: W, height: H), commandBuffer: cb, renderPassDescriptor: q)
        }
        cb.addCompletedHandler { [weak self] c in
            guard let self else { return }
            let ms = (c.gpuEndTime - c.gpuStartTime) * 1000
            self.lock.lock(); self.cost += (ms - self.cost) * (self.cost == 0 ? 1 : 0.12); self.lock.unlock()
        }
        then(cb)
        cb.commit()
    }
    var recent: Double { lock.lock(); defer { lock.unlock() }; return cost }
}

/// Keeps the picture smooth: a little smaller when the GPU runs late, larger again when there is time to spare.
struct Pace {
    private(set) var factor: CGFloat = 1
    private var wait = 0
    /// `ms`: what a picture costs now, `budget`: what it may cost.
    mutating func adjust(_ ms: Double, budget: Double) {
        wait -= 1
        if wait > 0 || ms <= 0 { return }
        // Cost follows the number of pixels, the square of the factor. Small steps, and not at once back and forth.
        if ms > budget * 0.92 { factor = max(0.55, factor * max(0.86, CGFloat((budget * 0.80 / ms).squareRoot()))); wait = 24 }
        else if ms < budget * 0.62, factor < 1 { factor = min(1, factor * 1.05); wait = 40 }
    }
    mutating func reset() { factor = 1; wait = 0 }
}

/// The game's window content: keys, mouse and pictures.
final class GameView: MTKView, MTKViewDelegate {
    weak var game: Game?
    private var frame3D: Frame?, pace = Pace(), last: CFTimeInterval = 0, settings = Settings()
    private let turns = DispatchSemaphore(value: 2)
    /// What is drawn now, for tests and the frame counter.
    private(set) var share: CGFloat = 1

    init(frame f: NSRect) {
        super.init(frame: f, device: Look.device)
        colorPixelFormat = .bgra8Unorm; framebufferOnly = false; autoResizeDrawable = true
        colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        delegate = self
    }
    required init(coder: NSCoder) { fatalError() }

    func apply(_ s: Settings) {
        if s.resolution != settings.resolution || s.edges != settings.edges || s.upscale != settings.upscale || s.rate != settings.rate { pace.reset() }
        settings = s
        if preferredFramesPerSecond != s.frames { preferredFramesPerSecond = s.frames }
        fit()
    }
    /// The share of the screen's pixels the world is drawn with. Left to the game, MetalFX makes the picture from about half of them.
    private func fit() {
        let area = max(drawableSize.width * drawableSize.height, 1), own: CGFloat = settings.upscale ? 0.77 : min(1, sqrt(3_800_000 / area))
        share = (settings.share ?? own) * (settings.adaptive ? pace.factor : 1)
    }
    func mtkView(_ v: MTKView, drawableSizeWillChange s: CGSize) { game?.hud.size = bounds.size; fit() }
    func draw(in v: MTKView) {
        guard let g = game else { return }
        // Two pictures on their way at most: more would only make the controls feel late
        if turns.wait(timeout: .now() + 0.1) == .timedOut { return }
        guard drawableSize.width > 8, let d = currentDrawable else { turns.signal(); return }
        if frame3D == nil { frame3D = Frame(Look.device) }
        let now = CACurrentMediaTime()
        if g.hud.size != bounds.size { g.hud.size = bounds.size }
        g.tick(now)
        if settings.adaptive { pace.adjust(frame3D!.recent, budget: 1000 / Double(min(settings.frames, 60))) }
        fit()
        frame3D!.draw(g, into: d.texture, share: share, samples: [1, 2, 4][settings.edges], upscale: settings.upscale, time: now) { cb in
            cb.present(d)
            cb.addCompletedHandler { [turns] _ in turns.signal() }
        }
    }

    // MARK: Keys and mouse
    override var acceptsFirstResponder: Bool { true }
    override func keyDown(with e: NSEvent) {
        if !e.isARepeat { game?.key(e.keyCode, e.charactersIgnoringModifiers ?? "", down: true) }
    }
    override func keyUp(with e: NSEvent) { game?.key(e.keyCode, "", down: false) }
    override func flagsChanged(with e: NSEvent) { if e.modifierFlags.contains(.shift) { game?.key(14, "e", down: true); game?.key(14, "", down: false) } }
    override func mouseDragged(with e: NSEvent) { game?.drag(e.deltaX, e.deltaY) }
    /// Two fingers on the trackpad turn the camera; a mouse wheel zooms.
    override func scrollWheel(with e: NSEvent) {
        guard e.hasPreciseScrollingDeltas else { game?.pinch(e.scrollingDeltaY * 0.06); return }
        game?.swipe(e.scrollingDeltaX, e.scrollingDeltaY, coasting: !e.momentumPhase.isEmpty)
        if e.phase == .ended || e.phase == .cancelled { game?.endLook() }
    }
    override func magnify(with e: NSEvent) { game?.pinch(e.magnification) }
    override func smartMagnify(with e: NSEvent) { game?.resetView() }
    override func mouseUp(with e: NSEvent) { game?.endLook() }
    private func place(_ e: NSEvent) -> CGPoint {
        let p = convert(e.locationInWindow, from: nil), s = game?.hud.size ?? bounds.size
        return CGPoint(x: p.x / bounds.width * s.width, y: p.y / bounds.height * s.height)
    }
    override func mouseMoved(with e: NSEvent) { game?.hud.pointer = place(e) }
    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        game?.click(place(e))
    }
}
