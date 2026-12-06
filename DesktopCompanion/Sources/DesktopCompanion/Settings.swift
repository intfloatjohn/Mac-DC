import Foundation

extension Notification.Name {
    static let settingsChanged = Notification.Name("CompanionSettingsChanged")
}

/// User settings, persisted in UserDefaults. Every change posts `.settingsChanged` (userInfo["key"]).
final class Settings {
    static let shared = Settings()
    private let d = UserDefaults.standard

    private static let defaults: [String: Any] = [
        "character": "spine:lilith",   // or "live2d:<path to .model3.json>"
        "scale": 1.0,
        "alwaysOnTop": true,
        "loopMinutes": 30.0,        // proactive agent check-in; 0 = off
        "maxSteps": 12,
        "compactAfter": 40,         // summarise older conversation into memory past this many messages; 0 = just drop old ones
        "greetOnLaunch": true,
        "fidgets": true,
        "fidgetSeconds": 30.0,      // average gap between idle fidgets
        "clickReactions": true,
        "wander": false,
        "wanderMinutes": 10.0,
        "bubbleLinger": 1.0,
        "perch": true,              // sit on top of the frontmost window
        "airThickness": 0.5,        // 0 thin … 1 thick: falling speed, hair/dress drag and settling
        "swing": 0.5,               // how strongly hair and dress react to being moved (0 = barely, 1 = a lot)
        "sleepEnabled": true,
        "sleepStart": 23 * 60,      // minutes after midnight
        "sleepEnd": 7 * 60,
        "restEnabled": false,
        "restStart": 12 * 60 + 30,
        "restEnd": 13 * 60 + 30,
        "daylightEnabled": true,
        "sunrise": 6 * 60 + 30,
        "sunset": 18 * 60 + 30,
        "daylightStrength": 1.0,
        "windowAwareness": false,   // privacy: off until the user opts in
        "includeTitle": false,
        "reactToWindow": false,
        "reactCooldownMinutes": 5.0,
        "ignoredApps": "1Password, Keychain Access",
    ]

    init() {
        d.register(defaults: Self.defaults)
        // Mac-DC.app has its own defaults domain (its bundle id); on first launch adopt the settings of a
        // previous `swift run` build so schedules, character and preferences carry over.
        if Bundle.main.bundleIdentifier != nil, !d.bool(forKey: "migratedFromCLI"),
           let old = UserDefaults.standard.persistentDomain(forName: "DesktopCompanion") {
            for (k, v) in old where d.object(forKey: k) == nil || Self.defaults[k] != nil { d.set(v, forKey: k) }
            d.set(true, forKey: "migratedFromCLI")
        }
    }

    /// Typed reads never crash on a mismatched stored type (e.g. a value written with `defaults write`).
    private func get<T>(_ k: String) -> T {
        switch T.self {
        case is Double.Type: return d.double(forKey: k) as! T
        case is Int.Type: return d.integer(forKey: k) as! T
        case is Bool.Type: return d.bool(forKey: k) as! T
        case is String.Type: return (d.string(forKey: k) ?? (Self.defaults[k] as? String ?? "")) as! T
        default: return (d.object(forKey: k) as? T) ?? (Self.defaults[k] as! T)
        }
    }
    private func put(_ k: String, _ v: Any) {
        d.set(v, forKey: k)
        NotificationCenter.default.post(name: .settingsChanged, object: self, userInfo: ["key": k])
    }

    var character: String { get { get("character") } set { put("character", newValue) } }
    var scale: Double { get { get("scale") } set { put("scale", min(1.6, max(0.4, newValue))) } }
    var alwaysOnTop: Bool { get { get("alwaysOnTop") } set { put("alwaysOnTop", newValue) } }
    var loopMinutes: Double { get { get("loopMinutes") } set { put("loopMinutes", max(0, newValue)) } }
    var maxSteps: Int { get { get("maxSteps") } set { put("maxSteps", min(30, max(1, newValue))) } }
    var compactAfter: Int { get { get("compactAfter") } set { put("compactAfter", min(200, max(0, newValue))) } }
    var greetOnLaunch: Bool { get { get("greetOnLaunch") } set { put("greetOnLaunch", newValue) } }
    var fidgets: Bool { get { get("fidgets") } set { put("fidgets", newValue) } }
    var fidgetSeconds: Double { get { get("fidgetSeconds") } set { put("fidgetSeconds", max(8, newValue)) } }
    var clickReactions: Bool { get { get("clickReactions") } set { put("clickReactions", newValue) } }
    var perch: Bool { get { get("perch") } set { put("perch", newValue) } }
    var swing: Double { get { get("swing") } set { put("swing", min(1, max(0, newValue))) } }
    var airThickness: Double { get { get("airThickness") } set { put("airThickness", min(1, max(0, newValue))) } }
    var wander: Bool { get { get("wander") } set { put("wander", newValue) } }
    var wanderMinutes: Double { get { get("wanderMinutes") } set { put("wanderMinutes", max(1, newValue)) } }
    var bubbleLinger: Double { get { get("bubbleLinger") } set { put("bubbleLinger", min(4, max(0.4, newValue))) } }
    var sleepEnabled: Bool { get { get("sleepEnabled") } set { put("sleepEnabled", newValue) } }
    var sleepStart: Int { get { get("sleepStart") } set { put("sleepStart", newValue) } }
    var sleepEnd: Int { get { get("sleepEnd") } set { put("sleepEnd", newValue) } }
    var restEnabled: Bool { get { get("restEnabled") } set { put("restEnabled", newValue) } }
    var restStart: Int { get { get("restStart") } set { put("restStart", newValue) } }
    var restEnd: Int { get { get("restEnd") } set { put("restEnd", newValue) } }
    var daylightEnabled: Bool { get { get("daylightEnabled") } set { put("daylightEnabled", newValue) } }
    var sunrise: Int { get { get("sunrise") } set { put("sunrise", newValue) } }
    var sunset: Int { get { get("sunset") } set { put("sunset", newValue) } }
    var daylightStrength: Double { get { get("daylightStrength") } set { put("daylightStrength", min(1, max(0, newValue))) } }
    var windowAwareness: Bool { get { get("windowAwareness") } set { put("windowAwareness", newValue) } }
    var includeTitle: Bool { get { get("includeTitle") } set { put("includeTitle", newValue) } }
    var reactToWindow: Bool { get { get("reactToWindow") } set { put("reactToWindow", newValue) } }
    var reactCooldownMinutes: Double { get { get("reactCooldownMinutes") } set { put("reactCooldownMinutes", max(1, newValue)) } }
    var ignoredApps: String { get { get("ignoredApps") } set { put("ignoredApps", newValue) } }

