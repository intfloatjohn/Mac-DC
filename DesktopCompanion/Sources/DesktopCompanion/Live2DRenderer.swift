#if canImport(CLive2D)
import Metal
import ImageIO
import CoreGraphics
import CLive2D

private let live2DShaders = """
#include <metal_stdlib>
using namespace metal;
struct Vtx { packed_float2 pos; packed_float2 uv; };
struct Uni { float2 scale; float2 offset; };
struct VOut { float4 position [[position]]; float2 uv; };
struct Draw { float4 multiply; float4 screen; float4 modelColor; float opacity; int maskLayer; int inverted; int pad; };

vertex VOut l2d_vs(uint vid [[vertex_id]], constant Vtx* v [[buffer(0)]], constant Uni& u [[buffer(1)]]) {
    VOut o;
    o.position = float4(v[vid].pos * u.scale + u.offset, 0, 1);
    o.uv = v[vid].uv;
    return o;
}

// Textures are premultiplied on load. Multiply/screen colours apply to straight colour, as in Cubism.
fragment float4 l2d_fs(VOut in [[stage_in]], texture2d<float> tex [[texture(0)]],
                       texture2d_array<float> masks [[texture(1)]], sampler s [[sampler(0)]], constant Draw& d [[buffer(0)]]) {
    float4 t = tex.sample(s, in.uv);
    float3 rgb = t.a > 0.0001 ? t.rgb / t.a : float3(0);
    rgb *= d.multiply.rgb;
    rgb = rgb + d.screen.rgb - rgb * d.screen.rgb;
    float a = t.a * d.opacity * d.modelColor.a;
    if (d.maskLayer >= 0) {
        float m = masks.read(uint2(in.position.xy), uint(d.maskLayer)).r;
        if (d.inverted != 0) m = 1.0 - m;
        a *= m;
    }
    return float4(rgb * d.modelColor.rgb * a, a);
}

// Mask pass: coverage = texture alpha, accumulated additively into an r8 layer.
fragment float4 l2d_mask_fs(VOut in [[stage_in]], texture2d<float> tex [[texture(0)]], sampler s [[sampler(0)]]) {
    return float4(tex.sample(s, in.uv).a, 0, 0, 1);
}
"""

private struct DrawUniforms {
    var multiply: SIMD4<Float>
    var screen: SIMD4<Float>
    var modelColor: SIMD4<Float>
    var opacity: Float
    var maskLayer: Int32
    var inverted: Int32
    var pad: Int32 = 0
}

/// Renders a Live2D Cubism model (via the CLive2D wrapper) with Metal, including clipping masks.
final class Live2DRenderer: CharacterRenderer {
    let device: MTLDevice
    let queue: MTLCommandQueue
    let framing = FramingCamera()
    let model: OpaquePointer
    private(set) var bounds = CGRect.zero
    /// Multiplied into every pixel: rgb = daylight tint, a = fade.
    var modelColor = SIMD4<Float>(1, 1, 1, 1)

    private var textures: [MTLTexture?] = []
    private var pipelines: [MTLRenderPipelineState] = []   // normal, additive, multiplicative
    private var maskPipeline: MTLRenderPipelineState!
    private let sampler: MTLSamplerState
    private var maskTexture: MTLTexture?
    private let dummyMask: MTLTexture

    // Per-frame geometry (all drawables), kept for hit testing.
    private struct Item { var vStart: Int; var iStart: Int; var iCount: Int }
    private var vertices: [Float] = []        // x, y, u, v
    private var indices: [UInt32] = []
    private var items: [Item] = []
    private var order: [Int] = []
    private var visible: [Bool] = []

