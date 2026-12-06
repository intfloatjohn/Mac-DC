import AppKit
import CryptoKit

/// Downloads the Live2D Cubism SDK for Native from live2d.com after the user accepts Live2D's licenses, installs the
/// Core + Framework into ThirdParty/ and the sample models into Assets/Live2D, then rebuilds and relaunches the app so
/// Live2D support is compiled in. The SDK is not redistributed with this project.
@MainActor
enum Live2DInstaller {
    static let version = "5-r.4.1"
    static let url = URL(string: "https://cubism.live2d.com/sdk-native/bin/CubismSdkForNative-\(version).zip")!
    static let sha256 = "b71ec6bafc6578cce3b4cbbaa42a1cb51ae6eb477557932b02d22af957e733c7"
    static let licenseURL = URL(string: "https://www.live2d.com/eula/live2d-proprietary-software-license-agreement_en.html")!
    static let materialLicenseURL = URL(string: "https://www.live2d.com/eula/live2d-free-material-license-agreement_en.html")!

    /// The source package (where Package.swift lives), needed to rebuild with Live2D.
    static var packageDirectory: URL? {
        let d = Assets.root.deletingLastPathComponent()
        return FileManager.default.fileExists(atPath: d.appendingPathComponent("Package.swift").path) ? d : nil
    }

    /// Called when sample models were installed into a build that already has Live2D compiled in.
    static var onModelsInstalled: (() -> Void)?
    private static var panel: NSPanel?
    private static var status: NSTextField?

    static func run() {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = "Download Live2D?"
        a.informativeText = """
        Live2D models need Live2D's Cubism SDK for Native (\(version)), which includes free sample models (Haru, Hiyori, Mao, Natori, Rice, Mark, Wanko). It is downloaded from live2d.com (about 25 MB) and is not part of this project.

        By downloading you accept the Live2D Proprietary Software License Agreement (Cubism Core) and the Free Material License Agreement (sample models). They are free for individuals and small businesses; read them before distributing anything.

        Afterwards the app rebuilds itself with Live2D support (1–3 minutes) and restarts.
        """
        a.addButton(withTitle: "Agree and Download")
        a.addButton(withTitle: "Read the Licenses")
        a.addButton(withTitle: "Cancel")
        let autoAccept = ProcessInfo.processInfo.environment["COMPANION_LIVE2D_AUTOACCEPT"] != nil   // test hook
        switch autoAccept ? .alertFirstButtonReturn : a.runModal() {
        case .alertFirstButtonReturn: break
        case .alertSecondButtonReturn:
            NSWorkspace.shared.open(licenseURL); NSWorkspace.shared.open(materialLicenseURL)
            return
        default: return
        }
        showProgress("Downloading the Cubism SDK…")
        Task {
            do {
                let zip = try await download()
                setStatus("Installing…")
                let installedSDK = try install(zip: zip)
                if CharacterCatalog.live2DAvailable {               // already compiled in: models are usable right away
                    finish(message: "Live2D sample models installed. Pick one in Settings → Appearance → Character.")
                    onModelsInstalled?()
                    return
                }
                guard let pkg = packageDirectory else {
                    finish(message: "The Cubism SDK was installed to \(installedSDK.path). Rebuild the app (swift build -c release) to enable Live2D.")
                    return
                }
                setStatus("Building with Live2D support… (1–3 minutes)")
                try await rebuild(package: pkg)
                setStatus("Restarting…")
                relaunch(package: pkg)
            } catch {
                finish(message: "Live2D setup failed: \(error.localizedDescription)")
            }
        }
    }

    // MARK: Steps

    private static func download() async throws -> URL {
        let (tmp, response) = try await URLSession.shared.download(from: url)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 { throw Failure("download returned HTTP \(http.statusCode)") }
        let digest = SHA256.hash(data: try Data(contentsOf: tmp)).map { String(format: "%02x", $0) }.joined()
        guard digest == sha256 else { throw Failure("the download's checksum does not match (expected the official \(version) package)") }
        let keep = FileManager.default.temporaryDirectory.appendingPathComponent("CubismSdkForNative-\(version).zip")
        try? FileManager.default.removeItem(at: keep)
        try FileManager.default.moveItem(at: tmp, to: keep)
        return keep
    }

    /// Unzips and copies only what the app uses. Returns the installed SDK folder.
    @discardableResult
    static func install(zip: URL) throws -> URL {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("cubism-\(UUID().uuidString)")
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }
        try runTool("/usr/bin/ditto", ["-x", "-k", zip.path, work.path])
        let sdk = work.appendingPathComponent("CubismSdkForNative-\(version)")
        guard fm.fileExists(atPath: sdk.appendingPathComponent("Core/include").path) else { throw Failure("unexpected archive layout") }

