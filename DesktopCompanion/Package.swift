// swift-tools-version: 5.9
import PackageDescription
import Foundation

// Live2D support switches on automatically when the Cubism SDK for Native is present in ThirdParty/.
// (The Cubism Core is proprietary; see ThirdParty/CubismSdkForNative-*/LICENSE.md.)
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
#if arch(arm64)
let coreArch = "arm64"
#else
let coreArch = "x86_64"
#endif
let cubismSDK: String? = {
    let fm = FileManager.default
    let third = root.appendingPathComponent("ThirdParty")
    guard let dirs = try? fm.contentsOfDirectory(atPath: third.path) else { return nil }
    for d in dirs.filter({ $0.hasPrefix("CubismSdkForNative") }).sorted().reversed() {
        let lib = third.appendingPathComponent("\(d)/Core/lib/macos/\(coreArch)/libLive2DCubismCore.a")
        if fm.fileExists(atPath: lib.path) { return "ThirdParty/\(d)" }
    }
    return nil
}()

var targets: [Target] = [
    // Official Esoteric Software spine-c runtime (4.2 branch) — see Sources/CSpine/LICENSE.
    .target(
        name: "CSpine",
        path: "Sources/CSpine",
        exclude: ["LICENSE"],
        sources: ["src"],
        publicHeadersPath: "include",
        cSettings: [.unsafeFlags(["-w"])]
    ),
]
var appDependencies: [Target.Dependency] = ["CSpine"]

if let sdk = cubismSDK {
    let src = root.appendingPathComponent("\(sdk)/Framework/src").path
    let coreInclude = root.appendingPathComponent("\(sdk)/Core/include").path
    let coreLib = root.appendingPathComponent("\(sdk)/Core/lib/macos/\(coreArch)").path
    // Every CMakeLists.txt and the vendor rendering backends are left out; the app renders with its own Metal code.
    let excludes = ["Rendering/OpenGL", "Rendering/D3D9", "Rendering/D3D11", "Rendering/Metal", "Rendering/Vulkan",
                    "CMakeLists.txt", "Effect/CMakeLists.txt", "Utils/CMakeLists.txt", "Motion/CMakeLists.txt",
                    "Math/CMakeLists.txt", "Type/CMakeLists.txt", "Model/CMakeLists.txt", "Rendering/CMakeLists.txt",
                    "Id/CMakeLists.txt", "Physics/CMakeLists.txt"]
    targets += [
        .target(
            name: "CubismFramework",
            path: "\(sdk)/Framework/src",
            exclude: excludes,
            publicHeadersPath: "Type",   // nothing is imported from Swift; headers are reached via -I
            cxxSettings: [.unsafeFlags(["-I", src, "-I", coreInclude, "-w"])]
        ),
        .target(
            name: "CLive2D",
            dependencies: ["CubismFramework"],
            path: "Sources/CLive2D",
            publicHeadersPath: "include",
            cxxSettings: [.unsafeFlags(["-I", src, "-I", coreInclude])],
            linkerSettings: [.unsafeFlags(["-L", coreLib]), .linkedLibrary("Live2DCubismCore")]
        ),
    ]
    appDependencies.append("CLive2D")
}

targets.append(
    .executableTarget(
        name: "DesktopCompanion",
        dependencies: appDependencies,
        path: "Sources/DesktopCompanion"
    )
)

let package = Package(
    name: "DesktopCompanion",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "DesktopCompanion", targets: ["DesktopCompanion"])],
    targets: targets,
    cxxLanguageStandard: .cxx17
)
