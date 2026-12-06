import AppKit
import Metal
import ImageIO
#if canImport(CLive2D)
import CLive2D
#endif

if CommandLine.arguments.contains("--dump") {
    do { try SpineCharacter(directory: Assets.url("Spine")).dump() } catch { print("error:", error) }
    exit(0)
}

if CommandLine.arguments.contains("--test-window") {
    // Dev helper (separate process): a plain window that slides sideways after 16 s and closes after 30 s.
    MainActor.assumeIsolated {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let f = (ProcessInfo.processInfo.environment["TESTWIN_FRAME"] ?? "160,140,640,400").split(separator: ",").compactMap { Double($0) }
        let w = NSWindow(contentRect: NSRect(x: f[0], y: f[1], width: f[2], height: f[3]), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "Perch test window"
        w.backgroundColor = .white
        w.makeKeyAndOrderFront(nil)
        app.activate(ignoringOtherApps: true)
        let slideAt = Double(ProcessInfo.processInfo.environment["TESTWIN_SLIDE_AT"] ?? "16") ?? 16
        let closeAt = Double(ProcessInfo.processInfo.environment["TESTWIN_CLOSE_AT"] ?? "30") ?? 30
        DispatchQueue.main.asyncAfter(deadline: .now() + slideAt) {
            var f = w.frame; f.origin.x += 420
            NSAnimationContext.runAnimationGroup { $0.duration = 3; w.animator().setFrame(f, display: true) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + closeAt) { NSApp.terminate(nil) }
        app.run()
    }
    exit(0)
}

if CommandLine.arguments.contains("--slots") {
    // Lilith: list slot names (used to map clicks to body parts)
    let ch = try SpineCharacter(directory: Assets.url("Spine"))
    for i in 0..<Int(ch.data.pointee.slotsCount) { print(String(cString: ch.data.pointee.slots[i]!.pointee.name)) }
    exit(0)
}

if let i = CommandLine.arguments.firstIndex(of: "--bones") {
    // --bones animation [seconds] : world position of hip/body-like bones
    let a = CommandLine.arguments
    let ch = try SpineCharacter(directory: Assets.url("Spine"))
    ch.applySkins(["default", "default/casual", "default/glasses_none", "default/hat_none"])
    guard let dev = MTLCreateSystemDefaultDevice(), let r = SpineRenderer(device: dev, character: ch) else { exit(1) }
    ch.set(a[i + 1], track: 0, loop: true)
    var t: Float = 0
    while t < (a.count > i + 2 ? Float(a[i + 2]) ?? 1 : 1) { r.update(1.0 / 60); t += 1.0 / 60 }
    let sk = ch.skeleton
    for b in 0..<Int(sk.pointee.bonesCount) {
        let bone = sk.pointee.bones[b]!
        let name = String(cString: bone.pointee.data.pointee.name)
        if name.range(of: "hip|pelvis|butt|waist|root|^body|^bone$|thigh|Lleg|Rleg", options: [.regularExpression, .caseInsensitive]) != nil && name.count < 22 {
            print(String(format: "%-20@ x=%8.1f y=%8.1f", name, bone.pointee.worldX, bone.pointee.worldY))
        }
    }
    exit(0)
}

if let i = CommandLine.arguments.firstIndex(of: "--import"), CommandLine.arguments.count > i + 1 {
    // --import <model file> : copy a Spine (.skel/.json + .atlas) or Live2D (.model3.json) model into Assets and select it
    do {
        let id = try CharacterCatalog.importModel(from: URL(fileURLWithPath: CommandLine.arguments[i + 1]))
        Settings.shared.character = id
        print("imported:", id)
    } catch { print("error:", error); exit(1) }
    exit(0)
}

if CommandLine.arguments.contains("--check-ai") {
    // Checks the configured AI endpoint: lists models and sends a tiny test request.
    let cfg = AgentConfig.load()
    print("config file:", AgentConfig.fileURL.path)
    print("endpoint:", cfg.baseURL, " model:", cfg.model, " key:", cfg.apiKey.isEmpty ? "(none)" : "set (\(cfg.apiKey.count) chars)")
    let done = DispatchSemaphore(value: 0)
    Task {
        do { let m = try await AgentConfig.fetchModels(baseURL: cfg.baseURL, apiKey: cfg.apiKey); print("models:", m.joined(separator: ", ")) }
        catch { print("models: unavailable (\(error.localizedDescription))") }
        if let err = await AgentConfig.test(baseURL: cfg.baseURL, model: cfg.model, apiKey: cfg.apiKey) { print("test: FAILED —", err) } else { print("test: OK") }
        done.signal()
    }
    done.wait()
    exit(0)
}

if let i = CommandLine.arguments.firstIndex(of: "--touch-map"), CommandLine.arguments.count > i + 1 {
    // --touch-map <character id> : which body part each spot maps to (H head, F face, C chest, A hand, S skirt, L leg)
    guard let dev = MTLCreateSystemDefaultDevice() else { exit(1) }
    let kit = try CharacterCatalog.make(CommandLine.arguments[i + 1], device: dev)
    for _ in 0..<30 { kit.rig.tick(1.0 / 30); kit.renderer.update(1.0 / 30) }
    let size = CGSize(width: 360, height: 600)
    kit.renderer.frameCamera(viewSize: size)
    kit.rig.attach(renderer: kit.renderer, host: OffscreenHost())
    _ = kit.renderer.renderOffscreen(width: 720, height: 1200, viewSize: size)   // builds the hit geometry
    let letters: [BodyPart: Character] = [.head: "H", .face: "F", .chest: "C", .hand: "A", .skirt: "S", .leg: "L"]
    var names: [BodyPart: Set<String>] = [:]
    for row in stride(from: 590, to: 0, by: -12) {
        var line = ""
        for col in stride(from: 0, to: 360, by: 6) {
            if let part = kit.renderer.bodyPart(at: CGPoint(x: col, y: row), viewSize: size, figure: kit.rig.figureRect) {
                line.append(letters[part]!)
                if let n = kit.renderer.touchTarget(viewPoint: CGPoint(x: col, y: row), viewSize: size)?.name { names[part, default: []].insert(n) }
            } else { line.append(" ") }
        }
        if line.contains(where: { $0 != " " }) { print(line) }
    }
    for p in BodyPart.allCases { print(p.rawValue, "←", (names[p] ?? []).sorted().prefix(8).joined(separator: ", ")) }
    exit(0)
}

if let i = CommandLine.arguments.firstIndex(of: "--make-motions"), CommandLine.arguments.count > i + 1 {
    // --make-motions <live2d id> : write idle / touch / fidget motions for a Live2D model and register them
    #if canImport(CLive2D)
    guard let dev = MTLCreateSystemDefaultDevice() else { exit(1) }
    let id = CommandLine.arguments[i + 1]
    let kit = try CharacterCatalog.make(id, device: dev)
    guard let r = kit.renderer as? Live2DRenderer else { print("not a Live2D model"); exit(1) }
    let result = try MotionMaker.generate(modelJSON: URL(fileURLWithPath: String(id.dropFirst(7))), parameters: r.parameters)
    print("wrote \(result.written.count) motions:", result.groups.sorted { $0.key < $1.key }.map { "\($0.key)×\($0.value)" }.joined(separator: ", "))
    #endif
    exit(0)
}

if let i = CommandLine.arguments.firstIndex(of: "--param-sheet"), CommandLine.arguments.count > i + 2 {
    // --param-sheet <live2d id> <out dir> : per parameter, an image (min | default | max) and how much it changes
    #if canImport(CLive2D)
    guard let dev = MTLCreateSystemDefaultDevice() else { exit(1) }
    let kit = try CharacterCatalog.make(CommandLine.arguments[i + 1], device: dev)
    guard let r = kit.renderer as? Live2DRenderer else { print("not a Live2D model"); exit(1) }
    let out = URL(fileURLWithPath: CommandLine.arguments[i + 2]); try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    let size = CGSize(width: 360, height: 600), W = 360, H = 600
    r.update(0); r.frameCamera(viewSize: size)
    func render(_ id: String?, _ off: Float) -> [UInt8] {
        l2d_clear_offsets(r.model); if let id { l2d_add_offset(r.model, id, off) }; l2d_update(r.model, 0)
        return r.renderOffscreen(width: W, height: H, viewSize: size, clear: MTLClearColor(red: 1, green: 1, blue: 1, alpha: 1))!
    }
    let base = render(nil, 0)
    for p in r.parameters {
        let lo = render(p.id, p.min - p.def), hi = render(p.id, p.max - p.def)
        var changed = 0, minX = W, minY = H, maxX = 0, maxY = 0
        for y in 0..<H { for x in 0..<W {
            let o = (y * W + x) * 4
            let d = max(abs(Int(lo[o]) - Int(base[o])) + abs(Int(lo[o+1]) - Int(base[o+1])), abs(Int(hi[o]) - Int(base[o])) + abs(Int(hi[o+1]) - Int(base[o+1])))
            if d > 40 { changed += 1; minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y) }
        } }
        print(String(format: "%@ range %.1f…%.1f def %.1f  changed %5d px  box y %3d–%3d x %3d–%3d", p.id, p.min, p.max, p.def, changed, minY, maxY, minX, maxX))
        guard changed > 30 else { continue }
        // side-by-side strip: min | default | max
        var strip = [UInt8](repeating: 255, count: W * 3 * H * 4)
        for (k, img) in [lo, base, hi].enumerated() { for y in 0..<H { for x in 0..<W {
            let s = (y * W + x) * 4, d = (y * W * 3 + k * W + x) * 4
            strip[d] = img[s]; strip[d+1] = img[s+1]; strip[d+2] = img[s+2]; strip[d+3] = 255 } } }
        let ctx = CGContext(data: &strip, width: W * 3, height: H, bitsPerComponent: 8, bytesPerRow: W * 3 * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        let dest = CGImageDestinationCreateWithURL(out.appendingPathComponent("\(p.id).png") as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil); CGImageDestinationFinalize(dest)
    }
    #endif
    exit(0)
}

final class OffscreenHost: CharacterHost { func screenPoint(model: CGPoint) -> CGPoint { .zero } }

if let i = CommandLine.arguments.firstIndex(of: "--snapshot-character") {
    // --snapshot-character out.png <character id, e.g. live2d:/path/Haru.model3.json> [seconds] [play name]
    let a = CommandLine.arguments
    guard let dev = MTLCreateSystemDefaultDevice() else { exit(1) }
    do {
        let kit = try CharacterCatalog.make(a[i + 2], device: dev)
        let secs = a.count > i + 3 ? Float(a[i + 3]) ?? 1 : 1
        // Optional 4th argument: an animation/expression to play, or comma-separated test actions:
        // sit, speak, sleep, rest, dusk (daylight tint), look (eyes toward a point far to the upper left)
        final class LookHost: CharacterHost { func screenPoint(model: CGPoint) -> CGPoint { CGPoint(x: NSEvent.mouseLocation.x + 600, y: NSEvent.mouseLocation.y - 400) } }
        let lookHost = LookHost()
        if a.count > i + 4 {
            for action in a[i + 4].split(separator: ",").map(String.init) {
                switch action {
                case "sit": kit.rig.sit()
                case "speak": kit.rig.speak(characters: 200)
                case "sleep": kit.rig.setLife(.sleeping, instant: true)
                case "rest": kit.rig.setLife(.resting, instant: true)
                case "dusk": kit.rig.tint = Daylight.tint(minutes: 18 * 60 + 30, sunrise: 390, sunset: 1110, strength: 1)
                case "look": kit.rig.attach(renderer: kit.renderer, host: lookHost)
                case "leave": kit.rig.startTravelWalk(toLeft: true)      // walking off screen (call / send away)
                case "arrive": kit.rig.endTravelWalk(toLeft: false)
                default: print("play:", kit.rig.play(action))
                }
            }
        }
        var t: Float = 0
        while t < secs { kit.rig.tick(1.0 / 60); kit.renderer.update(1.0 / 60); t += 1.0 / 60 }
        let size = CGSize(width: 360, height: 600)
        kit.renderer.frameCamera(viewSize: size)
        kit.rig.attach(renderer: kit.renderer, host: OffscreenHost())
        if a.count > i + 4, a[i + 4] == "sit" {   // settle into the sit posture, then measure again
            kit.rig.sit()
            for _ in 0..<90 { kit.rig.tick(1.0 / 60); kit.renderer.update(1.0 / 60) }
        }
        guard var bytes = kit.renderer.renderOffscreen(width: 720, height: 1200, viewSize: size) else { print("render failed"); exit(1) }
        if ProcessInfo.processInfo.environment["SEAT_GUIDE"] != nil {   // red line where a window's top edge would be
            let row = 1200 - Int(kit.renderer.framing.viewPoint(model: kit.rig.seatPoint, viewSize: size).y * 2)
            for dy in -1...1 where row + dy >= 0 && row + dy < 1200 { for x in 0..<720 { let o = ((row + dy) * 720 + x) * 4; bytes[o] = 0; bytes[o + 1] = 0; bytes[o + 2] = 255; bytes[o + 3] = 255 } }
        }
        let ctx = CGContext(data: &bytes, width: 720, height: 1200, bitsPerComponent: 8, bytesPerRow: 720 * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: a[i + 1]) as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil); CGImageDestinationFinalize(dest)
        print("bounds:", kit.renderer.bounds, "animations:", kit.rig.animationNames.count)
    } catch { print("error:", error) }
    exit(0)
}

if let i = CommandLine.arguments.firstIndex(of: "--snapshot") {
    // --snapshot out.png [animation] [seconds] [skins comma-separated]
    let a = CommandLine.arguments
    let out = a[i + 1]
    let anim = a.count > i + 2 ? a[i + 2] : "stand_casual_idle"
    let secs = a.count > i + 3 ? Float(a[i + 3]) ?? 1 : 1
    let skins = a.count > i + 4 ? a[i + 4].components(separatedBy: ",") : ["default", "default/casual", "default/glasses_none", "default/hat_none"]
    do {
        let ch = try SpineCharacter(directory: Assets.url("Spine"))
        ch.applySkins(skins)
        guard let dev = MTLCreateSystemDefaultDevice(), let r = SpineRenderer(device: dev, character: ch) else { print("no metal"); exit(1) }
        for (n, a) in anim.components(separatedBy: "+").enumerated() { ch.set(a, track: Int32(n), loop: n != 1) }
        var t: Float = 0
        while t < secs { r.update(1.0 / 60); t += 1.0 / 60 }
        let size = CGSize(width: 360, height: 600)
        r.debugGeometry = CommandLine.arguments.contains("--debug")
        r.frameCamera(viewSize: size)
        guard let px = r.renderOffscreen(width: 720, height: 1200, viewSize: size) else { print("render failed"); exit(1) }
        var bytes = px
        if let seatY = ProcessInfo.processInfo.environment["SEAT_GUIDE"].flatMap(Float.init) {   // dev: draw the perch edge
            let yPts = (seatY - r.camera.bottomY) * r.camera.scale + Float(size.height) * 0.02
            let row = 1200 - Int(yPts * 2)
            for dy in -1...1 where row + dy >= 0 && row + dy < 1200 { for x in 0..<720 { let o = ((row + dy) * 720 + x) * 4; bytes[o] = 0; bytes[o + 1] = 0; bytes[o + 2] = 255; bytes[o + 3] = 255 } }
        }
        let ctx = CGContext(data: &bytes, width: 720, height: 1200, bitsPerComponent: 8, bytesPerRow: 720 * 4,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        let img = ctx.makeImage()!
        let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: out) as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, img, nil); CGImageDestinationFinalize(dest)
        if CommandLine.arguments.contains("--debug") {
            let sk = ch.skeleton; var withAtt = 0, active = 0
            for i in 0..<Int(sk.pointee.slotsCount) { if let sl = sk.pointee.slots[i] { if sl.pointee.attachment != nil { withAtt += 1; if sl.pointee.bone.pointee.active != 0 { active += 1 } } } }
            print("slots:", sk.pointee.slotsCount, "with attachment:", withAtt, "active:", active, "skeleton alpha:", sk.pointee.color.a)
        }
        print("dbg:", r.dbg); print("bounds:", r.bounds, "batches ok -> \(out)")
    } catch { print("error:", error) }
    exit(0)
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