        let base = packageDirectory ?? Assets.root.deletingLastPathComponent()
        let dest = base.appendingPathComponent("ThirdParty/CubismSdkForNative-\(version)")
        try? fm.removeItem(at: dest)
        try fm.createDirectory(at: dest.appendingPathComponent("Core/lib"), withIntermediateDirectories: true)
        try fm.copyItem(at: sdk.appendingPathComponent("Core/include"), to: dest.appendingPathComponent("Core/include"))
        try fm.copyItem(at: sdk.appendingPathComponent("Core/lib/macos"), to: dest.appendingPathComponent("Core/lib/macos"))
        try fm.copyItem(at: sdk.appendingPathComponent("Framework"), to: dest.appendingPathComponent("Framework"))
        for f in ["LICENSE.md", "NOTICE.md", "README.md"] {
            try? fm.copyItem(at: sdk.appendingPathComponent(f), to: dest.appendingPathComponent(f))
        }
        let models = Assets.url("Live2D")
        try fm.createDirectory(at: models, withIntermediateDirectories: true)
        let samples = sdk.appendingPathComponent("Samples/Resources")
        for m in (try? fm.contentsOfDirectory(atPath: samples.path)) ?? [] {
            let src = samples.appendingPathComponent(m)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: src.path, isDirectory: &isDir), isDir.boolValue,
                  !fm.fileExists(atPath: models.appendingPathComponent(m).path) else { continue }
            try fm.copyItem(at: src, to: models.appendingPathComponent(m))
        }
        return dest
    }

    /// Builds the same configuration as the running binary (debug/release).
    private static func rebuild(package: URL) async throws {
        // SwiftPM caches the evaluated Package.swift by its text, so it would not notice the new SDK folder;
        // clearing that cache makes this (and every later) build include Live2D.
        let home = FileManager.default.homeDirectoryForCurrentUser
        try? FileManager.default.removeItem(at: home.appendingPathComponent("Library/Caches/org.swift.swiftpm/manifests"))
        try? FileManager.default.removeItem(at: package.appendingPathComponent(".build/manifest.pif"))
        let config = runningConfiguration
        try await Task.detached {
            try runTool("/usr/bin/env", ["swift", "build", "-c", config], in: package, timeout: 900)
        }.value
    }

    private static var runningConfiguration: String {
        URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().path.lowercased().contains("/release/") ? "release" : "debug"
    }

    private static func relaunch(package: URL) {
        let binary = package.appendingPathComponent(".build/\(runningConfiguration)/DesktopCompanion")
        let p = Process()
        p.executableURL = binary
        p.currentDirectoryURL = package
        do { try p.run() } catch {
            finish(message: "Built with Live2D. Please start the app again (\(binary.path)).")
            return
        }
        NSApp.terminate(nil)
    }

    // MARK: Helpers

    struct Failure: LocalizedError { let message: String; init(_ m: String) { message = m }; var errorDescription: String? { message } }

    nonisolated private static func runTool(_ tool: String, _ args: [String], in dir: URL? = nil, timeout: TimeInterval = 120) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        if let dir { p.currentDirectoryURL = dir }
        let log = Pipe()
        p.standardOutput = log
        p.standardError = log
        try p.run()
        let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
        let out = log.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        killer.cancel()
        guard p.terminationStatus == 0 else {
            let tail = String(decoding: out, as: UTF8.self).split(separator: "\n").suffix(8).joined(separator: "\n")
            throw Failure("\((tool as NSString).lastPathComponent) \(args.first ?? "") failed:\n\(tail)")
        }
    }

    private static func showProgress(_ text: String) {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 380, height: 96), styleMask: [.titled], backing: .buffered, defer: false)
        p.title = "Live2D Setup"
        p.level = .floating
        let spinner = NSProgressIndicator(frame: NSRect(x: 20, y: 38, width: 24, height: 24))
        spinner.style = .spinning
        spinner.startAnimation(nil)
        let label = NSTextField(labelWithString: text)
        label.frame = NSRect(x: 56, y: 40, width: 310, height: 20)
        p.contentView?.addSubview(spinner)
        p.contentView?.addSubview(label)
        p.center()
        p.makeKeyAndOrderFront(nil)
        panel = p
        status = label
    }

    private static func setStatus(_ text: String) { status?.stringValue = text }

    private static func finish(message: String) {
        panel?.orderOut(nil)
        panel = nil
        let a = NSAlert()
        a.messageText = "Live2D Setup"
        a.informativeText = message
        a.runModal()
    }
}