    init?(device: MTLDevice, modelPath: String) {
        guard let m = l2d_load(modelPath) else { return nil }
        guard let queue = device.makeCommandQueue(),
              let lib = try? device.makeLibrary(source: live2DShaders, options: nil) else { l2d_free(m); return nil }
        self.device = device
        self.queue = queue
        self.model = m

        let blends: [(MTLBlendFactor, MTLBlendFactor)] = [(.one, .oneMinusSourceAlpha), (.one, .one), (.destinationColor, .oneMinusSourceAlpha)]
        for (src, dst) in blends {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = lib.makeFunction(name: "l2d_vs")
            d.fragmentFunction = lib.makeFunction(name: "l2d_fs")
            let c = d.colorAttachments[0]!
            c.pixelFormat = .bgra8Unorm
            c.isBlendingEnabled = true
            c.sourceRGBBlendFactor = src; c.sourceAlphaBlendFactor = src
            c.destinationRGBBlendFactor = dst; c.destinationAlphaBlendFactor = dst
            guard let p = try? device.makeRenderPipelineState(descriptor: d) else { l2d_free(m); return nil }
            pipelines.append(p)
        }
        let md = MTLRenderPipelineDescriptor()
        md.vertexFunction = lib.makeFunction(name: "l2d_vs")
        md.fragmentFunction = lib.makeFunction(name: "l2d_mask_fs")
        md.colorAttachments[0].pixelFormat = .r8Unorm
        md.colorAttachments[0].isBlendingEnabled = true
        md.colorAttachments[0].sourceRGBBlendFactor = .one
        md.colorAttachments[0].destinationRGBBlendFactor = .one
        guard let mp = try? device.makeRenderPipelineState(descriptor: md) else { l2d_free(m); return nil }
        maskPipeline = mp

        let sd = MTLSamplerDescriptor()
        sd.minFilter = .linear; sd.magFilter = .linear; sd.mipFilter = .linear
        sd.sAddressMode = .clampToEdge; sd.tAddressMode = .clampToEdge
        sd.maxAnisotropy = 4
        sampler = device.makeSamplerState(descriptor: sd)!

        let dd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: 1, height: 1, mipmapped: false)
        dd.textureType = .type2DArray
        dd.arrayLength = 1
        dummyMask = device.makeTexture(descriptor: dd)!

