// SPDX-License-Identifier: AGPL-3.0-or-later
import AppKit
import Metal
import simd

/// What the shader needs for one picture. The layout matches `Params` in the shader below.
struct LensLook {
    var time: Float = 0, energy: Float = 0, spin: Float = 0, sign: Float = 0
    var tilt = SIMD2<Float>.zero
    var radius: Float = 0.89, elapsed: Float = 1
    var previous: Float = 0, hover: Float = 0, pad = SIMD2<Float>.zero
    var bands = SIMD4<Float>.zero
    var tint = LensTint.sky
}
/// Colours from the lower edge to the highlight, the darker rim and the sign inside.
struct LensTint: Equatable {
    var low: SIMD4<Float>, high: SIMD4<Float>, top: SIMD4<Float>, rim: SIMD4<Float>, ink: SIMD4<Float>
    private init(_ l: SIMD3<Float>, _ h: SIMD3<Float>, _ t: SIMD3<Float>, _ r: SIMD3<Float>, _ i: SIMD3<Float>) { low = SIMD4(l, 1); high = SIMD4(h, 1); top = SIMD4(t, 1); rim = SIMD4(r, 1); ink = SIMD4(i, 1) }
    static let sky = LensTint([0.115, 0.407, 0.976], [0.418, 0.824, 1], [0.92, 1, 1], [0.023, 0.289, 0.845], [0.009, 0.186, 0.335])
    static let amber = LensTint([0.98, 0.50, 0.07], [1, 0.76, 0.33], [1, 0.97, 0.86], [0.80, 0.33, 0.02], [0.33, 0.14, 0.01])
    static let coral = LensTint([0.93, 0.22, 0.27], [1, 0.56, 0.52], [1, 0.93, 0.92], [0.70, 0.09, 0.17], [0.34, 0.03, 0.07])
    static let mist = LensTint([0.42, 0.49, 0.60], [0.70, 0.76, 0.84], [0.95, 0.97, 1], [0.30, 0.37, 0.48], [0.20, 0.26, 0.36])
    func toward(_ b: LensTint, _ k: Float) -> LensTint {
        var c = self
        c.low += (b.low - low) * k; c.high += (b.high - high) * k; c.top += (b.top - top) * k; c.rim += (b.rim - rim) * k; c.ink += (b.ink - ink) * k
        return c
    }
}

/// A soft scalloped glass lens, lit and shaded on the graphics chip. The form comes from Noca, the predecessor of OpenSky.
final class Lens {
    static let shared = Lens()
    static let samples = 4
    let device: MTLDevice, queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState, depth: MTLDepthStencilState, mesh: MTLBuffer
    private static let around = 144, down = 64

