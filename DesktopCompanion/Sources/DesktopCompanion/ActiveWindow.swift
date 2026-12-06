import AppKit
import ApplicationServices

/// Reads the frontmost app and (optionally) its focused window title.
enum ActiveWindow {
    struct Info { var app: String; var title: String? }

    static func current(includeTitle: Bool) -> Info? {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != getpid(), let name = app.localizedName else { return nil }
        return Info(app: name, title: includeTitle ? title(for: app.processIdentifier) : nil)
    }

    /// Window titles need Screen Recording (CGWindowList) or Accessibility permission; without either this is nil.
    private static func title(for pid: pid_t) -> String? {
        if let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
            for w in list where (w[kCGWindowOwnerPID as String] as? pid_t) == pid && (w[kCGWindowLayer as String] as? Int) == 0 {
                if let n = w[kCGWindowName as String] as? String, !n.isEmpty { return n }
            }
        }
        if AXIsProcessTrusted() {
            let el = AXUIElementCreateApplication(pid)
            var win: CFTypeRef?
            if AXUIElementCopyAttributeValue(el, kAXFocusedWindowAttribute as CFString, &win) == .success, let win {
                var t: CFTypeRef?
                if AXUIElementCopyAttributeValue(win as! AXUIElement, kAXTitleAttribute as CFString, &t) == .success,
                   let s = t as? String, !s.isEmpty { return s }
            }
        }
        return nil
    }

    // MARK: Window geometry (no permission needed; titles are not read here)

    struct Geometry { let id: Int; let pid: pid_t; let frame: CGRect }   // frame in Cocoa coordinates (origin bottom-left)

    private static func parse(_ w: [String: Any]) -> Geometry? {
        guard let id = w[kCGWindowNumber as String] as? Int, let pid = w[kCGWindowOwnerPID as String] as? pid_t,
              let b = w[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: b as CFDictionary) else { return nil }
        let primaryH = NSScreen.screens.first?.frame.height ?? 0
        return Geometry(id: id, pid: pid, frame: CGRect(x: r.minX, y: primaryH - r.maxY, width: r.width, height: r.height))
    }

    /// Ordinary windows (not ours, not tiny, not translucent) in front-to-back order.
    static func windows(minSize: CGSize = CGSize(width: 300, height: 160)) -> [Geometry] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [] }
        return list.compactMap { w in
            guard (w[kCGWindowLayer as String] as? Int) == 0, (w[kCGWindowAlpha as String] as? Double ?? 1) >= 0.9,
                  let g = parse(w), g.pid != getpid(), g.frame.width >= minSize.width, g.frame.height >= minSize.height else { return nil }
            return g
        }
    }

    /// The front-most window she can sit on: `fits` must accept it and nothing in front may cover the middle of its top edge.
    static func perchCandidate(fits: (CGRect) -> Bool) -> Geometry? {
        var inFront: [CGRect] = []
        for g in windows() {
            let edge = CGPoint(x: g.frame.midX, y: g.frame.maxY - 2)
            if fits(g.frame), !inFront.contains(where: { $0.contains(edge) }) { return g }
            inFront.append(g.frame)
        }
        return nil
    }

    /// Current geometry of a window, or nil if it is closed, minimised or off-screen.
    static func geometry(id: Int) -> Geometry? {
        guard let arr = CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(id)) as? [[String: Any]],
              let w = arr.first(where: { ($0[kCGWindowNumber as String] as? Int) == id }),
              (w[kCGWindowIsOnscreen as String] as? Bool) == true else { return nil }
        return parse(w)
    }

    static var hasAccessibility: Bool { AXIsProcessTrusted() }

    static func requestAccessibility() {
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
    }

    static func describe(_ info: Info?) -> String {
        guard let info else { return "(no other app in front)" }
        if let t = info.title { return "\(info.app) — \"\(t)\"" }
        return info.app
    }
}
