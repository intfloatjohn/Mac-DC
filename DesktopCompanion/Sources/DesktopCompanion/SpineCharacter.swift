import Foundation
import CSpine

/// Owns the spine-c skeleton, animation state and atlas for the character.
final class SpineCharacter {
    let atlas: UnsafeMutablePointer<spAtlas>
    let data: UnsafeMutablePointer<spSkeletonData>
    let skeleton: UnsafeMutablePointer<spSkeleton>
    let stateData: UnsafeMutablePointer<spAnimationStateData>
    let state: UnsafeMutablePointer<spAnimationState>

    struct LoadError: Error, CustomStringConvertible { let description: String }

    /// Folder holding the atlas and its page images.
    let directory: URL

    convenience init(directory: URL, name: String = "Lilith") throws {
        try self.init(skeleton: directory.appendingPathComponent("\(name).skel"), atlas: directory.appendingPathComponent("\(name).atlas"))
    }

    /// Loads a Spine 4.2 skeleton (.skel binary or .json) with its .atlas.
    init(skeleton: URL, atlas atlasURL: URL) throws {
        guard let atlas = spAtlas_createFromFile(atlasURL.path, nil) else {
            throw LoadError(description: "could not load atlas \(atlasURL.lastPathComponent)")
        }
        var loaded: UnsafeMutablePointer<spSkeletonData>?
        var message = "unknown error"
        if skeleton.pathExtension.lowercased() == "json" {
            let json = spSkeletonJson_create(atlas)
            loaded = spSkeletonJson_readSkeletonDataFile(json, skeleton.path)
            if loaded == nil, let e = json?.pointee.error { message = String(cString: e) }
            spSkeletonJson_dispose(json)
        } else {
            let binary = spSkeletonBinary_create(atlas)
            loaded = spSkeletonBinary_readSkeletonDataFile(binary, skeleton.path)
            if loaded == nil, let e = binary?.pointee.error { message = String(cString: e) }
            spSkeletonBinary_dispose(binary)
        }
        guard let data = loaded else {
            spAtlas_dispose(atlas)
            throw LoadError(description: "could not read \(skeleton.lastPathComponent): \(message). This app's runtime reads Spine 4.2 exports.")
        }
        self.directory = atlasURL.deletingLastPathComponent()
        self.atlas = atlas
        self.data = data
        self.skeleton = spSkeleton_create(data)
        self.stateData = spAnimationStateData_create(data)
        self.stateData.pointee.defaultMix = 0.25
        self.state = spAnimationState_create(stateData)
    }

    deinit {
        spAnimationState_dispose(state)
        spAnimationStateData_dispose(stateData)
        spSkeleton_dispose(skeleton)
        spSkeletonData_dispose(data)
        spAtlas_dispose(atlas)
    }

    var animationNames: [String] {
        (0..<Int(data.pointee.animationsCount)).map { String(cString: data.pointee.animations[$0]!.pointee.name) }
    }

