import Foundation

/// Writes Live2D motions (.motion3.json) for a model from built-in recipes and registers them in its model3.json.
/// Motions only use controls the model actually has: the standard head/eye/brow/mouth parameters, plus pose and
/// mood layers taken from the model's own expressions (e.g. "姿势1" → a hands-clasped pose, "脸红" → blush).
/// Parameters driven by physics are left alone (physics would overwrite them); turning the head moves the
/// hair, clothes and often the arms through physics anyway.
///
/// Groups written: Idle (3 loops), TapHead/TapFace/TapChest/TapHand/TapSkirt/TapLeg (touch reactions, matched to
/// body parts by name), Fidget (think, yawn, giggle, stretch, glow…). Files go to <model>/motions_macdc/.
enum MotionMaker {
    struct Result { let written: [String]; let groups: [String: Int] }
    struct Failure: LocalizedError { let message: String; var errorDescription: String? { message } }

    static let folderName = "motions_macdc"

    // MARK: What the model offers

    private struct Rig {
        var params: [String: (min: Float, max: Float, def: Float)]
        var physicsOutputs: Set<String>
        var layers: [String: (id: String, value: Float)]      // blush, stars, tears, angry, glow, dark
        var poses: [(id: String, value: Float)]

        func has(_ id: String) -> Bool { params[id] != nil && !physicsOutputs.contains(id) }
    }

    private static func readRig(modelJSON: URL, parameters: [Live2DRendererParameter]) throws -> Rig {
        let dir = modelJSON.deletingLastPathComponent()
        guard let root = try JSONSerialization.jsonObject(with: Data(contentsOf: modelJSON)) as? [String: Any],
              let refs = root["FileReferences"] as? [String: Any] else { throw Failure(message: "Can't read \(modelJSON.lastPathComponent).") }
        var physicsOutputs = Set<String>()
        if let phys = refs["Physics"] as? String,
           let p = try? JSONSerialization.jsonObject(with: Data(contentsOf: dir.appendingPathComponent(phys))) as? [String: Any],
           let settings = p["PhysicsSettings"] as? [[String: Any]] {
            for s in settings {
                for o in (s["Output"] as? [[String: Any]]) ?? [] {
                    if let id = (o["Destination"] as? [String: Any])?["Id"] as? String { physicsOutputs.insert(id) }
                }
            }
        }
        var layers: [String: (String, Float)] = [:]
        var poses: [(String, Float)] = []
        let layerWords: [(String, [String])] = [
            ("blush", ["脸红", "害羞", "blush", "照れ", "赤面"]), ("stars", ["星", "star", "キラ"]), ("tears", ["泪", "tear", "涙", "哭"]),
            ("angry", ["生气", "angry", "怒"]), ("glow", ["发光", "glow"]), ("dark", ["黑", "dark", "shadow"]),
        ]
        let poseWords = ["姿势", "姿勢", "pose", "ポーズ", "动作", "手势", "gesture"]
        let background = ["叶子", "背景", "background", "bg"]
        for e in ((refs["Expressions"] as? [[String: Any]]) ?? []).sorted(by: { ($0["Name"] as? String ?? "") < ($1["Name"] as? String ?? "") }) {
            guard let name = (e["Name"] as? String)?.lowercased(), let file = e["File"] as? String,
                  let x = try? JSONSerialization.jsonObject(with: Data(contentsOf: dir.appendingPathComponent(file))) as? [String: Any],
                  let ps = x["Parameters"] as? [[String: Any]], let first = ps.first,
                  let id = first["Id"] as? String, let value = (first["Value"] as? NSNumber)?.floatValue else { continue }
            if background.contains(where: { name.contains($0) }) { continue }   // scene toggles, not character layers
            if poseWords.contains(where: { name.contains($0) }) { poses.append((id, value)); continue }
            for (layer, words) in layerWords where layers[layer] == nil && words.contains(where: { name.contains($0) }) {
                layers[layer] = (id, value)
            }
        }
        var params: [String: (Float, Float, Float)] = [:]
        for p in parameters { params[p.id] = (p.min, p.max, p.def) }
        return Rig(params: params, physicsOutputs: physicsOutputs, layers: layers, poses: poses)
    }

