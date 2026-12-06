import Metal
import CoreGraphics
import Foundation

/// Draws one character with Metal. Implemented by SpineRenderer and Live2DRenderer.
protocol CharacterRenderer: AnyObject {
    var device: MTLDevice { get }
    var queue: MTLCommandQueue { get }
    var framing: FramingCamera { get }
    /// Model-space bounds of what was drawn last frame.
    var bounds: CGRect { get }
    func update(_ dt: Float)
    /// Encodes the character (and any offscreen passes it needs) using `pass` as the final target.
    func encode(into commandBuffer: MTLCommandBuffer, pass: MTLRenderPassDescriptor, viewSize: CGSize)
    func hitTest(viewPoint: CGPoint, viewSize: CGSize) -> Bool
    /// What is under a view point: nil if nothing; otherwise the slot / hit-area name (if meaningful) and the model point.
    func touchTarget(viewPoint: CGPoint, viewSize: CGSize) -> (name: String?, point: CGPoint)?
    /// Which body part is under a view point (nil = not on the character).
    func bodyPart(at viewPoint: CGPoint, viewSize: CGSize, figure: CGRect) -> BodyPart?
    /// Measures the current pose and frames the camera on it immediately.
    func frameCamera(viewSize: CGSize)
    func preloadTextures()
}

extension CharacterRenderer {
    func bodyPart(at viewPoint: CGPoint, viewSize: CGSize, figure: CGRect) -> BodyPart? {
        guard let t = touchTarget(viewPoint: viewPoint, viewSize: viewSize) else { return nil }
        return BodyPart.classify(name: t.name, point: t.point, figure: figure)
    }

    var camera: (centerX: Float, bottomY: Float, scale: Float) { framing.camera }
    var viewSize: CGSize { get { framing.viewSize } set { framing.viewSize = newValue } }
    func setFrameTarget(_ rect: CGRect, animated: Bool) { framing.setTarget(rect, animated: animated) }

    /// Renders one frame into a BGRA buffer (used by --snapshot).
    func renderOffscreen(width: Int, height: Int, viewSize: CGSize, clear: MTLClearColor = MTLClearColor(red: 0.2, green: 0.25, blue: 0.3, alpha: 1)) -> [UInt8]? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        d.usage = [.renderTarget]; d.storageMode = .shared
        guard let target = device.makeTexture(descriptor: d), let cb = queue.makeCommandBuffer() else { return nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = clear
        pass.colorAttachments[0].storeAction = .store
        encode(into: cb, pass: pass, viewSize: viewSize)
        cb.commit(); cb.waitUntilCompleted()
        var out = [UInt8](repeating: 0, count: width * height * 4)
        target.getBytes(&out, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        return out
    }
}

/// Behaviour of a character: moods, talking, life states, perching. Implemented by CompanionDirector (Spine)
/// and Live2DDirector.
protocol CompanionRig: AnyObject {
    var mood: Mood { get }
    var life: Life { get }
    var isWalking: Bool { get }
    var perched: Bool { get }
    var tint: Daylight.RGB { get set }
    /// Names accepted by play(_:), listed to the agent.
    var animationNames: [String] { get }
    /// Model-space point that rests on a window's top edge when perched, and the top of the head above it.
    var seatPoint: CGPoint { get }
    var sitTop: CGFloat { get }

