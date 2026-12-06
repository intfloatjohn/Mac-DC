import Foundation

/// Who the companion is roleplaying: a Markdown "character card" stored with each model —
/// `persona.md` in the model's folder (Assets/Spine/<Name>/, Assets/Live2D/<Name>/), or `Lilith.persona.md` for
/// Lilith. It goes into the AI's system prompt; its first `# Heading` (or a `Name:` line) is the character's name.
enum Persona {
    /// The file the persona is saved to for a character id.
    static func fileURL(for id: String) -> URL? {
        if id == CharacterCatalog.lilith { return Assets.url("Spine").appendingPathComponent("Lilith.persona.md") }
        return CharacterCatalog.modelFolder(for: id)?.appendingPathComponent("persona.md")
    }

    /// Reads the persona; inside a model folder `persona.txt`, `character.md` or `README.md` also count.
    static func load(for id: String) -> String? {
        guard let main = fileURL(for: id) else { return nil }
        var candidates = [main]
        if id != CharacterCatalog.lilith {
            let folder = main.deletingLastPathComponent()
            candidates += ["Persona.md", "persona.txt", "character.md", "README.md"].map { folder.appendingPathComponent($0) }
        }
        for url in candidates {
            if let text = try? String(contentsOf: url, encoding: .utf8) {
                let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty && !isUntouchedTemplate(t) { return t }
            }
        }
        return nil
    }

    static func save(_ text: String, for id: String) throws {
        guard let url = fileURL(for: id) else { throw CharacterCatalog.LoadError(description: "No place to save a persona for this character.") }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
        NotificationCenter.default.post(name: .settingsChanged, object: nil, userInfo: ["key": "persona"])
    }

    /// Writes a template next to a freshly imported model (never overwrites).
    static func createTemplateIfMissing(for id: String, name: String) {
        guard let url = fileURL(for: id), !FileManager.default.fileExists(atPath: url.path) else { return }
        try? template(name: name).write(to: url, atomically: true, encoding: .utf8)
    }

    /// The character's name: the first "# Heading", else a "Name:" line.
    static func name(in text: String?) -> String? {
        guard let text else { return nil }
        for raw in text.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("# ") { return String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces) }
            if line.lowercased().hasPrefix("name:") { return String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces) }
        }
        return nil
    }

    private static let templateMarker = "<!-- template: replace the hints below -->"

    private static func isUntouchedTemplate(_ text: String) -> Bool { text.contains(templateMarker) }

    static func template(name: String) -> String {
        """
        # \(name)
        \(templateMarker)

        ## Who she is
        (What kind of being is she? Age/look in a sentence, where she comes from, what she's doing on the user's desktop.)

        ## Personality
        (Three to six traits, e.g. cheerful, a little shy, teases the user, gets flustered easily.)

        ## How she talks
        (Speaking style: short or long sentences, formal or casual, catchphrases, does she call herself by name,
        how she addresses the user, emoji or not, which language.)

        ## Likes and dislikes
        (Favourite things, hobbies, things she hates.)

        ## Relationship with the user
        (Friend, assistant, little sister, rival…? How she shows she cares.)

        ## Never
        (Things she should never say or do.)

        """
    }
}