    // MARK: Curves

    /// Smooth (cosine-eased) curve through control points, sampled at 30 fps into linear segments.
    private struct Curve { let id: String; let points: [(Double, Double)] }

    private static func sampled(_ keys: [(Double, Double)], duration: Double) -> [(Double, Double)] {
        guard keys.count > 1 else { return keys + [(duration, keys.first?.1 ?? 0)] }
        var out: [(Double, Double)] = []
        let fps = 30.0
        var t = 0.0
        while t <= duration + 1e-6 {
            let i = keys.lastIndex { $0.0 <= t } ?? 0
            let a = keys[i], b = keys[min(i + 1, keys.count - 1)]
            let f = b.0 > a.0 ? min(1, (t - a.0) / (b.0 - a.0)) : 0
            let eased = 0.5 - 0.5 * cos(f * .pi)
            out.append((round(t * 1000) / 1000, a.1 + (b.1 - a.1) * eased))
            t += 1 / fps
        }
        if out.last!.0 < duration { out.append((duration, keys.last!.1)) }
        return out
    }

    /// Plain decimal text (Live2D's JSON reader rejects exponent notation such as 2.3e-14).
    private static func num(_ v: Double) -> String {
        let r = (v * 10000).rounded() / 10000
        if abs(r) < 0.0001 { return "0" }
        var s = String(format: "%.4f", r)
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s
    }

