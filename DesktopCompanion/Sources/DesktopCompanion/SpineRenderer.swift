import Metal
import MetalKit
import ImageIO
import CSpine

struct SpineVertex {
    var x: Float, y: Float, u: Float, v: Float
    var r: Float, g: Float, b: Float, a: Float
}

private let shaderSource = """
#include <metal_stdlib>
using namespace metal;
struct Vtx { packed_float2 pos; packed_float2 uv; packed_float4 color; };
struct Uni { float2 scale; float2 offset; };
struct VOut { float4 position [[position]]; float2 uv; float4 color; };
vertex VOut spine_vs(uint vid [[vertex_id]], constant Vtx* v [[buffer(0)]], constant Uni& u [[buffer(1)]]) {
    VOut o;
    o.position = float4(v[vid].pos * u.scale + u.offset, 0, 1);
    o.uv = v[vid].uv;
    o.color = v[vid].color;
    return o;
}
fragment float4 spine_fs(VOut in [[stage_in]], texture2d<float> tex [[texture(0)]], sampler s [[sampler(0)]]) {
    return tex.sample(s, in.uv) * in.color;   // textures and vertex colors are premultiplied
}
"""

/// Draws a spine-c skeleton with Metal. Independent of any view so it can also render offscreen.
final class SpineRenderer: CharacterRenderer {
    let device: MTLDevice
    let character: SpineCharacter
    let queue: MTLCommandQueue
    private var pipelines: [MTLRenderPipelineState] = []
    private let sampler: MTLSamplerState
    private var textures: [UnsafeRawPointer: MTLTexture] = [:]
    private let clipper = spSkeletonClipping_create()!
    private var world = [Float](repeating: 0, count: 2048)

    private struct Batch { var page: UnsafeRawPointer; var blend: Int; var indexStart: Int; var indexCount: Int }
    var debugGeometry = false
    var dbg: [String: Int] = [:]
    private var vertices: [SpineVertex] = []
    private var indices: [UInt32] = []
    private var batches: [Batch] = []
    private struct SlotDraw { var name: UnsafePointer<CChar>; var indexStart: Int; var indexCount: Int; var blend: Int }
    private var slotDraws: [SlotDraw] = []

    /// Skeleton-space bounds of what was drawn last frame (minX, minY, maxX, maxY).
    private(set) var bounds = CGRect.zero
    /// Camera: skeleton-space point that maps to the bottom-center of the view, and pixels per unit (in points).
    let framing = FramingCamera()
    /// Lilith's atlas pages are twice the size she is drawn at, so they are halved; other models keep full resolution.
    var halfResolutionTextures = false
    /// Frame imported models on their body, ignoring far-out stray pieces (rain drops, effects).
    var robustFraming = false

    init?(device: MTLDevice, character: SpineCharacter, pixelFormat: MTLPixelFormat = .bgra8Unorm) {
        guard let queue = device.makeCommandQueue(),
              let lib = try? device.makeLibrary(source: shaderSource, options: nil) else { return nil }
        self.device = device
        self.character = character
        self.queue = queue

        let blends: [(MTLBlendFactor, MTLBlendFactor)] = [
            (.one, .oneMinusSourceAlpha),      // normal (premultiplied)
            (.one, .one),                      // additive
            (.destinationColor, .oneMinusSourceAlpha), // multiply
            (.one, .oneMinusSourceColor)       // screen
        ]
        for (src, dst) in blends {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = lib.makeFunction(name: "spine_vs")
            d.fragmentFunction = lib.makeFunction(name: "spine_fs")
            let c = d.colorAttachments[0]!
            c.pixelFormat = pixelFormat
            c.isBlendingEnabled = true
            c.sourceRGBBlendFactor = src; c.sourceAlphaBlendFactor = src
            c.destinationRGBBlendFactor = dst; c.destinationAlphaBlendFactor = dst
            guard let p = try? device.makeRenderPipelineState(descriptor: d) else { return nil }
            pipelines.append(p)
        }
        let sd = MTLSamplerDescriptor()
        sd.minFilter = .linear; sd.magFilter = .linear; sd.mipFilter = .linear
        sd.sAddressMode = .clampToEdge; sd.tAddressMode = .clampToEdge
        sd.maxAnisotropy = 4
        sampler = device.makeSamplerState(descriptor: sd)!
    }

