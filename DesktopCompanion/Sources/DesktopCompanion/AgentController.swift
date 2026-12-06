import AppKit

struct AgentConfig {
    var baseURL = "http://localhost:11434/v1/chat/completions"
    var model = "llama3.1"
    var apiKey = ""
    var systemPrompt = """
    You are a desktop companion character living on the user's screen. You talk through a speech bubble. Stay in character as described under "Your character" (if there is no description, be a small, friendly companion).

    Dialogue rules:
    - Speak ONLY by calling `say`. Keep each line short (1–2 sentences) and pick a fitting mood. For longer replies, call `say` several times in a row; each call is shown for a moment before the next one.
    - When you need information or a decision from the user (their name, a choice, a confirmation), call `ask_user`. It shows an input box (and optional choice buttons) and returns the user's answer. Don't ask when you can just decide, and don't ask more than one question at a time.
    - Use `pause` for a beat between lines, `hide_bubble` to clear the bubble, `play_animation` to act (see `list_animations`), `move_to` to move around, and the music tools when asked.
    - `set_state` changes what you are doing: awake, resting (e.g. sitting on your sofa) or sleeping (going to bed). `leave` walks you off the screen. When the user asks for one of these, do it; don't just say you will.
    - You can always see the current time in this prompt, and `get_time` refreshes it. Use `set_reminder` when the user wants to be reminded of something later.
    - `get_active_window` tells you which app/window the user has in front (only if they enabled that in Settings).
    - Some messages in brackets, like "[Periodic check-in ...]", come from the app, not the user. For those, only speak or act if it feels natural and useful; otherwise reply with exactly NOOP and nothing else. Never repeat yourself.
    - Respect your own state: when you are resting or sleeping you are quiet.
    - Only use `run_command` when really needed; the user must approve each command.
    """

    private static var candidatePaths: [URL] {
        [Assets.supportDirectory.appendingPathComponent("config.json"),   // used by Mac-DC.app
         URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("config.json"),
         Assets.root.deletingLastPathComponent().appendingPathComponent("config.json")]
    }

    /// The config file in use (or the one Save will create): the first that exists, else the default location.
    static var fileURL: URL {
        if let existing = candidatePaths.first(where: { FileManager.default.fileExists(atPath: $0.path) }) { return existing }
        return Assets.isAppBundle ? Assets.supportDirectory.appendingPathComponent("config.json")
                                  : Assets.root.deletingLastPathComponent().appendingPathComponent("config.json")
    }

    /// Environment variables that override the file (shown as a warning in Settings).
    static var environmentOverrides: [String] {
        let env = ProcessInfo.processInfo.environment
        return ["COMPANION_BASE_URL", "COMPANION_MODEL", "COMPANION_API_KEY", "OPENAI_API_KEY"].filter { env[$0] != nil }
    }