    private static func jsonString(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// The motion3.json text. Written by hand so every number is plain decimal.
    private static func motionText(duration: Double, loop: Bool, curves: [Curve]) -> String {
        var segments = 0, points = 0
        var curveTexts: [String] = []
        for c in curves {
            let pts = sampled(c.points, duration: duration)
            var seg = [num(pts[0].0), num(pts[0].1)]
            for p in pts.dropFirst() { seg += ["0", num(p.0), num(p.1)] }   // 0 = linear segment
            segments += pts.count - 1
            points += pts.count
            // One value per line, like Live2D's own exports: Cubism's JSON reader rejects long single-line arrays.
            curveTexts.append("    {\n      \"Target\": \"Parameter\",\n      \"Id\": \(jsonString(c.id)),\n      \"Segments\": [\n        "
                              + seg.joined(separator: ",\n        ") + "\n      ]\n    }")
        }
        return """
        {
          "Version": 3,
          "Meta": {
            "Duration": \(num(duration)),
            "Fps": 30.0,
            "Loop": \(loop),
            "AreBeziersRestricted": true,
            "CurveCount": \(curves.count),
            "TotalSegmentCount": \(segments),
            "TotalPointCount": \(points),
            "UserDataCount": 0,
            "TotalUserDataSize": 0
          },
          "Curves": [
        \(curveTexts.joined(separator: ",\n"))
          ]
        }

        """
    }

    // MARK: Recipes

    private struct Recipe { let group: String; let name: String; let duration: Double; let loop: Bool; let curves: [Curve] }

    private static func recipes(_ rig: Rig) -> [Recipe] {
        var list: [Recipe] = []
        /// Adds curves only for controls the model has; layer/pose values are scaled to the model's own value.
        func make(_ group: String, _ name: String, _ duration: Double, loop: Bool = false, _ build: (inout [Curve]) -> Void) {
            var cs: [Curve] = []
            build(&cs)
            if !cs.isEmpty { list.append(Recipe(group: group, name: name, duration: duration, loop: loop, curves: cs)) }
        }
        func p(_ cs: inout [Curve], _ id: String, _ keys: [(Double, Double)]) {
            guard rig.has(id) else { return }
            cs.append(Curve(id: id, points: keys))
        }
        func eyes(_ cs: inout [Curve], _ keys: [(Double, Double)]) {
            p(&cs, "ParamEyeLOpen", keys); p(&cs, "ParamEyeROpen", keys)
        }
        func brows(_ cs: inout [Curve], _ keys: [(Double, Double)]) {
            p(&cs, "ParamBrowLY", keys); p(&cs, "ParamBrowRY", keys)
        }
        /// A layer (blush, stars…) eased in and out between t0 and t1.
        func layer(_ cs: inout [Curve], _ name: String, _ t0: Double, _ t1: Double, _ end: Double, fade: Double = 0.35) {
            guard let l = rig.layers[name], rig.has(l.id) else { return }
            cs.append(Curve(id: l.id, points: [(0, 0), (t0, 0), (t0 + fade, Double(l.value)), (t1, Double(l.value)), (min(end, t1 + fade), 0), (end, 0)]))
        }
        func pose(_ cs: inout [Curve], _ index: Int, _ t0: Double, _ t1: Double, _ end: Double) {
            guard index < rig.poses.count, rig.has(rig.poses[index].id) else { return }
            let v = Double(rig.poses[index].value)
            cs.append(Curve(id: rig.poses[index].id, points: [(0, 0), (t0, 0), (t0 + 0.5, v), (t1, v), (min(end, t1 + 0.5), 0), (end, 0)]))
        }
        /// Blinks at the given times (eyes otherwise at `open`).
        func blinks(_ at: [Double], open: Double = 1, end: Double) -> [(Double, Double)] {
            var k: [(Double, Double)] = [(0, open)]
            for t in at { k += [(t - 0.06, open), (t, 0), (t + 0.12, open)] }
            return k + [(end, open)]
        }
        // Body follows the head where the model doesn't drive the body by physics.
        func body(_ cs: inout [Curve], _ headX: [(Double, Double)], scale: Double = 0.4) {
            p(&cs, "ParamBodyAngleX", headX.map { ($0.0, $0.1 * scale) })
        }

        // Idle loops
        make("Idle", "idle_breeze", 8, loop: true) { cs in
            let hx: [(Double, Double)] = [(0, 0), (2, 6), (4, 0), (6, -6), (8, 0)]
            p(&cs, "ParamAngleX", hx); body(&cs, hx)
            p(&cs, "ParamAngleY", [(0, 0), (1.5, -3), (4, 2), (6.5, -2), (8, 0)])
            p(&cs, "ParamAngleZ", [(0, 0), (2.5, 4), (5, -3), (8, 0)])
            p(&cs, "ParamEyeBallX", [(0, 0), (2, 0.2), (4, 0), (6, -0.2), (8, 0)])
            p(&cs, "ParamMouthForm", [(0, 0.3), (8, 0.3)])
            eyes(&cs, blinks([3.2, 7.0], end: 8))
        }
        make("Idle", "idle_look_around", 10, loop: true) { cs in
            let hx: [(Double, Double)] = [(0, 0), (1.5, -18), (3.5, -18), (4.5, 0), (6, 18), (7.5, 18), (8.5, 0), (10, 0)]
            p(&cs, "ParamAngleX", hx); body(&cs, hx, scale: 0.3)
            p(&cs, "ParamEyeBallX", [(0, 0), (1.2, -0.9), (3.5, -0.9), (4.3, 0), (5.7, 0.9), (7.5, 0.9), (8.3, 0), (10, 0)])
            p(&cs, "ParamAngleY", [(0, 0), (8.5, 0), (9.2, 6), (10, 0)])
            p(&cs, "ParamMouthForm", [(0, 0.2), (10, 0.2)])
            eyes(&cs, blinks([4.4, 8.4], end: 10))
        }
        make("Idle", "idle_hum", 6, loop: true) { cs in
            p(&cs, "ParamAngleZ", [(0, 0), (0.75, 7), (1.5, 0), (2.25, -7), (3, 0), (3.75, 7), (4.5, 0), (5.25, -7), (6, 0)])
            p(&cs, "ParamAngleY", [(0, 0), (0.75, -3), (1.5, 0), (2.25, -3), (3, 0), (3.75, -3), (4.5, 0), (5.25, -3), (6, 0)])
            p(&cs, "ParamMouthForm", [(0, 0.8), (6, 0.8)])
            eyes(&cs, blinks([2.9], open: 0.75, end: 6))
        }

        // Touch reactions (one per body part)
        make("TapHead", "tap_head_nod", 2.2) { cs in
            p(&cs, "ParamAngleY", [(0, 0), (0.3, -12), (0.6, 2), (0.9, -10), (1.2, 0), (2.2, 0)])
            p(&cs, "ParamMouthForm", [(0, 0), (0.3, 1), (2.0, 1), (2.2, 0)])
            eyes(&cs, [(0, 1), (0.3, 0.6), (1.8, 0.6), (2.2, 1)])
            layer(&cs, "stars", 0.2, 1.7, 2.2)
        }
        make("TapFace", "tap_face_shy", 3) { cs in
            p(&cs, "ParamAngleZ", [(0, 0), (0.5, -12), (2.5, -12), (3, 0)])
            p(&cs, "ParamAngleX", [(0, 0), (0.5, -8), (2.5, -8), (3, 0)])
            p(&cs, "ParamEyeBallX", [(0, 0), (0.4, 0.8), (2.4, 0.8), (3, 0)])
            p(&cs, "ParamMouthForm", [(0, 0), (0.4, 0.2), (3, 0)])
            layer(&cs, "blush", 0.1, 2.5, 3)
            pose(&cs, 0, 0.2, 2.3, 3)
        }
        make("TapChest", "tap_chest_surprised", 2.4) { cs in
            p(&cs, "ParamAngleY", [(0, 0), (0.2, 15), (1.6, 12), (2.4, 0)])
            eyes(&cs, [(0, 1), (0.15, 1.2), (1.6, 1.2), (2.4, 1)])
            p(&cs, "ParamMouthOpenY", [(0, 0), (0.2, 0.6), (1.4, 0.4), (2.4, 0)])
            brows(&cs, [(0, 0), (0.2, 1), (1.8, 1), (2.4, 0)])
            layer(&cs, "blush", 0.6, 1.9, 2.4)
        }
        make("TapHand", "tap_hand_gesture", 3) { cs in
            p(&cs, "ParamAngleZ", [(0, 0), (0.5, 8), (2.5, 8), (3, 0)])
            p(&cs, "ParamAngleX", [(0, 0), (0.5, 6), (2.5, 6), (3, 0)])
            p(&cs, "ParamMouthForm", [(0, 0), (0.4, 1), (2.6, 1), (3, 0)])
            pose(&cs, 1, 0.1, 2.4, 3)
            layer(&cs, "stars", 0.4, 1.6, 3)
        }
        make("TapSkirt", "tap_skirt_angry", 2.8) { cs in
            p(&cs, "ParamAngleX", [(0, 0), (0.3, 12), (0.6, -12), (0.9, 12), (1.2, -12), (1.5, 0), (2.8, 0)])
            p(&cs, "ParamMouthForm", [(0, 0), (0.3, -0.8), (2.4, -0.8), (2.8, 0)])
            p(&cs, "ParamBrowLForm", [(0, 0), (0.3, -1), (2.4, -1), (2.8, 0)]); p(&cs, "ParamBrowRForm", [(0, 0), (0.3, -1), (2.4, -1), (2.8, 0)])
            layer(&cs, "angry", 0.1, 2.3, 2.8)
            layer(&cs, "blush", 0.1, 2.3, 2.8)
        }
        make("TapLeg", "tap_leg_hop", 1.6) { cs in
            p(&cs, "ParamAngleY", [(0, 0), (0.15, 12), (0.35, -6), (0.55, 8), (0.8, 0), (1.6, 0)])
            eyes(&cs, [(0, 1), (0.1, 1.2), (1.0, 1.2), (1.6, 1)])
            p(&cs, "ParamMouthOpenY", [(0, 0), (0.15, 0.5), (0.8, 0.2), (1.6, 0)])
        }

        // Fidgets
        make("Fidget", "fidget_think", 4.5) { cs in
            p(&cs, "ParamAngleZ", [(0, 0), (0.8, 10), (3.7, 10), (4.5, 0)])
            p(&cs, "ParamAngleY", [(0, 0), (0.8, 6), (3.7, 6), (4.5, 0)])
            p(&cs, "ParamEyeBallY", [(0, 0), (0.6, 0.7), (3.8, 0.7), (4.5, 0)])
            p(&cs, "ParamEyeBallX", [(0, 0), (0.6, 0.3), (3.8, 0.3), (4.5, 0)])
            p(&cs, "ParamMouthForm", [(0, 0), (4.5, 0)])
            pose(&cs, 2, 0.1, 3.8, 4.5)
            eyes(&cs, blinks([2.2], end: 4.5))
        }
        make("Fidget", "fidget_yawn", 4) { cs in
            p(&cs, "ParamMouthOpenY", [(0, 0), (0.6, 0.9), (2.2, 0.9), (2.8, 0), (4, 0)])
            eyes(&cs, [(0, 1), (0.5, 0.1), (2.6, 0.1), (3.2, 1), (4, 1)])
            p(&cs, "ParamAngleY", [(0, 0), (0.7, 12), (2.4, 12), (3, 0), (4, 0)])
            p(&cs, "ParamAngleZ", [(0, 0), (0.7, -6), (2.4, -6), (3, 0), (4, 0)])
            layer(&cs, "tears", 1.8, 3.2, 4)
        }
        make("Fidget", "fidget_giggle", 2.6) { cs in
            var z: [(Double, Double)] = [(0, 0)]
            for i in 1...9 { z.append((Double(i) * 0.25, i % 2 == 0 ? -4 : 4)) }
            z.append((2.6, 0))
            p(&cs, "ParamAngleZ", z)
            eyes(&cs, [(0, 1), (0.25, 0.2), (2.3, 0.2), (2.6, 1)])
            p(&cs, "ParamMouthForm", [(0, 0), (0.2, 1), (2.4, 1), (2.6, 0)])
            p(&cs, "ParamMouthOpenY", [(0, 0), (0.3, 0.3), (2.2, 0.3), (2.6, 0)])
            pose(&cs, 0, 0.1, 2.0, 2.6)
            layer(&cs, "blush", 0.2, 2.1, 2.6)
        }
        make("Fidget", "fidget_stretch", 4) { cs in
            p(&cs, "ParamAngleY", [(0, 0), (1, 22), (2.6, 22), (3.4, 0), (4, 0)])
            p(&cs, "ParamAngleZ", [(0, 0), (1, 6), (1.8, -6), (2.6, 6), (3.4, 0), (4, 0)])
            eyes(&cs, [(0, 1), (0.9, 0), (2.7, 0), (3.3, 1), (4, 1)])
            p(&cs, "ParamMouthForm", [(0, 0), (1, 0.5), (3, 0.5), (4, 0)])
        }
        if rig.layers["glow"] != nil {
            make("Fidget", "fidget_glow", 3) { cs in
                layer(&cs, "glow", 0.1, 2.3, 3, fade: 0.6)
                p(&cs, "ParamMouthForm", [(0, 0), (0.5, 0.8), (2.5, 0.8), (3, 0)])
                eyes(&cs, [(0, 1), (0.5, 0.7), (2.5, 0.7), (3, 1)])
                p(&cs, "ParamAngleY", [(0, 0), (0.6, 6), (2.4, 6), (3, 0)])
            }
        }
        if rig.poses.count > 1 {
            make("Fidget", "fidget_pose", 4) { cs in
                pose(&cs, 1, 0.2, 3.2, 4)
                p(&cs, "ParamAngleZ", [(0, 0), (0.6, -6), (3.2, -6), (4, 0)])
                p(&cs, "ParamMouthForm", [(0, 0), (0.5, 0.7), (3.4, 0.7), (4, 0)])
            }
        }
        return list
    }

    // MARK: Writing

    /// Generates the motions for a Live2D model and registers them. Motions written by an earlier run are replaced;
    /// the model's own motions are kept. The original model3.json is backed up once (model3.json.bak).
    static func generate(modelJSON: URL, parameters: [Live2DRendererParameter]) throws -> Result {
        let fm = FileManager.default
        let rig = try readRig(modelJSON: modelJSON, parameters: parameters)
        guard rig.has("ParamAngleX") || rig.has("ParamAngleY") else {
            throw Failure(message: "This model has no standard head parameters (ParamAngleX/Y), so motions can't be generated.")
        }
        let dir = modelJSON.deletingLastPathComponent()
        let out = dir.appendingPathComponent(folderName)
        try? fm.removeItem(at: out)
        try fm.createDirectory(at: out, withIntermediateDirectories: true)

        var entries: [String: [[String: Any]]] = [:]
        var written: [String] = []
        for r in recipes(rig) {
            let file = "\(folderName)/\(r.name).motion3.json"
            try motionText(duration: r.duration, loop: r.loop, curves: r.curves).write(to: dir.appendingPathComponent(file), atomically: true, encoding: .utf8)
            entries[r.group, default: []].append(["File": file, "FadeInTime": r.loop ? 0.8 : 0.3, "FadeOutTime": r.loop ? 0.8 : 0.4])
            written.append(r.name)
        }

        let backup = dir.appendingPathComponent(modelJSON.lastPathComponent + ".bak")
        if !fm.fileExists(atPath: backup.path) { try fm.copyItem(at: modelJSON, to: backup) }
        guard var root = try JSONSerialization.jsonObject(with: Data(contentsOf: modelJSON)) as? [String: Any],
              var refs = root["FileReferences"] as? [String: Any] else { throw Failure(message: "Can't read \(modelJSON.lastPathComponent).") }
        var motions = (refs["Motions"] as? [String: [[String: Any]]]) ?? [:]
        // Drop entries from an earlier run, keep the model's own.
        for (g, list) in motions {
            let kept = list.filter { !(($0["File"] as? String) ?? "").hasPrefix(folderName + "/") }
            motions[g] = kept.isEmpty ? nil : kept
        }
        for (g, list) in entries { motions[g, default: []].append(contentsOf: list) }
        refs["Motions"] = motions
        root["FileReferences"] = refs
        try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys]).write(to: modelJSON, options: .atomic)
        return Result(written: written, groups: entries.mapValues(\.count))
    }

    /// Removes generated motions and their registrations.
    static func remove(modelJSON: URL) throws {
        let dir = modelJSON.deletingLastPathComponent()
        try? FileManager.default.removeItem(at: dir.appendingPathComponent(folderName))
        guard var root = try JSONSerialization.jsonObject(with: Data(contentsOf: modelJSON)) as? [String: Any],
              var refs = root["FileReferences"] as? [String: Any] else { return }
        var motions = (refs["Motions"] as? [String: [[String: Any]]]) ?? [:]
        for (g, list) in motions {
            let kept = list.filter { !(($0["File"] as? String) ?? "").hasPrefix(folderName + "/") }
            motions[g] = kept.isEmpty ? nil : kept
        }
        refs["Motions"] = motions.isEmpty ? nil : motions
        root["FileReferences"] = refs
        try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys]).write(to: modelJSON, options: .atomic)
    }
}

/// Parameter info handed to the maker (decoupled from the renderer so the maker builds without Live2D too).
struct Live2DRendererParameter { let id: String; let min: Float; let max: Float; let def: Float }