    private init?() {
        guard let d = MTLCreateSystemDefaultDevice(), d.supportsTextureSampleCount(Self.samples), let q = d.makeCommandQueue(), let lib = try? d.makeLibrary(source: Self.code, options: nil) else { return nil }
        let p = MTLRenderPipelineDescriptor()
        p.vertexFunction = lib.makeFunction(name: "lens"); p.fragmentFunction = lib.makeFunction(name: "finish")
        p.colorAttachments[0].pixelFormat = .bgra8Unorm; p.depthAttachmentPixelFormat = .depth32Float; p.rasterSampleCount = Self.samples
        let z = MTLDepthStencilDescriptor(); z.depthCompareFunction = .less; z.isDepthWriteEnabled = true
        var m: [UInt16] = []
        for i in 0..<Self.around { for j in 0..<Self.down { let a = UInt16(i * (Self.down + 1) + j), b = a + UInt16(Self.down + 1); m += [a, b, a + 1, b, b + 1, a + 1] } }
        guard let state = try? d.makeRenderPipelineState(descriptor: p), let zs = d.makeDepthStencilState(descriptor: z), let buffer = d.makeBuffer(bytes: m, length: m.count * 2) else { return nil }
        device = d; queue = q; pipeline = state; depth = zs; mesh = buffer
    }
    func draw(_ look: LensLook, into pass: MTLRenderPassDescriptor, _ b: MTLCommandBuffer) {
        guard let e = b.makeRenderCommandEncoder(descriptor: pass) else { return }
        var l = look
        e.setRenderPipelineState(pipeline); e.setDepthStencilState(depth)
        e.setVertexBytes(&l, length: MemoryLayout<LensLook>.stride, index: 0); e.setFragmentBytes(&l, length: MemoryLayout<LensLook>.stride, index: 0)
        e.drawIndexedPrimitives(type: .triangle, indexCount: Self.around * Self.down * 6, indexType: .uint16, indexBuffer: mesh, indexBufferOffset: 0)
        e.endEncoding()
    }
    /// A texture that exists only while a frame is drawn.
    func scratch(_ f: MTLPixelFormat, _ px: Int, samples: Int = Lens.samples) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: f, width: px, height: px, mipmapped: false)
        d.textureType = samples == 1 ? .type2D : .type2DMultisample; d.sampleCount = samples; d.usage = .renderTarget; d.storageMode = samples == 1 ? .shared : .private
        return device.makeTexture(descriptor: d)
    }
    func pass(_ out: MTLTexture, _ smooth: MTLTexture?, _ depth: MTLTexture?) -> MTLRenderPassDescriptor {
        let p = MTLRenderPassDescriptor(), a = p.colorAttachments[0]!
        a.texture = smooth; a.resolveTexture = out; a.loadAction = .clear; a.clearColor = MTLClearColorMake(0, 0, 0, 0); a.storeAction = .multisampleResolve
        p.depthAttachment.texture = depth; p.depthAttachment.loadAction = .clear; p.depthAttachment.storeAction = .dontCare
        return p
    }
    /// A still picture, for the app icon and documentation.
    func image(_ look: LensLook, _ px: Int) -> CGImage? {
        guard let out = scratch(.bgra8Unorm, px, samples: 1), let b = queue.makeCommandBuffer() else { return nil }
        draw(look, into: pass(out, scratch(.bgra8Unorm, px), scratch(.depth32Float, px)), b); b.commit(); b.waitUntilCompleted()
        var bytes = [UInt8](repeating: 0, count: px * px * 4)
        out.getBytes(&bytes, bytesPerRow: px * 4, from: MTLRegionMake2D(0, 0, px, px), mipmapLevel: 0)
        guard let data = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: px, height: px, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: px * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: [.byteOrder32Little, CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue)], provider: data, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    private static let code = """
    #include <metal_stdlib>
    using namespace metal;
    constant float TAU = 6.28318530718;
    struct Params { float time, energy, spin, sign; float2 tilt; float radius, elapsed; float previous, hover; float2 pad; float4 bands; float4 low, high, top, rim, ink; };
    struct V { float4 position [[position]]; float3 n; float3 p; float2 face; };
    float2 turn(float2 p, float r) { float c = cos(r), s = sin(r); return float2(p.x*c - p.y*s, p.x*s + p.y*c); }

    // The relief grows towards the edge, so the middle stays calm.
    float3 skin(float u, float v, constant Params &w) {
        float t = w.time, e = w.energy, s = sin(v);
        float wave = .044*sin(8*u - 1.6*w.spin + .4*sin(t)) + (.017 + e*.017)*cos(5*u + .66*t) + .014*sin(3*u - t);
        float r = s*(.847 + s*s*wave);
        float settle = sin(19.*w.elapsed)*exp(-9.*w.elapsed);
        float3 p = float3(r*cos(u), r*sin(u), cos(v)*.338 + .023*sin(4*u - .65*t)*r*r);
        p.yz = turn(p.yz, .105 + .078*sin(.75*t) - .70*w.tilt.y - .25*settle);
        p.xz = turn(p.xz, -.055 + .088*sin(.6*t) - .70*w.tilt.x + .14*settle);
        return p;
    }
    vertex V lens(uint index [[vertex_id]], constant Params &w [[buffer(0)]]) {
        float u = TAU*float(index/65)/144., v = .5*TAU*(.0001 + .9998*float(index%65)/64.);
        float3 p = skin(u, v, w), du = skin(u + .003, v, w) - skin(u - .003, v, w), dv = skin(u, v + .003, w) - skin(u, v - .003, w);
        V o;
        float size = w.radius*(.987 + .036*w.energy + .009*sin(2.*w.time));
        o.position = float4(p.xy*size, .5 - .58*p.z, 1. - .13*p.z);
        o.n = normalize(cross(dv, du)); o.p = p; o.face = sin(v)*float2(cos(u), sin(u))*.847;
        return o;
    }
    float line(float2 p, float2 a, float2 b) { float2 d = b - a; return length(p - a - d*saturate(dot(p - a, d)/max(.000001, dot(d, d)))); }
    /// Distance to an arc that is centred on `mid` and reaches `half_` to both sides.
    float arc(float2 p, float r, float mid, float half_) {
        float a = atan2(p.y, p.x) - mid; a -= TAU*round(a/TAU);
        if (abs(a) <= half_) return abs(length(p) - r);
        float x = mid + (a > 0 ? half_ : -half_);
        return length(p - r*float2(cos(x), sin(x)));
    }
    float sign_(float2 q, float s, float progress, constant Params &w) {
        const float north = TAU/8.;
        if (s == 0.) return min(arc(q, .235, north + TAU/2., TAU/2. - .78) - .05, length(q - .262*float2(cos(north), sin(north))) - .072);   // rest: ring and sun
        if (s == 6.) return min(abs(length(q) - .235) - .042, length(q) - .085 - .012*sin(3.*w.time));                                          // attentive
        if (s == 7.) return arc(q, .235, north + TAU/2., TAU/2. - .78) - .05;                                                                    // muted
        if (s == 3.) {                                                                                                                         // done
            float2 a = float2(-.25, .01), b = float2(-.055, -.19), c = float2(.25, .2);
            float len = saturate(progress*3.3), d = line(q, a, mix(a, b, saturate(len/.36)));
            if (len > .36) d = min(d, line(q, b, mix(b, c, saturate((len - .36)/.64))));
            return d - .056;
        }
        if (s == 4.) return min(line(q, float2(0., -.052), float2(0., .25)) - .056, length(q + float2(0., .24)) - .064);                         // error
        if (s == 5.) {                                                                                                                         // question
            float d = arc(q - float2(0., .115), .135, TAU*.125, TAU*.375) - .05;
            d = min(d, line(q, float2(0., -.02), float2(0., -.075)) - .05);
            return min(d, length(q + float2(0., .245)) - .06);
        }
        const float h[5] = {.132, .15, .273, .195, .076};
        float amp[5] = {w.bands.z, w.bands.x, w.energy, w.bands.y, w.bands.w}, d = 2.;
        for (int i = 0; i < 5; i++) {
            float l = h[i];
            if (s == 1.) l = l*.55 + .02*sin(7.*w.time - i*1.6) + amp[i]*(.12 + .5*h[i] + .09*sin(11.*w.time + i*1.7));                             // voice
            if (s == 2.) l = .032 + .213*pow(.5 + .5*cos(w.time*6.2 - i*1.22), 2.);                                                              // thinking
            float x = float(i - 2)*.154;
            l = clamp(l, .018, .4);
            d = min(d, line(q, float2(x, -l), float2(x, l)) - .048);
        }
        return d;
    }
    fragment half4 finish(V in [[stage_in]], constant Params &w [[buffer(0)]]) {
        float3 n = normalize(in.n), p = in.p;
        float2 q = mix(p.xy, in.face, .68);
        float radius = length(in.face)/.847, angle = atan2(in.face.y, in.face.x), rim = 1. - saturate(n.z);
        float h = p.y - .22*p.x + .13*n.y;
        float3 col = mix(w.low.rgb, w.high.rgb, smoothstep(-.91, .145, h));
        col = mix(col, w.top.rgb, smoothstep(-.15, .88, h));
        col += .13*pow(saturate(dot(n, normalize(float3(-.25, .58, 1.)))), 24.);
        // Highlights travel along the curved edge.
        float fold = radius + .028*sin(5.*angle - w.time*.52) + .013*sin(9.*angle + w.spin);
        float glint = .5 + .5*cos(angle*3. + 1.1*w.spin - 2.*n.y), bevel = smoothstep(.842, .932, fold);
        col = mix(col, mix(w.low.rgb, w.high.rgb, .7), .16*bevel);
        col += float3(.16, .185, .20)*smoothstep(.875, .89, fold)*glint;
        col = mix(col, w.rim.rgb, .69*smoothstep(.37, .68, rim));
        col += .445*smoothstep(.65, .94, rim);
        col += float3(.13, .12, .09)*pow(glint, 4.)*bevel;
        float aa = max(.001, .56*length(fwidth(q))), ink = 1. - smoothstep(-aa, aa, sign_(q, w.sign, w.elapsed, w));
        if (w.sign != w.previous && w.elapsed < .15) {
            float old = 1. - smoothstep(-aa, aa, sign_(q, w.previous, 1., w));
            ink = mix(old, ink, smoothstep(0., .15, w.elapsed));
        }
        col = mix(col, w.ink.rgb, ink);
        return half4(half3(saturate(col)), 1);
    }
    """
}