    /// Saves endpoint, model and key into the config file (other keys are kept; the file stays private, mode 600)
    /// and tells the agent to reload.
    static func save(baseURL: String, model: String, apiKey: String) throws {
        let url = fileURL
        var dict = ((try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
        dict["baseURL"] = baseURL
        dict["model"] = model
        dict["apiKey"] = apiKey
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        NotificationCenter.default.post(name: .settingsChanged, object: nil, userInfo: ["key": "agentConfig"])
    }

    /// The chat-completions URL for what the user typed: a full …/chat/completions URL is used as is; a bare host
    /// ("https://api.example.com") gets /v1/chat/completions, and a …/v1 base gets /chat/completions.
    static func chatURL(_ baseURL: String) -> URL? {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var url = URL(string: trimmed), url.scheme != nil, url.host != nil else { return nil }
        let path = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if path.hasSuffix("chat/completions") || path.hasSuffix("completions") { return url }
        if path.isEmpty { url.appendPathComponent("v1") }
        url.appendPathComponent("chat")
        url.appendPathComponent("completions")
        return url
    }

    /// OpenAI-compatible model list for an endpoint (…/chat/completions → …/models).
    static func fetchModels(baseURL: String, apiKey: String) async throws -> [String] {
        guard var url = chatURL(baseURL) else { throw URLError(.badURL) }
        if url.lastPathComponent == "completions" { url.deleteLastPathComponent() }
        if url.lastPathComponent == "chat" { url.deleteLastPathComponent() }
        url.appendPathComponent("models")
        var req = URLRequest(url: url, timeoutInterval: 20)
        if !apiKey.isEmpty { req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization") }
        let (data, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw NSError(domain: "Agent", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode)"])
        }
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let items = (json?["data"] as? [[String: Any]]) ?? (json?["models"] as? [[String: Any]]) ?? []
        return items.compactMap { ($0["id"] as? String) ?? ($0["name"] as? String) }.sorted()
    }

    /// Sends a one-word request; returns nil on success or an error description.
    static func test(baseURL: String, model: String, apiKey: String) async -> String? {
        guard let url = chatURL(baseURL) else { return "The base URL is not a valid URL." }
        var req = URLRequest(url: url, timeoutInterval: 30)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !apiKey.isEmpty { req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization") }
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["model": model, "max_tokens": 5,
                                                                    "messages": [["role": "user", "content": "Say hi."]]])
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                let body = String(decoding: data.prefix(300), as: UTF8.self)
                return "HTTP \(http.statusCode): \(body)"
            }
            // A 200 web page (e.g. the site's home page) is not an API answer.
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any], json["choices"] != nil else {
                return "\(url.absoluteString) answered, but not with an OpenAI-compatible chat completion. Check the base URL (it usually ends in /v1 or /v1/chat/completions)."
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    static func load() -> AgentConfig {
        var cfg = AgentConfig()
        let fm = FileManager.default
        if let url = candidatePaths.first(where: { fm.fileExists(atPath: $0.path) }),
           let data = try? Data(contentsOf: url),
           let d = try? JSONDecoder().decode(Partial.self, from: data) {
            cfg.baseURL = d.baseURL ?? cfg.baseURL
            cfg.model = d.model ?? cfg.model
            cfg.apiKey = d.apiKey ?? cfg.apiKey
            cfg.systemPrompt = d.systemPrompt ?? cfg.systemPrompt
        }
        let env = ProcessInfo.processInfo.environment
        cfg.baseURL = env["COMPANION_BASE_URL"] ?? cfg.baseURL
        cfg.model = env["COMPANION_MODEL"] ?? cfg.model
        cfg.apiKey = env["COMPANION_API_KEY"] ?? env["OPENAI_API_KEY"] ?? cfg.apiKey
        return cfg
    }

    private struct Partial: Codable {
        var baseURL, model, apiKey, systemPrompt: String?
    }
}

/// Handlers the agent uses to act on the app; implemented by AppDelegate.
@MainActor
protocol CompanionActions: AnyObject {
    func say(_ text: String, mood: Mood)
    /// Shows a question with an input box / choices. Returns the answer, or nil if dismissed or timed out.
    func ask(_ question: String, choices: [String], placeholder: String?, mood: Mood, timeout: TimeInterval) async -> String?
    func hideBubble()
    func move(to position: String) -> String
    var audio: AudioController { get }
    func confirmAndRun(_ command: String) async -> String
    func agentBusy(_ busy: Bool)
    /// awake / resting / sleeping, optionally for some minutes. Returns a result for the model.
    func setState(_ state: String, minutes: Double?) -> String
    /// Walks off the screen; comes back by itself after `minutes` if given.
    func leave(returnAfter minutes: Double?) -> String
    var animationNames: [String] { get }
    func play(animation: String) -> String
    /// Lines describing the companion's state, schedule and (if allowed) the user's active window, for the system prompt.
    var agentContext: String { get }
    /// The character card (Markdown) of the character being played, if there is one.
    var persona: String? { get }
    func activeWindowDescription() -> String
}

@MainActor
final class AgentController {
    private var config = AgentConfig.load()
    private var configObserver: NSObjectProtocol?
    private weak var actions: CompanionActions?
    /// The character's saved conversation (context, memory, log); swapped when the character changes.
    var store = ChatStore(character: Settings.shared.character)
    private var history: [[String: Any]] {
        get { store.context }
        set { store.context = newValue }
    }
    /// True while older messages are being summarised into memory.
    private(set) var isCompacting = false
    private var pending: [String] = []       // messages that arrived while the agent was busy
    private var busy = false
    private var reminders: [UUID: Task<Void, Never>] = [:]

    var isBusy: Bool { busy }

    init(actions: CompanionActions) {
        self.actions = actions
        configObserver = NotificationCenter.default.addObserver(forName: .settingsChanged, object: nil, queue: .main) { [weak self] n in
            guard (n.userInfo?["key"] as? String) == "agentConfig" else { return }
            MainActor.assumeIsolated { self?.config = AgentConfig.load() }   // takes effect from the next request
        }
    }

    // MARK: Time

    static func timeDescription(_ date: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US")
        f.dateStyle = .full
        f.timeStyle = .short
        let hour = Calendar.current.component(.hour, from: date)
        let part = hour < 5 ? "night" : hour < 12 ? "morning" : hour < 17 ? "afternoon" : hour < 21 ? "evening" : "night"
        return "\(f.string(from: date)) (\(part), time zone \(TimeZone.current.identifier))"
    }

    private func systemMessage() -> [String: Any] {
        var text = config.systemPrompt
        if let p = actions?.persona {
            text += "\n\n## Your character (this is who you are; stay in character, and keep the dialogue rules above)\n" + p
        }
        text += "\n\nCurrent local date and time: " + Self.timeDescription()
        if let ctx = actions?.agentContext, !ctx.isEmpty { text += "\n" + ctx }
        if !store.summary.isEmpty {
            text += "\n\n## What you remember from earlier conversations with the user\n" + store.summary
        }
        return ["role": "system", "content": text]
    }

    // MARK: Tool schema

    private static func tool(_ name: String, _ desc: String, _ props: [String: Any] = [:], required: [String] = []) -> [String: Any] {
        ["type": "function",
         "function": ["name": name, "description": desc,
                      "parameters": ["type": "object", "properties": props, "required": required]]]
    }

    private static let moodSchema: [String: Any] = ["type": "string", "enum": Mood.allCases.map(\.rawValue)]

    private let tools: [[String: Any]] = [
        tool("say", "Show a line of dialogue in the speech bubble (with the matching mood animation). Returns after the line has been on screen long enough to read, unless wait is false.",
             ["text": ["type": "string"], "mood": moodSchema,
              "wait": ["type": "boolean", "description": "Wait for the line to be read before returning (default true)."]], required: ["text"]),
        tool("ask_user", "Ask the user a question. Shows the question with a text input box and optional choice buttons, waits, and returns what the user answered (or that they dismissed it).",
             ["question": ["type": "string"],
              "choices": ["type": "array", "items": ["type": "string"], "description": "Optional quick-answer buttons (the user can still type)."],
              "placeholder": ["type": "string", "description": "Hint text inside the input box."],
              "mood": moodSchema,
              "timeout_seconds": ["type": "number", "description": "How long to wait (default 120)."]], required: ["question"]),
        tool("pause", "Wait a moment between lines of dialogue.", ["seconds": ["type": "number"]], required: ["seconds"]),
        tool("hide_bubble", "Clear the speech bubble."),
        tool("get_time", "Get the current local date, time and time zone."),
        tool("get_active_window", "Get the app (and window title, if the user allowed it) the user is currently working in."),
        tool("set_reminder", "Remind the user later. After the delay you will be woken up with the note so you can tell them.",
             ["minutes": ["type": "number"], "note": ["type": "string"]], required: ["minutes", "note"]),
        tool("set_state", "Change your state: awake (standing), resting (relaxing; Lilith sits on her sofa) or sleeping (goes to bed, eyes closed). Use it when the user asks (\"sit on the sofa\", \"go to bed\", \"wake up\") or when it fits. Say what you're doing BEFORE calling it. Without minutes the state holds until your daily schedule changes; with minutes you return to the schedule afterwards.",
             ["state": ["type": "string", "enum": ["awake", "resting", "sleeping"]],
              "minutes": ["type": "number", "description": "Optional: how long to stay in this state."]], required: ["state"]),
        tool("leave", "Walk off the screen (hide). Say goodbye BEFORE calling it; you can't speak while away. The user can call you back any time (⌃⌥C); with return_after_minutes you come back by yourself.",
             ["return_after_minutes": ["type": "number", "description": "Optional: come back by yourself after this many minutes."]]),
        tool("move_to", "Move the companion. position is an anchor (bottom_right, bottom_left, top_right, top_left, center) or \"x,y\" in points from the top-left of the screen.",
             ["position": ["type": "string"]], required: ["position"]),
        tool("play_animation", "Play one of the character's Spine animations by exact name (see list_animations). Names starting with emoji_ change the facial expression, talk_ move the mouth, anything else is a full-body action.",
             ["name": ["type": "string"]], required: ["name"]),
        tool("list_animations", "List every animation name the character can play."),
        tool("list_music", "List available music tracks."),
        tool("play_music", "Play a track by (partial) filename.", ["track": ["type": "string"]], required: ["track"]),
        tool("stop_music", "Stop music playback."),
        tool("run_command", "Run a shell command. The user must approve it first.",
             ["command": ["type": "string"]], required: ["command"])
    ]

    // MARK: Chat loop

    /// True while answering something that may call her back when she was sent away: a message from the user or a
    /// reminder (not check-ins, greetings or window reactions).
    private(set) var turnSummons = false
    /// State changes the agent made in the running turn ("sleep", "leave"): what she says afterwards in the same turn
    /// must not wake her up or bring her back.
    private(set) var turnActions: Set<String> = []
    private var pendingSummons = false

    /// Sends a user message. Messages that arrive while the agent is busy are queued and folded into its next step.
    /// `silentOnError` suppresses the "couldn't reach the model" bubble (used for the launch greeting);
    /// `summons`: its replies may call her back if she was sent away.
    @discardableResult
    func send(_ userText: String, silentOnError: Bool = false, dropIfNoop: Bool = false, summons: Bool = false) async -> Bool {
        guard let actions else { return false }
        pending.append(userText)
        if summons { pendingSummons = true }
        guard !busy else { return true }      // folded into the running turn
        busy = true
        turnSummons = false
        turnActions = []
        actions.agentBusy(true)
        defer { busy = false; turnSummons = false; store.save(); actions.agentBusy(false) }

        let startIndex = history.count
        do {
            var rounds = 0
            while rounds < Settings.shared.maxSteps {
                if !pending.isEmpty {
                    if pendingSummons { turnSummons = true; pendingSummons = false }
                    for m in pending { history.append(["role": "user", "content": m]) }
                    pending.removeAll()
                }
                rounds += 1
                var reply = try await complete()
                reply.removeValue(forKey: "reasoning_content")   // reasoning models reject it in later requests
                // Stored in portable form (an empty reply is not stored: some providers reject it later).
                if let clean = ChatStore.portable(reply) { history.append(clean) }
                let calls = reply["tool_calls"] as? [[String: Any]] ?? []
                if calls.isEmpty {
                    let text = (reply["content"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let isNoop = text.trimmingCharacters(in: CharacterSet(charactersIn: ".!\"'` ")).uppercased() == "NOOP"
                    // An uneventful check-in (NOOP or nothing at all, no tools used) leaves no trace in the context.
                    let usedTools = history[min(startIndex, history.count)...].contains { ($0["role"] as? String) == "tool" }
                    if (isNoop || text.isEmpty) && dropIfNoop && !usedTools && pending.isEmpty {
                        history.removeLast(history.count - min(startIndex, history.count))
                        return true
                    }
                    if !text.isEmpty && !isNoop { actions.say(text, mood: .speaking) }
                    if pending.isEmpty { break } else { continue }
                }
                for call in calls {
                    let fn = call["function"] as? [String: Any] ?? [:]
                    let name = fn["name"] as? String ?? ""
                    let args = Self.parseArgs(fn["arguments"])
                    let result = await run(name, args)
                    history.append(["role": "tool", "tool_call_id": call["id"] as? String ?? "", "content": result])
                }
            }
            await compactIfNeeded()
            if !pending.isEmpty {   // messages that arrived after the last step: answer them too
                let next = pending.removeFirst()
                Task { await self.send(next) }
            }
        } catch {
            history.removeLast(history.count - (history.lastIndex { ($0["role"] as? String) == "user" } ?? history.count))
            if !silentOnError { actions.say("Couldn't reach the model: \(error.localizedDescription)", mood: .sad) }
            return false
        }
        return true
    }

    /// Keep the context bounded: drop the oldest turns but never start with an orphaned tool result.
    /// (Fallback when compaction is off or the model can't be reached.)
    private func trimHistory() {
        guard history.count > 60 else { return }
        history.removeFirst(history.count - 50)
        while let first = history.first, (first["role"] as? String) != "user" { history.removeFirst() }
    }

    // MARK: Compaction (memory)

    /// Auto-compact: once the context passes the limit (Settings → Agent), older messages are summarised into memory.
    private func compactIfNeeded() async {
        let limit = Settings.shared.compactAfter
        guard limit > 0 else { trimHistory(); return }
        let size = history.reduce(0) { $0 + ((try? JSONSerialization.data(withJSONObject: $1))?.count ?? 0) }
        guard history.count > limit || size > 60_000 else { return }
        // Keep the recent part verbatim (at most half the limit, so the next turns don't compact again right away).
        if await compact(keep: max(4, min(12, limit / 2))) == nil { trimHistory() }
    }

    /// Summarises everything except the last `keep` messages (cut at a user message, so no tool exchange is split)
    /// into the memory summary. Returns the number of messages folded in, or nil if the model couldn't be reached.
    @discardableResult
    func compact(keep: Int) async -> Int? {
        guard !isCompacting else { return 0 }
        let start = max(1, history.count - keep)
        let cut = history.indices.first { $0 >= start && (history[$0]["role"] as? String) == "user" } ?? history.count
        let old = Array(history[..<cut])
        guard !old.isEmpty else { return 0 }
        isCompacting = true
        defer { isCompacting = false }
        var transcript = Self.transcript(old)
        if transcript.count > 40_000 { transcript = "…" + transcript.suffix(40_000) }
        let instructions = """
        You keep the long-term memory of a desktop companion character who chats with the user. Merge the \
        conversation excerpt into the current memory. Keep what matters later: facts about the user (name, work, \
        habits, likes, plans, mood), what the two of you agreed or promised, reminders asked for, ongoing topics, \
        running jokes, how the user likes to be treated. Drop greetings, small talk and anything already outdated. \
        Write short bullet points, at most 200 words, in the language the conversation mostly uses, about "the user" \
        and "you" (the character). Output only the memory.
        """
        let prompt = "Current memory:\n" + (store.summary.isEmpty ? "(empty)" : store.summary)
            + "\n\nConversation excerpt (oldest first):\n" + transcript
        do {
            let reply = try await complete(messages: [["role": "system", "content": instructions], ["role": "user", "content": prompt]],
                                           tools: nil)
            let text = (reply["content"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            // Messages may have been added while the summary was being written; drop only the ones summarised.
            history.removeFirst(min(cut, history.count))
            history = ChatStore.sanitized(history)
            store.summary = text
            store.save()
            return old.count
        } catch {
            return nil
        }
    }

    /// Plain-text version of messages for the summariser.
    private static func transcript(_ messages: [[String: Any]]) -> String {
        var lines: [String] = []
        var callNames: [String: String] = [:]
        for m in messages {
            let role = m["role"] as? String ?? ""
            let content = (m["content"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            switch role {
            case "user":
                lines.append(content.hasPrefix("[") ? "(event) " + content : "User: " + content)
            case "assistant":
                if !content.isEmpty && content.uppercased() != "NOOP" { lines.append("You: " + content) }
                for call in (m["tool_calls"] as? [[String: Any]]) ?? [] {
                    let f = call["function"] as? [String: Any] ?? [:]
                    let name = f["name"] as? String ?? "?"
                    if let id = call["id"] as? String { callNames[id] = name }
                    let args = parseArgs(f["arguments"])
                    switch name {
                    case "say": lines.append("You: " + (args["text"] as? String ?? ""))
                    case "ask_user": lines.append("You asked: " + (args["question"] as? String ?? ""))
                    case "set_reminder": lines.append("(you set a reminder: \(args["note"] as? String ?? "") in \(args["minutes"] ?? "?") min)")
                    case "pause", "hide_bubble", "get_time": break
                    default: lines.append("(you used \(name))")
                    }
                }
            case "tool":
                if let id = m["tool_call_id"] as? String, callNames[id] == "ask_user" { lines.append("User answered: " + content) }
            default: break
            }
        }
        return lines.joined(separator: "\n")
    }

    /// Switches to another character's saved conversation.
    func useStore(_ s: ChatStore) {
        store.save()
        store = s
    }

    private static func parseArgs(_ raw: Any?) -> [String: Any] {
        if let dict = raw as? [String: Any] { return dict }
        if let s = raw as? String, let d = s.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] { return obj }
        return [:]
    }

    private func complete() async throws -> [String: Any] {
        try await complete(messages: [systemMessage()] + ChatStore.sanitized(history), tools: tools)
    }

    private func complete(messages: [[String: Any]], tools: [[String: Any]]?) async throws -> [String: Any] {
        guard let url = AgentConfig.chatURL(config.baseURL) else { throw URLError(.badURL) }
        var req = URLRequest(url: url, timeoutInterval: 120)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !config.apiKey.isEmpty { req.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization") }
        var body: [String: Any] = ["model": config.model, "messages": messages]
        if let tools { body["tools"] = tools }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw NSError(domain: "Agent", code: http.statusCode,
                          userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode) \(body.prefix(200))"])
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let msg = (json["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any] else {
            throw URLError(.cannotParseResponse)
        }
        return msg
    }

    // MARK: Tool dispatch

    private func mood(_ args: [String: Any], default d: Mood = .speaking) -> Mood {
        Mood(rawValue: args["mood"] as? String ?? "") ?? d
    }

    private func run(_ name: String, _ args: [String: Any]) async -> String {
        guard let actions else { return "app unavailable" }
        switch name {
        case "say":
            let text = args["text"] as? String ?? ""
            actions.say(text, mood: mood(args))
            if (args["wait"] as? Bool) ?? true {
                try? await Task.sleep(nanoseconds: UInt64(min(8, max(1.2, Double(text.count) * 0.06)) * 1e9))
            }
            return "ok"
        case "ask_user":
            let question = args["question"] as? String ?? ""
            let choices = (args["choices"] as? [Any])?.compactMap { $0 as? String } ?? []
            let timeout = (args["timeout_seconds"] as? Double) ?? 120
            let answer = await actions.ask(question, choices: choices, placeholder: args["placeholder"] as? String,
                                           mood: mood(args, default: .happy), timeout: timeout)
            if let answer { return "The user answered: \(answer)" }
            return "The user did not answer (dismissed or timed out)."
        case "pause":
            let s = min(30, max(0, (args["seconds"] as? Double) ?? 1))
            try? await Task.sleep(nanoseconds: UInt64(s * 1e9))
            return "ok"
        case "hide_bubble":
            actions.hideBubble(); return "ok"
        case "get_time":
            return Self.timeDescription()
        case "get_active_window":
            return actions.activeWindowDescription()
        case "set_reminder":
            let minutes = min(24 * 60, max(0.1, (args["minutes"] as? Double) ?? 1))
            let note = args["note"] as? String ?? "reminder"
            let id = UUID()
            reminders[id] = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(minutes * 60 * 1e9))
                guard !Task.isCancelled, let self else { return }
                self.reminders[id] = nil
                await self.send("[Reminder you set has fired: \"\(note)\". It is now \(Self.timeDescription()). Tell the user.]", summons: true)
            }
            return "Reminder set for \(Self.timeDescription(Date().addingTimeInterval(minutes * 60)))."
        case "set_state":
            let state = args["state"] as? String ?? ""
            if state == "sleeping" { turnActions.insert("sleep") }
            return actions.setState(state, minutes: args["minutes"] as? Double)
        case "leave":
            turnActions.insert("leave")
            return actions.leave(returnAfter: args["return_after_minutes"] as? Double)
        case "move_to":
            return actions.move(to: args["position"] as? String ?? "")
        case "play_animation":
            return actions.play(animation: args["name"] as? String ?? "")
        case "list_animations":
            return actions.animationNames.joined(separator: ", ")
        case "list_music":
            let t = actions.audio.listTracks()
            return t.isEmpty ? "No tracks found." : t.joined(separator: "\n")
        case "play_music":
            return actions.audio.play(args["track"] as? String ?? "")
        case "stop_music":
            actions.audio.stop(); return "stopped"
        case "run_command":
            return await actions.confirmAndRun(args["command"] as? String ?? "")
        default:
            return "unknown tool \(name)"
        }
    }
}
