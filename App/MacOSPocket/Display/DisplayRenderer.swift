import Foundation
import Metal
import MetalKit
import PocketCore

/// Metal renderer for the remote macOS framebuffer.
/// * Uploads only the dirty region accumulated since the last frame (texture.replace).
/// * Draws the framebuffer as a textured quad positioned by the view's zoom/pan transform.
/// * Composites the macOS cursor shape (Cursor pseudo-encoding) locally at the client-side pointer
///   position so pointer motion feels immediate even on high-latency links.
/// * Renders on demand (setNeedsDisplay) rather than a free-running loop, to save battery.
final class DisplayRenderer: NSObject, MTKViewDelegate {
    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let opaquePipeline: MTLRenderPipelineState
    private let blendPipeline: MTLRenderPipelineState
    private let linearSampler: MTLSamplerState
    private let nearestSampler: MTLSamplerState

    private var fbTexture: MTLTexture?
    private var fbGeneration = -1
    private var cursorTexture: MTLTexture?

    weak var framebuffer: Framebuffer?
    /// Where the framebuffer is drawn, in view points.
    var contentRect = CGRect.zero
    /// Where the cursor is drawn, in view points (nil = hidden).
    var cursorRect: CGRect?
    var smoothScaling = true
    var onFramePresented: (() -> Void)?

    struct Uniforms {
        var origin: SIMD2<Float>
        var size: SIMD2<Float>
        var viewport: SIMD2<Float>
    }

    static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;
    struct Uniforms { float2 origin; float2 size; float2 viewport; };
    struct VOut { float4 position [[position]]; float2 uv; };
    vertex VOut quad_vertex(uint vid [[vertex_id]], constant Uniforms &u [[buffer(0)]]) {
        float2 corner = float2(vid & 1, vid >> 1);          // (0,0) (1,0) (0,1) (1,1)
        float2 p = u.origin + corner * u.size;               // view points
        VOut o;
        o.position = float4(p.x / u.viewport.x * 2.0 - 1.0, 1.0 - p.y / u.viewport.y * 2.0, 0, 1);
        o.uv = corner;
        return o;
    }
    fragment float4 framebuffer_fragment(VOut in [[stage_in]], texture2d<float> tex [[texture(0)]], sampler s [[sampler(0)]]) {
        return float4(tex.sample(s, in.uv).rgb, 1.0);        // RFB padding byte is not alpha
    }
    fragment float4 cursor_fragment(VOut in [[stage_in]], texture2d<float> tex [[texture(0)]], sampler s [[sampler(0)]]) {
        return tex.sample(s, in.uv);
    }
    """

    init?(view: MTKView) {
        guard let device = view.device ?? MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return nil }
        self.device = device
        self.queue = queue
        do {
            let lib = try device.makeLibrary(source: Self.shaderSource, options: nil)
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = lib.makeFunction(name: "quad_vertex")
            d.fragmentFunction = lib.makeFunction(name: "framebuffer_fragment")
            d.colorAttachments[0].pixelFormat = view.colorPixelFormat
            opaquePipeline = try device.makeRenderPipelineState(descriptor: d)
            d.fragmentFunction = lib.makeFunction(name: "cursor_fragment")
            let ca = d.colorAttachments[0]!
            ca.isBlendingEnabled = true
            ca.sourceRGBBlendFactor = .sourceAlpha
            ca.destinationRGBBlendFactor = .oneMinusSourceAlpha
            ca.sourceAlphaBlendFactor = .one
            ca.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            blendPipeline = try device.makeRenderPipelineState(descriptor: d)
        } catch {
            print("DisplayRenderer: pipeline creation failed: \(error)")
            return nil
        }
        let sd = MTLSamplerDescriptor()
        sd.minFilter = .linear; sd.magFilter = .linear
        sd.sAddressMode = .clampToEdge; sd.tAddressMode = .clampToEdge
        linearSampler = device.makeSamplerState(descriptor: sd)!
        sd.minFilter = .nearest; sd.magFilter = .nearest
        nearestSampler = device.makeSamplerState(descriptor: sd)!
        super.init()
    }

    func setCursor(_ c: CursorImage?) {
        guard let c, c.width > 0, c.height > 0 else { cursorTexture = nil; return }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: c.width, height: c.height, mipmapped: false)
        d.usage = .shaderRead
        guard let t = device.makeTexture(descriptor: d) else { return }
        c.bgra.withUnsafeBytes { p in
            t.replace(region: MTLRegionMake2D(0, 0, c.width, c.height), mipmapLevel: 0, withBytes: p.baseAddress!, bytesPerRow: c.width * 4)
        }
        cursorTexture = t
    }

    /// Copies the dirty region of the framebuffer into the GPU texture.
    private func upload() {
        guard let fb = framebuffer else { return }
        fb.lock(); defer { fb.unlock() }
        if fbTexture == nil || fbGeneration != fb.generation {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: max(1, fb.width), height: max(1, fb.height), mipmapped: false)
            d.usage = .shaderRead
            d.storageMode = .shared
            fbTexture = device.makeTexture(descriptor: d)
            fbGeneration = fb.generation
            _ = fb.takeDirty()
            fbTexture?.replace(region: MTLRegionMake2D(0, 0, fb.width, fb.height), mipmapLevel: 0,
                               withBytes: fb.pixels, bytesPerRow: fb.width * 4)
            return
        }
        let r = fb.takeDirty()
        guard !r.isEmpty, let c = fb.clip(r), let tex = fbTexture else { return }
        fbTexture?.replace(region: MTLRegionMake2D(c.x, c.y, c.width, c.height), mipmapLevel: 0,
                           withBytes: fb.pixels + c.y * fb.width + c.x, bytesPerRow: fb.width * 4)
        _ = tex
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        upload()
        guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let cmd = queue.makeCommandBuffer(), let enc = cmd.makeRenderCommandEncoder(descriptor: pass) else { return }
        let viewport = SIMD2<Float>(Float(view.bounds.width), Float(view.bounds.height))

        if let tex = fbTexture, contentRect.width > 0 {
            var u = Uniforms(origin: SIMD2(Float(contentRect.minX), Float(contentRect.minY)),
                             size: SIMD2(Float(contentRect.width), Float(contentRect.height)), viewport: viewport)
            enc.setRenderPipelineState(opaquePipeline)
            enc.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
            enc.setFragmentTexture(tex, index: 0)
            enc.setFragmentSamplerState(smoothScaling ? linearSampler : nearestSampler, index: 0)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        if let ct = cursorTexture, let cr = cursorRect {
            var u = Uniforms(origin: SIMD2(Float(cr.minX), Float(cr.minY)),
                             size: SIMD2(Float(cr.width), Float(cr.height)), viewport: viewport)
            enc.setRenderPipelineState(blendPipeline)
            enc.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
            enc.setFragmentTexture(ct, index: 0)
            enc.setFragmentSamplerState(linearSampler, index: 0)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        enc.endEncoding()
        cmd.present(drawable)
        cmd.commit()
        onFramePresented?()
    }
}