    func attach(renderer: CharacterRenderer, host: CharacterHost)
    func tick(_ dt: Float)
    func setMood(_ mood: Mood)
    func speak(characters: Int)
    func stopTalking()
    func poke()
    func play(_ name: String) -> Bool
    /// True if the character walks to a new spot; false = it fades out and reappears there.
    var walksWhenMoving: Bool { get }
    func startWalk(toLeft: Bool)
    func endWalk(toLeft: Bool)
    /// Walking off the screen when sent away / back on when called. Characters that can't walk fade instead.
    var canTravelWalk: Bool { get }
    func startTravelWalk(toLeft: Bool)
    func endTravelWalk(toLeft: Bool)
    func sit()
    func standUp()
    func startFalling()
    func landed()
    func setLife(_ new: Life, instant: Bool)
    /// Standing-pose bounds in model space (for classifying touches by height).
    var figureRect: CGRect { get }
    /// Reaction to a touch on a body part; `intensity` 1…3 grows with repeated pokes.
    func react(to part: BodyPart, intensity: Int)
    func reactToPet()
    func reactToRub()
    /// A click while asleep that doesn't wake her yet.
    func sleepMumble()
    /// The window moved by (dx, dy) model units this frame at velocity (vx, vy) units/s; `air` 0…1 = air thickness.
    /// Drives hair/clothes physics so they trail, stream and settle like they move through air.
    func worldMotion(dx: CGFloat, dy: CGFloat, vx: CGFloat, vy: CGFloat, air: CGFloat)
    /// Being carried by the mouse (dangling) / put down without a fall.
    func startDragged()
    func stopDragged()
    /// Applies sitting-posture settings (seat height, leg bend…).
    func applyPosture(_ p: Posture)
    /// Whether this character may sit on windows (Lilith has a real sit pose; Live2D models do not).
    var canPerch: Bool { get }
    /// Current sitting-posture settings (what the Posture sliders show).
    var effectivePosture: Posture { get }
}

extension CompanionRig {
    var canTravelWalk: Bool { walksWhenMoving }
    func startTravelWalk(toLeft: Bool) { startWalk(toLeft: toLeft) }
    func endTravelWalk(toLeft: Bool) { endWalk(toLeft: toLeft) }
    func setLife(_ new: Life) { setLife(new, instant: false) }
    func react(to part: BodyPart, intensity: Int) { setMood(part.mood(intensity: intensity)) }
    func reactToPet() { setMood(.happy) }
    func reactToRub() { setMood(.shy) }
    func sleepMumble() {}
    func worldMotion(dx: CGFloat, dy: CGFloat, vx: CGFloat, vy: CGFloat, air: CGFloat) {}
    func startDragged() {}
    func stopDragged() {}
}

/// What a rig may ask of the view that hosts it.
protocol CharacterHost: AnyObject {
    /// Screen position (Cocoa coordinates) of a model-space point.
    func screenPoint(model: CGPoint) -> CGPoint
}

struct CharacterKit {
    let renderer: CharacterRenderer
    let rig: CompanionRig
    let name: String
}

/// Shared camera: frames a model-space rectangle in the view, leaving room at the top for the speech bubble,
/// and eases between framings (e.g. standing → lying in bed).
final class FramingCamera {
    var viewSize: CGSize = .zero
    private(set) var camera = (centerX: Float(0), bottomY: Float(0), scale: Float(0.1))
    private var frameRect = CGRect.zero
    private var targetRect = CGRect.zero
    /// The rectangle being framed (model space).
    var target: CGRect { targetRect }
    let topFraction: CGFloat = 0.2
    let bottomMargin: CGFloat = 0.02
    /// Area the character is fitted into. The view can be larger (transparent margins so swinging hair and dress
    /// aren't clipped); the character stays centred horizontally and stands at the bottom. Zero = the whole view.
    var fitSize: CGSize = .zero
    private var fitArea: CGSize { fitSize.width > 0 ? fitSize : viewSize }
    private var bottomPoints: CGFloat { fitArea.height * bottomMargin }

    func frame(_ rect: CGRect, viewSize: CGSize) {
        self.viewSize = viewSize
        frameRect = rect; targetRect = rect
        fit()
    }

    func setTarget(_ rect: CGRect, animated: Bool) {
        targetRect = rect
        if !animated { frameRect = rect; fit() }
    }

    func step(_ dt: Float) {
        guard targetRect.width > 0, viewSize.width > 0 else { return }
        let k = CGFloat(1 - exp(-dt * 2.2))
        func lerp(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * k }
        frameRect = CGRect(x: lerp(frameRect.minX, targetRect.minX), y: lerp(frameRect.minY, targetRect.minY),
                           width: lerp(frameRect.width, targetRect.width), height: lerp(frameRect.height, targetRect.height))
        fit()
    }

    private func fit() {
        guard frameRect.width > 0, viewSize.width > 0 else { return }
        let area = fitArea
        let s = min(area.width * 0.96 / frameRect.width, area.height * (0.96 - topFraction) / frameRect.height)
        camera = (Float(frameRect.midX), Float(frameRect.minY), Float(s))
    }

    /// Vertex-shader transform (scale.xy, offset.xy) from model space to clip space for a view of `viewSize` points.
    func uniforms(viewSize: CGSize) -> [Float] {
        let w = Float(viewSize.width), h = Float(viewSize.height), s = camera.scale
        return [2 * s / w, 2 * s / h, -2 * s * camera.centerX / w, -1 - 2 * s * camera.bottomY / h + 2 * Float(bottomPoints) / h]
    }

