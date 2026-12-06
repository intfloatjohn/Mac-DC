import Foundation

/// One line in Chat History.
struct ChatEntry: Codable {
    enum Speaker: String, Codable { case user, companion }
    let time: Date
    let speaker: Speaker
    let text: String
}

/// A character's saved conversation, kept per character in Application Support/Mac-DC/History/:
/// the Chat History log (what was said, for you to read), the agent's working context (the messages the model
/// sees) and its memory: a summary of older conversation that auto-compaction folds the context into.
final class ChatStore {
    private(set) var log: [ChatEntry] = []
    /// The model's message list (OpenAI chat format), oldest first.
    var context: [[String: Any]] = []
    /// What she remembers from earlier conversation (written by compaction).
    var summary = ""
    let fileURL: URL

    static let maxLogEntries = 3000

    static var directory: URL {
        if let d = ProcessInfo.processInfo.environment["COMPANION_HISTORY_DIR"] { return URL(fileURLWithPath: d) }
        return Assets.supportDirectory.appendingPathComponent("History")
    }

    private struct Saved: Codable {
        var log: [ChatEntry]
        var summary: String
        var context: String          // JSON array of messages
    }

    init(character id: String) {
        fileURL = Self.directory.appendingPathComponent(Self.fileName(for: id))
        guard let data = try? Data(contentsOf: fileURL),
              let saved = try? Self.decoder.decode(Saved.self, from: data) else { return }
        log = saved.log
        summary = saved.summary
        if let d = saved.context.data(using: .utf8), let ctx = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] {
            context = Self.sanitized(ctx)
        }
    }

    func append(_ speaker: ChatEntry.Speaker, _ text: String) {
        log.append(ChatEntry(time: Date(), speaker: speaker, text: text))
        if log.count > Self.maxLogEntries { log.removeFirst(log.count - Self.maxLogEntries) }
        save()
    }

    /// Clears the Chat History log; she still remembers the conversation.
    func clearLog() { log.removeAll(); save() }

    /// Clears everything: the log, the working context and the memory summary.
    func forgetEverything() { log.removeAll(); context.removeAll(); summary = ""; save() }

    func save() {
        let ctx = (try? JSONSerialization.data(withJSONObject: context)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        guard let data = try? Self.encoder.encode(Saved(log: log, summary: summary, context: ctx)) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }

    // MARK: Helpers

    private static let encoder: JSONEncoder = { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = .prettyPrinted; return e }()
    private static let decoder: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()

    /// "lilith.json", or "<model folder>-<hash>.json" for imported models (paths can be long and repeat folder names).
    static func fileName(for id: String) -> String {
        if id == CharacterCatalog.lilith { return "lilith.json" }
        var h: UInt64 = 0xcbf29ce484222325
        for b in id.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        let folder = CharacterCatalog.modelFolder(for: id)?.lastPathComponent ?? "character"
        let safe = folder.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? String($0) : "_" }.joined()
        return "\(safe)-\(String(h, radix: 16).prefix(8)).json"
    }

    /// One message in the portable OpenAI chat format, or nil if it carries nothing. Providers differ in what they
    /// return and what they accept: e.g. some end a turn with a bare {"role": "assistant"} (no text, no tool call),
    /// which others (DeepSeek) reject with HTTP 400, and provider-specific fields (reasoning_content, refusal,
    /// annotations…) may not be accepted by another model. Keeping the history portable lets you switch models.
    static func portable(_ m: [String: Any]) -> [String: Any]? {
        guard let role = m["role"] as? String else { return nil }
        let content = (m["content"] as? String) ?? ""
        switch role {
        case "assistant":
            var out: [String: Any] = ["role": "assistant"]
            var calls: [[String: Any]] = []
            for c in (m["tool_calls"] as? [[String: Any]]) ?? [] {
                guard let id = c["id"] as? String, let f = c["function"] as? [String: Any], let name = f["name"] as? String else { continue }
                var args = "{}"
                if let s = f["arguments"] as? String { args = s }
                else if let o = f["arguments"], JSONSerialization.isValidJSONObject(o),
                        let d = try? JSONSerialization.data(withJSONObject: o), let s = String(data: d, encoding: .utf8) { args = s }
                calls.append(["id": id, "type": "function", "function": ["name": name, "arguments": args]])
            }
            if !calls.isEmpty { out["tool_calls"] = calls }
            if !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { out["content"] = content }
            else if calls.isEmpty { return nil }                 // nothing said, nothing done
            else { out["content"] = NSNull() }
            return out
        case "tool":
            guard let id = m["tool_call_id"] as? String else { return nil }
            return ["role": "tool", "tool_call_id": id, "content": content.isEmpty ? "ok" : content]
        case "user", "system":
            return content.isEmpty ? nil : ["role": role, "content": content]
        default:
            return nil
        }
    }

    /// Portable messages only, and a context saved mid-turn (app quit while a tool call was running) would be
    /// rejected by the model: cut it back to the last complete exchange, and never start with anything but a user message.
    static func sanitized(_ raw: [[String: Any]]) -> [[String: Any]] {
        let messages = raw.compactMap(portable)
        var out: [[String: Any]] = []
        var i = 0
        while i < messages.count {
            let m = messages[i]
            if let calls = m["tool_calls"] as? [[String: Any]], !calls.isEmpty {
                let ids = Set(calls.compactMap { $0["id"] as? String })
                var j = i + 1
                var answered = Set<String>()
                while j < messages.count, (messages[j]["role"] as? String) == "tool" {
                    if let id = messages[j]["tool_call_id"] as? String { answered.insert(id) }
                    j += 1
                }
                guard ids.isSubset(of: answered) else { break }
                out.append(contentsOf: messages[i..<j])
                i = j
                continue
            }
            if (m["role"] as? String) == "tool" { i += 1; continue }     // orphaned result
            out.append(m)
            i += 1
        }
        while let first = out.first, (first["role"] as? String) != "user" { out.removeFirst() }
        return out
    }
}
