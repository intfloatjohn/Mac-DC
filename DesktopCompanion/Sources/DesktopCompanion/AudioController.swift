import AVFoundation

/// Locates the Assets folder: $COMPANION_ASSETS, ./Assets, or next to the executable / its parents.
enum Assets {
    static let root: URL = {
        let fm = FileManager.default
        if let env = ProcessInfo.processInfo.environment["COMPANION_ASSETS"] {
            return URL(fileURLWithPath: env)
        }
        var candidates = [URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("Assets")]
        var dir = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent()
        for _ in 0..<5 { candidates.append(dir.appendingPathComponent("Assets")); dir.deleteLastPathComponent() }
        return candidates.first { fm.fileExists(atPath: $0.path) } ?? candidates[0]
    }()

    static func url(_ sub: String) -> URL { root.appendingPathComponent(sub) }
}

final class AudioController {
    static let supported: Set<String> = ["mp3", "wav", "m4a", "aac"]
    private var player: AVAudioPlayer?
    private(set) var current: String?

    func listTracks() -> [String] {
        let files = (try? FileManager.default.contentsOfDirectory(at: Assets.url("Music"), includingPropertiesForKeys: nil)) ?? []
        return files.filter { Self.supported.contains($0.pathExtension.lowercased()) }
            .map { $0.lastPathComponent }.sorted()
    }

    /// Matches by exact filename, then case-insensitive substring.
    @discardableResult
    func play(_ name: String, loop: Bool = true) -> String {
        let tracks = listTracks()
        let query = name.lowercased()
        guard let match = tracks.first(where: { $0.lowercased() == query })
                ?? tracks.first(where: { $0.lowercased().contains(query) }) else {
            return "Track not found: \(name). Available: \(tracks.joined(separator: ", "))"
        }
        do {
            let p = try AVAudioPlayer(contentsOf: Assets.url("Music").appendingPathComponent(match))
            p.numberOfLoops = loop ? -1 : 0
            p.play()
            player = p
            current = match
            return "Playing \(match)"
        } catch {
            return "Failed to play \(match): \(error.localizedDescription)"
        }
    }

    func pause() { player?.pause() }
    func resume() { player?.play() }

    func stop() {
        player?.stop()
        player = nil
        current = nil
    }

    var isPlaying: Bool { player?.isPlaying ?? false }
}