    // MARK: Sitting posture, per character

    func posture(for character: String) -> Posture {
        guard let data = d.data(forKey: "posture." + character),
              let p = try? JSONDecoder().decode(Posture.self, from: data) else { return Posture() }
        return p
    }

    func setPosture(_ p: Posture, for character: String) {
        if let data = try? JSONEncoder().encode(p) { d.set(data, forKey: "posture." + character) }
        NotificationCenter.default.post(name: .settingsChanged, object: self, userInfo: ["key": "posture"])
    }

    func resetPosture(for character: String) {
        d.removeObject(forKey: "posture." + character)
        NotificationCenter.default.post(name: .settingsChanged, object: self, userInfo: ["key": "posture"])
    }

    var ignoredAppList: [String] {
        ignoredApps.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
    }

    func resetAll() {
        for k in Self.defaults.keys { d.removeObject(forKey: k) }
        NotificationCenter.default.post(name: .settingsChanged, object: self, userInfo: ["key": "*"])
    }
}

// MARK: - Schedule helpers

enum Life: String { case awake, resting, sleeping }

enum Schedule {
    static func minutesNow(_ date: Date = Date()) -> Int {
        let c = Calendar.current.dateComponents([.hour, .minute], from: date)
        return (c.hour ?? 0) * 60 + (c.minute ?? 0)
    }

    /// True if `m` is inside [start, end), where the window may wrap past midnight.
    static func inWindow(_ m: Int, _ start: Int, _ end: Int) -> Bool {
        if start == end { return false }
        return start < end ? (m >= start && m < end) : (m >= start || m < end)
    }

    static func scheduledLife(_ s: Settings = .shared, at date: Date = Date()) -> Life {
        let m = minutesNow(date)
        if s.sleepEnabled && inWindow(m, s.sleepStart, s.sleepEnd) { return .sleeping }
        if s.restEnabled && inWindow(m, s.restStart, s.restEnd) { return .resting }
        return .awake
    }

    static func format(_ minutes: Int) -> String { String(format: "%02d:%02d", (minutes / 60) % 24, minutes % 60) }
}

enum Daylight {
    typealias RGB = (r: Float, g: Float, b: Float)
    private static let night: RGB = (0.60, 0.68, 0.95)
    private static let warm: RGB = (1.00, 0.84, 0.72)
    private static let day: RGB = (1, 1, 1)

    /// Multiplicative colour for the character at `minutes` after midnight; white = unchanged.
    static func tint(minutes: Double, sunrise: Int, sunset: Int, strength: Double) -> RGB {
        guard sunrise < sunset else { return day }
        let sr = Double(sunrise), ss = Double(sunset)
        let keys: [(Double, RGB)] = [(sr - 45, night), (sr, warm), (sr + 60, day), (ss - 60, day), (ss, warm), (ss + 45, night)]
        var c: RGB
        if minutes <= keys[0].0 || minutes >= keys[keys.count - 1].0 { c = night }
        else {
            c = day
            for i in 0..<keys.count - 1 where minutes >= keys[i].0 && minutes <= keys[i + 1].0 {
                let t = Float((minutes - keys[i].0) / (keys[i + 1].0 - keys[i].0))
                let a = keys[i].1, b = keys[i + 1].1
                c = (a.r + (b.r - a.r) * t, a.g + (b.g - a.g) * t, a.b + (b.b - a.b) * t)
            }
        }
        let k = Float(strength)
        return (1 + (c.r - 1) * k, 1 + (c.g - 1) * k, 1 + (c.b - 1) * k)
    }

    static func phaseName(minutes: Int, sunrise: Int, sunset: Int) -> String {
        if minutes < sunrise - 45 || minutes >= sunset + 45 { return "night" }
        if minutes < sunrise + 60 { return "dawn" }
        if minutes < sunset - 60 { return "daytime" }
        return "dusk"
    }
}

/// How a character sits on a window (Lilith only; Live2D characters do not sit).
struct Posture: Codable, Equatable {
    /// Extra seat height in skeleton units (+ = sits lower on the window).
    var seatOffset: Double = 0
}