        for i in 0..<Int(l2d_texture_count(m)) {
            textures.append(Self.loadTexture(device: device, queue: queue, path: String(cString: l2d_texture_path(m, Int32(i)))))
        }
        l2d_update(m, 0)
    }

    deinit { l2d_free(model) }

    func preloadTextures() {}   // all loaded in init

    /// Live2D textures are straight-alpha PNGs; drawing them into a premultiplied context premultiplies them.
    private static func loadTexture(device: MTLDevice, queue: MTLCommandQueue, path: String) -> MTLTexture? {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        let w = img.width, h = img.height
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: w, height: h, mipmapped: true)
        d.usage = .shaderRead
        guard let tex = device.makeTexture(descriptor: d) else { return nil }
        tex.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: pixels, bytesPerRow: w * 4)
        if let cb = queue.makeCommandBuffer(), let blit = cb.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: tex); blit.endEncoding(); cb.commit(); cb.waitUntilCompleted()
        }
        return tex
    }

    // MARK: Animation

    func update(_ dt: Float) {
        framing.step(dt)
        l2d_update(model, dt)
    }

    // MARK: Geometry

    private func buildGeometry() {
        let n = Int(l2d_drawable_count(model))
        let orders = l2d_render_orders(model)!, dyn = l2d_dynamic_flags(model)!, opac = l2d_opacities(model)!
        let vcounts = l2d_vertex_counts(model)!, icounts = l2d_index_counts(model)!
        vertices.removeAll(keepingCapacity: true)
        indices.removeAll(keepingCapacity: true)
        items.removeAll(keepingCapacity: true)
        visible = (0..<n).map { (dyn[$0] & 1) != 0 && opac[$0] > 0.001 }
        order = (0..<n).sorted { orders[$0] < orders[$1] }
        var minX = Float.greatestFiniteMagnitude, minY = minX, maxX = -minX, maxY = -minX

        for d in 0..<n {
            let vc = Int(vcounts[d]), ic = Int(icounts[d])
            let start = vertices.count / 4, istart = indices.count
            if vc > 0, let pos = l2d_vertex_positions(model, Int32(d)), let uv = l2d_vertex_uvs(model, Int32(d)) {
                for k in 0..<vc {
                    let x = pos[k * 2], y = pos[k * 2 + 1]
                    vertices.append(x); vertices.append(y)
                    vertices.append(uv[k * 2]); vertices.append(1 - uv[k * 2 + 1])   // Cubism UVs are bottom-up
                    if visible[d] { minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y) }
                }
            }
            if ic > 0, let idx = l2d_indices(model, Int32(d)) {
                for k in 0..<ic { indices.append(UInt32(start) + UInt32(idx[k])) }
            }
            items.append(Item(vStart: start, iStart: istart, iCount: ic))
        }
        if minX <= maxX { bounds = CGRect(x: Double(minX), y: Double(minY), width: Double(maxX - minX), height: Double(maxY - minY)) }
    }

    func frameCamera(viewSize: CGSize) {
        buildGeometry()
        guard bounds.width > 0 else { return }
        framing.frame(bounds, viewSize: viewSize)
    }

    // MARK: Drawing

    func encode(into cb: MTLCommandBuffer, pass: MTLRenderPassDescriptor, viewSize: CGSize) {
        buildGeometry()
        guard let target = pass.colorAttachments[0].texture, !indices.isEmpty,
              let vb = device.makeBuffer(bytes: vertices, length: vertices.count * 4, options: .storageModeShared),
              let ib = device.makeBuffer(bytes: indices, length: indices.count * 4, options: .storageModeShared) else {
            cb.makeRenderCommandEncoder(descriptor: pass)?.endEncoding()
            return
        }
        var uniforms = framing.uniforms(viewSize: viewSize)
        let flags = l2d_constant_flags(model)!, opac = l2d_opacities(model)!, texIdx = l2d_texture_indices(model)!
        let maskCounts = l2d_mask_counts(model)!

        // 1. One mask layer per distinct set of masks used by a visible drawable.
        var layerOf: [String: Int] = [:]
        var layers: [[Int]] = []
        var drawLayer = [Int](repeating: -1, count: items.count)
        for d in order where visible[d] && maskCounts[d] > 0 {
            guard let mp = l2d_masks(model, Int32(d)) else { continue }
            let set = (0..<Int(maskCounts[d])).map { Int(mp[$0]) }.filter { $0 >= 0 }.sorted()
            guard !set.isEmpty else { continue }
            let key = set.map(String.init).joined(separator: ",")
            if let l = layerOf[key] { drawLayer[d] = l } else { layerOf[key] = layers.count; drawLayer[d] = layers.count; layers.append(set) }
        }
        var masks = dummyMask
        if !layers.isEmpty, let mt = maskTexture(width: target.width, height: target.height, layers: layers.count) {
            masks = mt
            for (l, set) in layers.enumerated() {
                let mpd = MTLRenderPassDescriptor()
                mpd.colorAttachments[0].texture = mt
                mpd.colorAttachments[0].slice = l
                mpd.colorAttachments[0].loadAction = .clear
                mpd.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
                mpd.colorAttachments[0].storeAction = .store
                guard let enc = cb.makeRenderCommandEncoder(descriptor: mpd) else { continue }
                enc.setRenderPipelineState(maskPipeline)
                enc.setVertexBuffer(vb, offset: 0, index: 0)
                enc.setVertexBytes(&uniforms, length: 16, index: 1)
                enc.setFragmentSamplerState(sampler, index: 0)
                for m in set where m < items.count && items[m].iCount > 0 {
                    guard let tex = texture(Int(texIdx[m])) else { continue }
                    enc.setFragmentTexture(tex, index: 0)
                    enc.drawIndexedPrimitives(type: .triangle, indexCount: items[m].iCount, indexType: .uint32,
                                              indexBuffer: ib, indexBufferOffset: items[m].iStart * 4)
                }
                enc.endEncoding()
            }
        }

        // 2. The model, back to front.
        guard let enc = cb.makeRenderCommandEncoder(descriptor: pass) else { return }
        enc.setVertexBuffer(vb, offset: 0, index: 0)
        enc.setVertexBytes(&uniforms, length: 16, index: 1)
        enc.setFragmentSamplerState(sampler, index: 0)
        enc.setFragmentTexture(masks, index: 1)
        var lastPipeline = -1
        for d in order where visible[d] && items[d].iCount > 0 {
            guard let tex = texture(Int(texIdx[d])) else { continue }
            let f = flags[d]
            let p = (f & 1) != 0 ? 1 : (f & 2) != 0 ? 2 : 0
            if p != lastPipeline { enc.setRenderPipelineState(pipelines[p]); lastPipeline = p }
            let mul = l2d_multiply_color(model, Int32(d))!, scr = l2d_screen_color(model, Int32(d))!
            var u = DrawUniforms(multiply: SIMD4(mul[0], mul[1], mul[2], mul[3]), screen: SIMD4(scr[0], scr[1], scr[2], scr[3]),
                                 modelColor: modelColor, opacity: opac[d],
                                 maskLayer: Int32(drawLayer[d]), inverted: (f & 8) != 0 ? 1 : 0)
            if maskCounts[d] > 0 && drawLayer[d] < 0 { continue }   // masked but its masks are missing
            enc.setFragmentBytes(&u, length: MemoryLayout<DrawUniforms>.stride, index: 0)
            enc.setFragmentTexture(tex, index: 0)
            enc.drawIndexedPrimitives(type: .triangle, indexCount: items[d].iCount, indexType: .uint32,
                                      indexBuffer: ib, indexBufferOffset: items[d].iStart * 4)
        }
        enc.endEncoding()
    }

    private func texture(_ i: Int) -> MTLTexture? { i >= 0 && i < textures.count ? textures[i] : nil }

    private func maskTexture(width: Int, height: Int, layers: Int) -> MTLTexture? {
        if let t = maskTexture, t.width == width, t.height == height, t.arrayLength >= layers { return t }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: width, height: height, mipmapped: false)
        d.textureType = .type2DArray
        d.arrayLength = max(layers, maskTexture?.arrayLength ?? 0)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .private
        maskTexture = device.makeTexture(descriptor: d)
        return maskTexture
    }

    // MARK: Hit testing

    func hitTest(viewPoint: CGPoint, viewSize: CGSize) -> Bool {
        let p = framing.modelPoint(view: viewPoint, viewSize: viewSize)
        guard bounds.contains(p) else { return false }
        let px = Float(p.x), py = Float(p.y)
        let flags = l2d_constant_flags(model)!, opac = l2d_opacities(model)!
        for d in order where visible[d] && opac[d] > 0.5 && (flags[d] & 3) == 0 && d < items.count {
            let it = items[d]
            var i = it.iStart
            while i + 2 < it.iStart + it.iCount {
                let a = Int(indices[i]) * 4, b = Int(indices[i + 1]) * 4, c = Int(indices[i + 2]) * 4
                i += 3
                let ax = vertices[a], ay = vertices[a + 1], bx = vertices[b], by = vertices[b + 1], cx = vertices[c], cy = vertices[c + 1]
                let d1 = (px - bx) * (ay - by) - (ax - bx) * (py - by)
                let d2 = (px - cx) * (by - cy) - (bx - cx) * (py - cy)
                let d3 = (px - ax) * (cy - ay) - (cx - ax) * (py - ay)
                if !((d1 < 0 || d2 < 0 || d3 < 0) && (d1 > 0 || d2 > 0 || d3 > 0)) { return true }
            }
        }
        return false
    }

    /// Nil if the point misses the model; otherwise a hit-area name when one meaningfully names the spot.
    func touchTarget(viewPoint: CGPoint, viewSize: CGSize) -> (name: String?, point: CGPoint)? {
        guard hitTest(viewPoint: viewPoint, viewSize: viewSize) else { return nil }
        let p = framing.modelPoint(view: viewPoint, viewSize: viewSize)
        for i in 0..<Int(l2d_hit_area_count(model)) {
            let name = String(cString: l2d_hit_area_name(model, Int32(i)))
            let d = Int(l2d_hit_area_drawable(model, Int32(i)))
            guard d >= 0, d < items.count, !name.lowercased().contains("body") else { continue }
            let it = items[d]
            var r = CGRect.null
            for k in stride(from: it.iStart, to: it.iStart + it.iCount, by: 1) {
                let v = Int(indices[k]) * 4
                r = r.union(CGRect(x: CGFloat(vertices[v]), y: CGFloat(vertices[v + 1]), width: 0, height: 0))
            }
            if r.insetBy(dx: -r.width * 0.05, dy: -r.height * 0.05).contains(p) { return (name, p) }
        }
        return (nil, p)
    }

    // MARK: Body regions (works without hit areas or readable part names)

    private struct Regions { var head: Set<Int>; var faceRect: CGRect; var chinY: CGFloat; var midX: CGFloat }
    private var regions: Regions?

    /// Finds the head by turning it (ParamAngleX/Y: everything that moves is head, hair, face, ornaments), and the
    /// face by blinking and opening the mouth (eyes, brows, mouth). Done once, on the standing pose.
    private func probeRegions() -> Regions? {
        func snapshot() -> [[Float]] {
            buildGeometry()
            return items.map { it in Array(vertices[(it.vStart * 4)..<min(vertices.count, (it.vStart + (it.iCount > 0 ? 1 : 0)) * 4 + 4 * maxVertex(it))]) }
        }
        func changed(_ a: [[Float]], _ b: [[Float]], threshold: Float) -> Set<Int> {
            var out = Set<Int>()
            for d in 0..<min(a.count, b.count) where visible.indices.contains(d) && visible[d] && a[d].count == b[d].count {
                var m: Float = 0
                for k in stride(from: 0, to: a[d].count, by: 4) { m = max(m, abs(a[d][k] - b[d][k]) + abs(a[d][k + 1] - b[d][k + 1])) }
                if m > threshold { out.insert(d) }
            }
            return out
        }
        l2d_clear_offsets(model); l2d_update(model, 0)
        let base = snapshot()
        guard bounds.height > 0 else { return nil }
        let eps = Float(bounds.height) * 0.002
        l2d_add_offset(model, "ParamAngleX", 30); l2d_add_offset(model, "ParamAngleY", 30); l2d_update(model, 0)
        let head = changed(base, snapshot(), threshold: eps)
        l2d_clear_offsets(model)
        l2d_add_offset(model, "ParamEyeLOpen", -1); l2d_add_offset(model, "ParamEyeROpen", -1); l2d_add_offset(model, "ParamMouthOpenY", 1)
        l2d_update(model, 0)
        let features = changed(base, snapshot(), threshold: eps)
        l2d_clear_offsets(model); l2d_update(model, 0); buildGeometry()
        guard !head.isEmpty else { return nil }
        func rect(_ set: Set<Int>) -> CGRect {
            var r = CGRect.null
            for d in set where d < items.count {
                let it = items[d]
                for k in stride(from: it.iStart, to: it.iStart + it.iCount, by: 1) {
                    let v = Int(indices[k]) * 4
                    r = r.union(CGRect(x: CGFloat(vertices[v]), y: CGFloat(vertices[v + 1]), width: 0, height: 0))
                }
            }
            return r
        }
        let headRect = rect(head)
        var face = rect(features.intersection(head))
        if face.isNull || face.width <= 0 { face = headRect.insetBy(dx: headRect.width * 0.25, dy: headRect.height * 0.25) }
        // Features (eyes, brows, mouth) sit inside the face: widen to cheeks and chin.
        face = face.insetBy(dx: -face.width * 0.25, dy: -face.height * 0.35)
        face = CGRect(x: face.minX, y: face.minY - face.height * 0.3, width: face.width, height: face.height * 1.3)   // down to the chin
        return Regions(head: head, faceRect: face, chinY: min(face.minY, headRect.minY + headRect.height * 0.15), midX: headRect.midX)
    }

    private func maxVertex(_ it: Item) -> Int {
        var m = 0
        for k in stride(from: it.iStart, to: it.iStart + it.iCount, by: 1) { m = max(m, Int(indices[k]) - it.vStart) }
        return m
    }

    func bodyPart(at viewPoint: CGPoint, viewSize: CGSize, figure: CGRect) -> BodyPart? {
        guard hitTest(viewPoint: viewPoint, viewSize: viewSize) else { return nil }
        if regions == nil { regions = probeRegions() }
        let p = framing.modelPoint(view: viewPoint, viewSize: viewSize)
        guard let r = regions else { return BodyPart.classify(name: nil, point: p, figure: figure) }
        // Topmost drawable under the point.
        let px = Float(p.x), py = Float(p.y)
        let opac = l2d_opacities(model)!
        var top: Int?
        search: for d in order.reversed() where visible[d] && opac[d] > 0.3 && d < items.count {
            let it = items[d]
            var i = it.iStart
            while i + 2 < it.iStart + it.iCount {
                let a = Int(indices[i]) * 4, b = Int(indices[i + 1]) * 4, c = Int(indices[i + 2]) * 4
                i += 3
                let d1 = (px - vertices[b]) * (vertices[a + 1] - vertices[b + 1]) - (vertices[a] - vertices[b]) * (py - vertices[b + 1])
                let d2 = (px - vertices[c]) * (vertices[b + 1] - vertices[c + 1]) - (vertices[b] - vertices[c]) * (py - vertices[c + 1])
                let d3 = (px - vertices[a]) * (vertices[c + 1] - vertices[a + 1]) - (vertices[c] - vertices[a]) * (py - vertices[a + 1])
                if !((d1 < 0 || d2 < 0 || d3 < 0) && (d1 > 0 || d2 > 0 || d3 > 0)) { top = d; break search }
            }
        }
        if let t = top, r.head.contains(t) {
            return r.faceRect.contains(p) ? .face : .head
        }
        if r.faceRect.contains(p) { return .face }
        if p.y >= r.chinY { return .head }                 // head-level pieces that don't turn with it (ornaments)
        // Below the chin, in proportion to the distance chin → feet (works for big-headed chibi models too).
        let below = r.chinY - figure.minY
        guard below > 0 else { return .chest }
        let f = (r.chinY - p.y) / below                    // 0 at the chin, 1 at the feet
        let side = abs(p.x - r.midX) > figure.width * 0.2
        switch f {
        case ..<0.33: return side ? .hand : .chest
        case ..<0.58: return side ? .hand : .skirt
        default: return .leg
        }
    }

    // MARK: Model info for the director

    var motionGroups: [(name: String, count: Int)] {
        (0..<Int(l2d_motion_group_count(model))).map { i in
            let n = String(cString: l2d_motion_group_name(model, Int32(i)))
            return (n, Int(l2d_motion_count(model, n)))
        }
    }

    typealias Parameter = Live2DRendererParameter
    var parameters: [Parameter] {
        (0..<Int(l2d_parameter_count(model))).map { i in
            Parameter(id: String(cString: l2d_parameter_id(model, Int32(i))), min: l2d_parameter_min(model, Int32(i)),
                      max: l2d_parameter_max(model, Int32(i)), def: l2d_parameter_default(model, Int32(i)))
        }
    }

    var expressionNames: [String] {
        (0..<Int(l2d_expression_count(model))).map { String(cString: l2d_expression_name(model, Int32($0))) }
    }
}
#endif