    func modelPoint(view p: CGPoint, viewSize: CGSize) -> CGPoint {
        let s = CGFloat(camera.scale)
        guard s > 0 else { return .zero }
        return CGPoint(x: (p.x - viewSize.width / 2) / s + CGFloat(camera.centerX),
                       y: (p.y - bottomPoints) / s + CGFloat(camera.bottomY))
    }

    func viewPoint(model p: CGPoint, viewSize: CGSize) -> CGPoint {
        let s = CGFloat(camera.scale)
        return CGPoint(x: (p.x - CGFloat(camera.centerX)) * s + viewSize.width / 2,
                       y: (p.y - CGFloat(camera.bottomY)) * s + bottomPoints)
    }
}

/// Characters the user can pick: Lilith (Spine) and any Live2D model under Assets/Live2D, plus a custom path.
enum CharacterCatalog {
    struct Entry: Equatable { let id: String; let name: String }
    static let lilith = "spine:lilith"

    static var live2DAvailable: Bool {
        #if canImport(CLive2D)
        return true
        #else
        return false
        #endif
    }

    /// Lilith's art comes from the original game and is not part of the public repository.
    static var lilithInstalled: Bool { FileManager.default.fileExists(atPath: Assets.url("Spine/Lilith.skel").path) }

    static func available() -> [Entry] {
        var list: [Entry] = lilithInstalled ? [Entry(id: lilith, name: "Lilith (Spine)")] : []
        let fm = FileManager.default
        // Imported Spine models: Assets/Spine/<Name>/<skeleton>.skel|.json
        let spineDir = Assets.url("Spine")
        for sub in ((try? fm.contentsOfDirectory(atPath: spineDir.path)) ?? []).sorted() {
            let folder = spineDir.appendingPathComponent(sub)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: folder.path, isDirectory: &isDir), isDir.boolValue,
                  let skel = spineSkeleton(in: folder) else { continue }
            list.append(Entry(id: "spine:" + skel.path, name: "\(sub) (Spine)"))
        }
        guard live2DAvailable else { return list }
        let dir = Assets.url("Live2D")
        for sub in ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).sorted() {
            let folder = dir.appendingPathComponent(sub)
            for f in ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []) where f.hasSuffix(".model3.json") {
                list.append(Entry(id: "live2d:" + folder.appendingPathComponent(f).path, name: "\(sub) (Live2D)"))
            }
        }
        let current = Settings.shared.character
        if current.hasPrefix("live2d:"), !list.contains(where: { $0.id == current }) {
            list.append(Entry(id: current, name: URL(fileURLWithPath: String(current.dropFirst(7))).deletingPathExtension().deletingPathExtension().lastPathComponent + " (Live2D)"))
        }
        return list
    }

    struct LoadError: Error, CustomStringConvertible { let description: String }

    /// The skeleton file in a folder: a .skel, or a .json that is a Spine skeleton (has "skeleton" and "bones").
    static func spineSkeleton(in folder: URL) -> URL? {
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
        if let s = files.first(where: { $0.hasSuffix(".skel") }) { return folder.appendingPathComponent(s) }
        for f in files where f.hasSuffix(".json") && !f.hasSuffix(".model3.json") {
            let url = folder.appendingPathComponent(f)
            if let head = try? String(contentsOf: url, encoding: .utf8).prefix(4000), head.contains("\"skeleton\""), head.contains("\"bones\"") { return url }
        }
        return nil
    }

    /// The folder holding an imported model (Assets/Spine/<Name> or Assets/Live2D/<Name>); nil for Lilith or anything
    /// outside Assets.
    static func modelFolder(for id: String) -> URL? {
        guard id != lilith else { return nil }
        let path: String
        if id.hasPrefix("live2d:") { path = String(id.dropFirst(7)) } else if id.hasPrefix("spine:") { path = String(id.dropFirst(6)) } else { return nil }
        let folder = URL(fileURLWithPath: path).deletingLastPathComponent().standardizedFileURL
        let root = Assets.root.standardizedFileURL.path
        guard folder.path.hasPrefix(root + "/"), folder.deletingLastPathComponent().deletingLastPathComponent().path == root else { return nil }
        return folder
    }

    /// Moves an imported or downloaded model to the Trash.
    static func removeModel(_ id: String) throws {
        guard let folder = modelFolder(for: id) else { throw LoadError(description: "This character can't be removed here.") }
        try FileManager.default.trashItem(at: folder, resultingItemURL: nil)
    }

    /// Copies a model into Assets so it is listed from now on, and returns its character id.
    /// Accepts a Live2D .model3.json (its whole folder is copied) or a Spine .skel/.json (with its .atlas and images).
    static func importModel(from file: URL) throws -> String {
        let fm = FileManager.default
        let src = file.deletingLastPathComponent()
        let isLive2D = file.lastPathComponent.hasSuffix(".model3.json")
        if isLive2D && !live2DAvailable { throw LoadError(description: "Live2D isn't installed yet. Use \"Download Live2D…\" first.") }
        let base = isLive2D ? String(file.lastPathComponent.dropLast(".model3.json".count)) : file.deletingPathExtension().lastPathComponent
        let root = Assets.url(isLive2D ? "Live2D" : "Spine")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        var dest = root.appendingPathComponent(base), n = 2
        while fm.fileExists(atPath: dest.path) { dest = root.appendingPathComponent("\(base) \(n)"); n += 1 }

        if isLive2D {
            let size = (fm.enumerator(at: src, includingPropertiesForKeys: [.fileSizeKey])?.allObjects as? [URL] ?? [])
                .reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
            guard size < 500_000_000 else { throw LoadError(description: "That folder is over 500 MB. Put the model in its own folder and try again.") }
            try fm.copyItem(at: src, to: dest)
            let id = "live2d:" + dest.appendingPathComponent(file.lastPathComponent).path
            Persona.createTemplateIfMissing(for: id, name: base)
            return id
        }
        guard let atlas = SpineCharacter.atlas(for: file) else { throw LoadError(description: "No .atlas file found next to \(file.lastPathComponent).") }
        _ = try SpineCharacter(skeleton: file, atlas: atlas)          // validate before copying
        try fm.createDirectory(at: dest, withIntermediateDirectories: true)
        let images = ["png", "webp", "jpg", "jpeg"]
        for f in try fm.contentsOfDirectory(atPath: src.path) where f == file.lastPathComponent || f == atlas.lastPathComponent || images.contains((f as NSString).pathExtension.lowercased()) {
            try fm.copyItem(at: src.appendingPathComponent(f), to: dest.appendingPathComponent(f))
        }
        let id = "spine:" + dest.appendingPathComponent(file.lastPathComponent).path
        Persona.createTemplateIfMissing(for: id, name: base)
        return id
    }

    static func make(_ id: String, device: MTLDevice) throws -> CharacterKit {
        if id.hasPrefix("live2d:") {
            #if canImport(CLive2D)
            let path = String(id.dropFirst(7))
            guard let r = Live2DRenderer(device: device, modelPath: path) else {
                throw LoadError(description: "Could not load the Live2D model at \(path).")
            }
            return CharacterKit(renderer: r, rig: Live2DDirector(renderer: r),
                                name: URL(fileURLWithPath: path).deletingPathExtension().deletingPathExtension().lastPathComponent)
            #else
            throw LoadError(description: "This build has no Live2D support (Cubism SDK not found in ThirdParty/).")
            #endif
        }
        if id != lilith, id.hasPrefix("spine:") {
            let file = URL(fileURLWithPath: String(id.dropFirst(6)))
            guard let atlas = SpineCharacter.atlas(for: file) else { throw LoadError(description: "No .atlas file next to \(file.lastPathComponent).") }
            let character = try SpineCharacter(skeleton: file, atlas: atlas)
            guard let r = SpineRenderer(device: device, character: character) else { throw LoadError(description: "Could not start the Metal renderer.") }
            r.robustFraming = true
            return CharacterKit(renderer: r, rig: GenericSpineDirector(character: character), name: file.deletingLastPathComponent().lastPathComponent)
        }
        guard lilithInstalled else { throw LoadError(description: "Lilith's files are not installed (Assets/Spine/Lilith.*).") }
        let character = try SpineCharacter(directory: Assets.url("Spine"))
        character.applySkins(CompanionDirector.awakeSkins)
        guard let r = SpineRenderer(device: device, character: character) else { throw LoadError(description: "Could not start the Metal renderer.") }
        r.halfResolutionTextures = true
        let rig = CompanionDirector(character: character)
        rig.applyPosture(Settings.shared.posture(for: id))
        return CharacterKit(renderer: r, rig: rig, name: "Lilith")
    }
}