    deinit { spSkeletonClipping_dispose(clipper) }

    // MARK: Animation

    func update(_ dt: Float) {
        framing.step(dt)
        spAnimationState_update(character.state, dt)
        _ = spAnimationState_apply(character.state, character.skeleton)
        spSkeleton_update(character.skeleton, dt)
        spSkeleton_updateWorldTransform(character.skeleton, SP_PHYSICS_UPDATE)
    }

    // MARK: Textures

    /// Loads every atlas page up front so animations never stall on first use of a page.
    func preloadTextures() {
        var page = character.atlas.pointee.pages
        while let p = page { _ = texture(for: p); page = p.pointee.next }
    }

    private func texture(for page: UnsafeMutablePointer<spAtlasPage>) -> MTLTexture? {
        let key = UnsafeRawPointer(page)
        if let t = textures[key] { return t }
        guard let cpath = page.pointee.rendererObject else { return nil }
        let path = character.directory.appendingPathComponent(String(cString: cpath.assumingMemoryBound(to: CChar.self))
            .components(separatedBy: "/").last ?? "").path
        guard let tex = loadPremultipliedTexture(path: path, sourceIsPremultiplied: page.pointee.pma != 0) else { return nil }
        textures[key] = tex
        return tex
    }

    /// The atlas PNGs are already premultiplied ("pma:true"), so the raw bytes must be uploaded untouched.
    private func loadPremultipliedTexture(path: String, sourceIsPremultiplied: Bool) -> MTLTexture? {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        var w = img.width, h = img.height
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let info = img.alphaInfo
        if img.bitsPerComponent == 8, img.bitsPerPixel == 32, info == .last || info == .premultipliedLast,
           let data = img.dataProvider?.data, let ptr = CFDataGetBytePtr(data) {
            let bpr = img.bytesPerRow
            for y in 0..<h { memcpy(&pixels[y * w * 4], ptr + y * bpr, w * 4) }
            if sourceIsPremultiplied && info == .premultipliedLast { // decoder premultiplied a second time: undo it
                for i in stride(from: 0, to: pixels.count, by: 4) {
                    let a = Float(pixels[i + 3]); if a == 0 || a == 255 { continue }
                    for c in 0..<3 { pixels[i + c] = UInt8(min(255, Float(pixels[i + c]) * 255 / a + 0.5)) }
                }
            } else if !sourceIsPremultiplied && info == .last {      // straight-alpha atlas ("pma:false"): premultiply
                for i in stride(from: 0, to: pixels.count, by: 4) {
                    let a = UInt16(pixels[i + 3]); if a == 255 { continue }
                    for c in 0..<3 { pixels[i + c] = UInt8((UInt16(pixels[i + c]) * a + 127) / 255) }
                }
            }
        } else {
            // Unusual encoding: fall back to a CG redraw (colors may be premultiplied twice).
            let cs = CGColorSpaceCreateDeviceRGB()
            guard let ctx = CGContext(data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        // Atlas pages are 2x the size the character is ever drawn at, so keep half resolution (4x less memory).
        if halfResolutionTextures, ProcessInfo.processInfo.environment["COMPANION_FULLRES"] == nil, w >= 512, h >= 512 {
            let nw = w / 2, nh = h / 2
            var small = [UInt8](repeating: 0, count: nw * nh * 4)
            pixels.withUnsafeBufferPointer { src in
                small.withUnsafeMutableBufferPointer { dst in
                    for y in 0..<nh {
                        for x in 0..<nw {
                            let i00 = (2 * y * w + 2 * x) * 4, i01 = i00 + 4, i10 = i00 + w * 4, i11 = i10 + 4
                            for c in 0..<4 {
                                let sum = Int(src[i00 + c]) + Int(src[i01 + c]) + Int(src[i10 + c]) + Int(src[i11 + c])
                                dst[(y * nw + x) * 4 + c] = UInt8((sum + 2) >> 2)
                            }
                        }
                    }
                }
            }
            pixels = small; w = nw; h = nh
        }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: w, height: h, mipmapped: true)
        d.usage = .shaderRead
        guard let tex = device.makeTexture(descriptor: d) else { return nil }
        tex.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: pixels, bytesPerRow: w * 4)
        if let cb = queue.makeCommandBuffer(), let blit = cb.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: tex); blit.endEncoding(); cb.commit(); cb.waitUntilCompleted()
        }
        return tex
    }

    // MARK: Geometry

    private func buildGeometry() {
        vertices.removeAll(keepingCapacity: true)
        indices.removeAll(keepingCapacity: true)
        batches.removeAll(keepingCapacity: true)
        slotDraws.removeAll(keepingCapacity: true)
        var minX = Float.greatestFiniteMagnitude, minY = minX, maxX = -minX, maxY = -minX

        let skel = character.skeleton
        let sc = skel.pointee.color
        let regionTris: [UInt16] = [0, 1, 2, 2, 3, 0]

        for i in 0..<Int(skel.pointee.slotsCount) {
            guard let slot = skel.pointee.drawOrder[i] else { continue }
            defer { spSkeletonClipping_clipEnd(clipper, slot) }   // must run for every slot, even empty ones
            guard slot.pointee.bone.pointee.active != 0, let att = slot.pointee.attachment else { continue }

            var vcount = 0
            var tcount = 0
            var color: spColor
            var rendererObject: UnsafeMutableRawPointer?
            var ownedUV: [Float] = [], ownedTris: [UInt16] = []

            switch att.pointee.type {
            case SP_ATTACHMENT_CLIPPING:
                let clip = UnsafeMutableRawPointer(att).assumingMemoryBound(to: spClippingAttachment.self)
                _ = spSkeletonClipping_clipStart(clipper, slot, clip)
                continue
            case SP_ATTACHMENT_REGION:
                let r = UnsafeMutableRawPointer(att).assumingMemoryBound(to: spRegionAttachment.self)
                if r.pointee.sequence != nil { continue }
                spRegionAttachment_computeWorldVertices(r, slot, &world, 0, 2)
                vcount = 4
                ownedUV = withUnsafePointer(to: &r.pointee.uvs) { $0.withMemoryRebound(to: Float.self, capacity: 8) { Array(UnsafeBufferPointer(start: $0, count: 8)) } }
                ownedTris = regionTris
                color = r.pointee.color
                rendererObject = r.pointee.rendererObject
                tcount = 6
            case SP_ATTACHMENT_MESH:
                let m = UnsafeMutableRawPointer(att).assumingMemoryBound(to: spMeshAttachment.self)
                if m.pointee.sequence != nil { continue }
                let len = Int(m.pointee.super.worldVerticesLength)
                if world.count < len { world = [Float](repeating: 0, count: len * 2) }
                spVertexAttachment_computeWorldVertices(&m.pointee.super, slot, 0, Int32(len), &world, 0, 2)
                vcount = len / 2
                ownedUV = Array(UnsafeBufferPointer(start: m.pointee.uvs, count: len))
                tcount = Int(m.pointee.trianglesCount)
                ownedTris = Array(UnsafeBufferPointer(start: m.pointee.triangles, count: tcount))
                color = m.pointee.color
                rendererObject = m.pointee.rendererObject
            default:
                continue
            }

            let a = sc.a * slot.pointee.color.a * color.a
            guard a > 0, let ro = rendererObject else { continue }
            let atlasRegion = ro.assumingMemoryBound(to: spAtlasRegion.self)
            guard let page = atlasRegion.pointee.page else { continue }
            let pageKey = UnsafeRawPointer(page)

            let r = sc.r * slot.pointee.color.r * color.r * a
            let g = sc.g * slot.pointee.color.g * color.g * a
            let b = sc.b * slot.pointee.color.b * color.b * a
            let blend = Int(slot.pointee.data.pointee.blendMode.rawValue)
            let base = UInt32(vertices.count)
            let startIndex = indices.count

            if spSkeletonClipping_isClipping(clipper) != 0 {
                spSkeletonClipping_clipTriangles(clipper, &world, Int32(vcount * 2), &ownedTris, Int32(tcount), &ownedUV, 2)
                let cv = clipper.pointee.clippedVertices.pointee, cu = clipper.pointee.clippedUVs.pointee, ct = clipper.pointee.clippedTriangles.pointee
                let n = Int(cv.size) / 2
                for k in 0..<n {
                    let x = cv.items[k * 2], y = cv.items[k * 2 + 1]
                    vertices.append(SpineVertex(x: x, y: y, u: cu.items[k * 2], v: cu.items[k * 2 + 1], r: r, g: g, b: b, a: a))
                    minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                }
                for k in 0..<Int(ct.size) { indices.append(base + UInt32(ct.items[k])) }
            } else {
                for k in 0..<vcount {
                    let x = world[k * 2], y = world[k * 2 + 1]
                    vertices.append(SpineVertex(x: x, y: y, u: ownedUV[k * 2], v: ownedUV[k * 2 + 1], r: r, g: g, b: b, a: a))
                    minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                }
                for t in ownedTris { indices.append(base + UInt32(t)) }
            }

            let count = indices.count - startIndex
            guard count > 0 else { continue }
            slotDraws.append(SlotDraw(name: slot.pointee.data.pointee.name, indexStart: startIndex, indexCount: count, blend: blend))
            if var last = batches.last, last.page == pageKey, last.blend == blend {
                last.indexCount += count; batches[batches.count - 1] = last
            } else {
                batches.append(Batch(page: pageKey, blend: blend, indexStart: startIndex, indexCount: count))
            }
        }
        spSkeletonClipping_clipEnd2(clipper)
        if minX <= maxX { bounds = CGRect(x: Double(minX), y: Double(minY), width: Double(maxX - minX), height: Double(maxY - minY)) }
    }

    // MARK: Drawing

    /// Encodes the skeleton into `encoder`. `viewSize` is in points; the camera maps skeleton units to points.
    func draw(encoder: MTLRenderCommandEncoder, viewSize: CGSize) {
        buildGeometry()
        guard !vertices.isEmpty,
              let vb = device.makeBuffer(bytes: vertices, length: vertices.count * MemoryLayout<SpineVertex>.stride, options: .storageModeShared),
              let ib = device.makeBuffer(bytes: indices, length: indices.count * 4, options: .storageModeShared) else { return }

        var uniforms = framing.uniforms(viewSize: viewSize)
        encoder.setVertexBuffer(vb, offset: 0, index: 0)
        encoder.setVertexBytes(&uniforms, length: 16, index: 1)
        encoder.setFragmentSamplerState(sampler, index: 0)
        var lastBlend = -1
        for batch in batches {
            if batch.blend != lastBlend { encoder.setRenderPipelineState(pipelines[min(batch.blend, 3)]); lastBlend = batch.blend }
            guard let tex = texture(for: UnsafeMutablePointer(mutating: batch.page.assumingMemoryBound(to: spAtlasPage.self))) else { continue }
            encoder.setFragmentTexture(tex, index: 0)
            encoder.drawIndexedPrimitives(type: .triangle, indexCount: batch.indexCount, indexType: .uint32,
                                          indexBuffer: ib, indexBufferOffset: batch.indexStart * 4)
        }
    }

    // MARK: Camera framing

    /// Frames the camera around the current pose immediately (used once at start-up and by --snapshot).
    func frameCamera(viewSize: CGSize) {
        buildGeometry()
        guard bounds.width > 0 else { return }
        framing.frame(robustFraming ? trimmedBounds() : bounds, viewSize: viewSize)
    }

    /// Bounds without the outermost 2 % of vertices on the sides and top (0.2 % at the bottom, so feet stay in), padded.
    private func trimmedBounds() -> CGRect {
        guard vertices.count > 50 else { return bounds }
        let xs = vertices.map(\.x).sorted(), ys = vertices.map(\.y).sorted()
        let n = xs.count, side = n / 50, foot = n / 500
        let minX = xs[side], maxX = xs[n - 1 - side], minY = ys[foot], maxY = ys[n - 1 - side]
        let r = CGRect(x: CGFloat(minX), y: CGFloat(minY), width: CGFloat(maxX - minX), height: CGFloat(maxY - minY))
        let padded = r.insetBy(dx: -r.width * 0.06, dy: 0)
        return CGRect(x: padded.minX, y: r.minY, width: padded.width, height: r.height * 1.06)
    }

    func encode(into commandBuffer: MTLCommandBuffer, pass: MTLRenderPassDescriptor, viewSize: CGSize) {
        guard let enc = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        draw(encoder: enc, viewSize: viewSize)
        enc.endEncoding()
    }

    /// Where the character currently is inside a view of `viewSize` (points, origin bottom-left).
    func screenRect(viewSize: CGSize) -> CGRect {
        let s = CGFloat(camera.scale)
        return CGRect(x: (bounds.minX - CGFloat(camera.centerX)) * s + viewSize.width / 2,
                      y: (bounds.minY - CGFloat(camera.bottomY)) * s + viewSize.height * 0.02,
                      width: bounds.width * s, height: bounds.height * s)
    }

    // MARK: Hit testing

    /// Topmost slot under the point (its name, e.g. "front_Lhair_a") and the point in skeleton space.
    func touchTarget(viewPoint: CGPoint, viewSize: CGSize) -> (name: String?, point: CGPoint)? {
        let p = framing.modelPoint(view: viewPoint, viewSize: viewSize)
        let px = Float(p.x), py = Float(p.y)
        for d in slotDraws.reversed() where d.blend == 0 {
            var i = d.indexStart
            while i + 2 < d.indexStart + d.indexCount {
                let a = vertices[Int(indices[i])], b = vertices[Int(indices[i + 1])], c = vertices[Int(indices[i + 2])]
                i += 3
                if a.a < 0.3 { continue }
                let d1 = (px - b.x) * (a.y - b.y) - (a.x - b.x) * (py - b.y)
                let d2 = (px - c.x) * (b.y - c.y) - (b.x - c.x) * (py - c.y)
                let d3 = (px - a.x) * (c.y - a.y) - (c.x - a.x) * (py - a.y)
                if !((d1 < 0 || d2 < 0 || d3 < 0) && (d1 > 0 || d2 > 0 || d3 > 0)) { return (String(cString: d.name), p) }
            }
        }
        return nil
    }

    /// True if `viewPoint` (points, origin bottom-left) lies on a visible, normally-blended triangle of the last drawn frame.
    func hitTest(viewPoint: CGPoint, viewSize: CGSize) -> Bool {
        let s = CGFloat(camera.scale)
        guard s > 0 else { return false }
        let px = Float((viewPoint.x - viewSize.width / 2) / s) + camera.centerX
        let py = Float((viewPoint.y - viewSize.height * 0.02) / s) + camera.bottomY
        for batch in batches where batch.blend == 0 {
            var i = batch.indexStart
            let end = batch.indexStart + batch.indexCount
            while i + 2 < end {
                let a = vertices[Int(indices[i])], b = vertices[Int(indices[i + 1])], c = vertices[Int(indices[i + 2])]
                i += 3
                if a.a < 0.3 { continue }
                let d1 = (px - b.x) * (a.y - b.y) - (a.x - b.x) * (py - b.y)
                let d2 = (px - c.x) * (b.y - c.y) - (b.x - c.x) * (py - c.y)
                let d3 = (px - a.x) * (c.y - a.y) - (c.x - a.x) * (py - a.y)
                if !((d1 < 0 || d2 < 0 || d3 < 0) && (d1 > 0 || d2 > 0 || d3 > 0)) { return true }
            }
        }
        return false
    }

}