    /// Finds the .atlas belonging to a skeleton file: same name, else a "-pma"/"-pro" variant, else the only atlas in the folder.
    static func atlas(for skeleton: URL) -> URL? {
        let dir = skeleton.deletingLastPathComponent()
        let base = skeleton.deletingPathExtension().lastPathComponent
        let atlases = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasSuffix(".atlas") }.sorted()
        let stem = base.replacingOccurrences(of: "-pro", with: "").replacingOccurrences(of: "-ess", with: "")
        for name in ["\(base).atlas", "\(stem).atlas", "\(stem)-pma.atlas"] where atlases.contains(name) { return dir.appendingPathComponent(name) }
        if let a = atlases.first(where: { $0.hasPrefix(stem) }) ?? (atlases.count == 1 ? atlases.first : nil) { return dir.appendingPathComponent(a) }
        return nil
    }

    var skinNames: [String] {
        (0..<Int(data.pointee.skinsCount)).map { String(cString: data.pointee.skins[$0]!.pointee.name) }
    }

    func dump() {
        print("version:", data.pointee.version.map { String(cString: $0) } ?? "?")
        print("size: \(data.pointee.width) x \(data.pointee.height)  bones: \(data.pointee.bonesCount) slots: \(data.pointee.slotsCount)")
        print("skins (\(skinNames.count)):", skinNames.joined(separator: ", "))
        let pc = Int(data.pointee.physicsConstraintsCount)
        if pc > 0 {
            let all = (0..<pc).map { data.pointee.physicsConstraints[$0]!.pointee }
            func r(_ k: KeyPath<spPhysicsConstraintData, Float>) -> String { let v = all.map { $0[keyPath: k] }; return String(format: "%.2f…%.2f", v.min()!, v.max()!) }
            print("physics constraints: \(pc)  damping \(r(\.damping))  strength \(r(\.strength))  inertia \(r(\.inertia))  wind \(r(\.wind))  gravity \(r(\.gravity))  mass⁻¹ \(r(\.massInverse))  limit \(r(\.limit))  refScale \(data.pointee.referenceScale)")
        }
        print("animations (\(animationNames.count)):")
        for i in 0..<Int(data.pointee.animationsCount) {
            let a = data.pointee.animations[i]!.pointee
            print(String(format: "  %@ %.2fs", String(cString: a.name), a.duration))
        }
    }

    // MARK: Moving through air

    /// Tells the physics constraints the skeleton moved (so hair/dress trail behind), adds wind against the motion
    /// and lift while falling, and scales damping with air thickness (0.5 = as authored).
    func applyWorldMotion(dx: Float, dy: Float, vx: Float, vy: Float, air: Float) {
        // Dragging moves her several body-heights per second, far faster than she could really move, so the physics
        // only gets a scaled-down, capped share of the motion; otherwise hair and dress whip around.
        let r = Float(Settings.shared.swing)            // "Hair & dress reaction" (0.5 = default)
        let share: Float = 0.6 * r, maxStep: Float = 50 * r
        let tx = max(-maxStep, min(maxStep, dx * share)), ty = max(-maxStep, min(maxStep, dy * share))
        if tx != 0 || ty != 0 { spSkeleton_physicsTranslate(skeleton, tx, ty) }
        let n = Int(skeleton.pointee.physicsConstraintsCount)
        guard n > 0, let list = skeleton.pointee.physicsConstraints else { return }
        // Damping: as authored when still (air 0.5); thicker air damps more, and fast motion adds damping so the
        // hair and dress settle instead of flapping.
        let motion = min(1, (vx * vx + vy * vy).squareRoot() / 4000)
        let exponent = 0.4 + 1.2 * air + 1.2 * motion * (0.5 + air)
        let drag = 0.02 * air * r                        // how hard the air pushes per unit of speed
        let wind = max(-120, min(120, -vx * drag))
        let lift = max(-120, min(120, vy * drag))
        for i in 0..<n {
            guard let c = list[i] else { continue }
            let d = c.pointee.data.pointee
            c.pointee.damping = powf(d.damping, exponent)
            c.pointee.wind = d.wind + wind
            c.pointee.gravity = d.gravity + lift
        }
    }

    // MARK: Skin & animation helpers

    private var customSkin: UnsafeMutablePointer<spSkin>?

    /// Combines several named skins (e.g. "default", "default/casual") into one and applies it.
    func applySkins(_ names: [String]) {
        if let old = customSkin { spSkeleton_setSkin(skeleton, nil); spSkin_dispose(old) }
        let skin = spSkin_create("combined")!
        for n in names {
            if let s = spSkeletonData_findSkin(data, n) { spSkin_addSkin(skin, s) } else { print("warning: skin not found:", n) }
        }
        spSkeleton_setSkin(skeleton, skin)
        spSkeleton_setSlotsToSetupPose(skeleton)
        customSkin = skin
    }

    func hasAnimation(_ name: String) -> Bool { spSkeletonData_findAnimation(data, name) != nil }

    func duration(of name: String) -> Float {
        spSkeletonData_findAnimation(data, name)?.pointee.duration ?? 0
    }

    @discardableResult
    func set(_ name: String, track: Int32, loop: Bool, mix: Float? = nil) -> UnsafeMutablePointer<spTrackEntry>? {
        guard hasAnimation(name) else { return nil }
        let e = spAnimationState_setAnimationByName(state, track, name, loop ? 1 : 0)
        if let mix { e?.pointee.mixDuration = mix }
        return e
    }

    @discardableResult
    func queue(_ name: String, track: Int32, loop: Bool, delay: Float = 0) -> UnsafeMutablePointer<spTrackEntry>? {
        guard hasAnimation(name) else { return nil }
        return spAnimationState_addAnimationByName(state, track, name, loop ? 1 : 0, delay)
    }

    /// Name of the animation playing on a track, nil if the track is empty (or mixing out to empty).
    func current(track: Int32) -> String? {
        guard let e = spAnimationState_getCurrent(state, track), let a = e.pointee.animation, let n = a.pointee.name else { return nil }
        let name = String(cString: n)
        return name == "<empty>" ? nil : name
    }

    func clear(track: Int32, mix: Float = 0.2) {
        _ = spAnimationState_setEmptyAnimation(state, track, mix)
    }
}
