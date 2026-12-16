import AppKit
import ApplicationServices

/// Which conversation Slack's desktop app is showing, read through Accessibility. Slack's page
/// address carries the workspace and conversation IDs
/// (`https://app.slack.com/client/T0123ABCD9/C0456EFGH12`); the window title
/// ("name (Channel) - Acme - Slack") is the fallback when the address can't be read.
enum SlackWindow {
    static let bundleID = "com.tinyspeck.slackmacgap"

    struct Shown: Equatable {
        var teamID: String?
        var conversationID: String?
        var title: Title?
        /// The messages in view in the conversation's list, top to bottom, by timestamp.
        var onScreen: [String] = []
        /// The message that started the thread open beside the list, if one is open.
        var threadTs: String?
    }

    struct Title: Equatable {
        /// The channel's or person's name, as Slack shows it.
        var name: String
        /// "Channel", "DM"…
        var kind: String
        var workspace: String
    }

    enum Problem: Error, Equatable {
        case notRunning
        case noAccess
        case noWindow

        var explanation: String {
            switch self {
            case .notRunning: "Slack isn't open. Open a channel or chat in Slack, then press the shortcut again."
            case .noAccess: "Workflows needs Accessibility access to see which conversation Slack is showing. Turn it on in System Settings › Privacy & Security › Accessibility, then try again."
            case .noWindow: "Slack has no window open. Open a channel or chat in Slack, then press the shortcut again."
            }
        }
    }

    @MainActor
    static func shown() -> Result<Shown, Problem> {
        guard let slack = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else {
            return .failure(.notRunning)
        }
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        guard AXIsProcessTrustedWithOptions(options) else { return .failure(.noAccess) }
        let app = AXUIElementCreateApplication(slack.processIdentifier)
        let window = element(app, kAXFocusedWindowAttribute)
            ?? element(app, kAXMainWindowAttribute)
            ?? (value(app, kAXWindowsAttribute) as? [AXUIElement])?.first
        guard let window else { return .failure(.noWindow) }

        var shown = Shown()
        if let text = value(window, kAXTitleAttribute) as? String {
            shown.title = parse(title: text)
        }
        let address = pageAddress(in: window)
        if let address, let parsed = parse(address: address) {
            shown.teamID = parsed.team
            shown.conversationID = parsed.conversation
            shown.threadTs = threadTs(inAddress: address)
        }
        // Activity, Later, search and the like have no conversation in the address. If a thread
        // is open beside them, its message links name the channel or chat it belongs to.
        let link = threadLink(in: window)
        if shown.conversationID == nil, let link {
            shown.conversationID = conversation(inLink: link)
            if shown.conversationID != nil { shown.title = nil }
        }
        if shown.threadTs == nil, let link { shown.threadTs = threadTs(inLink: link) }
        // On Activity, a channel or chat picked from the list opens whole in a side view beside
        // it, whose message links name it. Only its conversation is taken: it is not a thread.
        if shown.conversationID == nil, let side = conversation(inView: "p-view_contents--secondary", of: window) {
            shown.conversationID = side
            shown.title = nil
        }
        // On the Direct messages page the address is only `…/client/T…/dms`: the chat picked from
        // the list fills the main view, and its messages' links name it. A group chat with a name
        // of its own can't be found from the names in the title.
        if shown.conversationID == nil, let address, isDirectMessagesPage(address),
           let chat = conversation(inView: "p-view_contents--primary", of: window) {
            shown.conversationID = chat
            shown.title = nil
        }
        // The Threads page lists many threads, each row's ID naming its channel and thread:
        // the one taking up most of the window is the one being read.
        if shown.conversationID == nil, let thread = threadInView(in: window) {
            shown.conversationID = thread.conversation
            shown.threadTs = thread.ts
            shown.title = nil
        }
        shown.onScreen = messagesInView(in: window)
        return .success(shown)
    }

    /// The messages in view in the conversation's list, top to bottom. Slack gives each row of
    /// the list an ID with its timestamp; rows scrolled out of view are kept one point high.
    private static func messagesInView(in window: AXUIElement) -> [String] {
        let bounds = frame(window)
        var found: [(ts: String, top: CGFloat)] = []
        var stack: [AXUIElement] = [window]
        var visited = 0
        while let element = stack.popLast(), visited < 8000 {
            visited += 1
            if let id = value(element, "AXDOMIdentifier") as? String, let ts = messageTs(inRowID: id) {
                let row = frame(element)
                if isInView(row: row, window: bounds) { found.append((ts, row.minY)) }
                // A message's own contents hold no other messages.
                continue
            }
            stack.append(contentsOf: (value(element, kAXChildrenAttribute) as? [AXUIElement]) ?? [])
        }
        return found.sorted { $0.top < $1.top }.map(\.ts)
    }

    /// On the Threads page, the thread whose rows fill the most of the window.
    private static func threadInView(in window: AXUIElement) -> (conversation: String, ts: String)? {
        let bounds = frame(window)
        var shown: [String: CGFloat] = [:]
        var stack: [AXUIElement] = [window]
        var visited = 0
        while let element = stack.popLast(), visited < 8000 {
            visited += 1
            if let id = value(element, "AXDOMIdentifier") as? String, let thread = thread(inThreadsRowID: id) {
                let row = frame(element).intersection(bounds)
                if !row.isNull, row.height >= 12 {
                    shown[thread.conversation + " " + thread.ts, default: 0] += row.height
                }
                continue
            }
            stack.append(contentsOf: (value(element, kAXChildrenAttribute) as? [AXUIElement]) ?? [])
        }
        guard let best = shown.max(by: { $0.value < $1.value })?.key else { return nil }
        let parts = best.split(separator: " ").map(String.init)
        return (parts[0], parts[1])
    }

    private static func frame(_ element: AXUIElement) -> CGRect {
        guard let position = value(element, kAXPositionAttribute), let size = value(element, kAXSizeAttribute),
              CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return .zero }
        var origin = CGPoint.zero
        var extent = CGSize.zero
        AXValueGetValue(position as! AXValue, .cgPoint, &origin)
        AXValueGetValue(size as! AXValue, .cgSize, &extent)
        return CGRect(origin: origin, size: extent)
    }

    /// The first message link inside an open thread pane, if there is one.
    private static func threadLink(in window: AXUIElement) -> String? {
        var stack: [AXUIElement] = [window]
        var visited = 0
        // Depth-first, so the thread pane's links are reached without walking every message
        // in the list beside it first.
        var paneFound: AXUIElement?
        while let element = stack.popLast(), visited < 6000 {
            visited += 1
            let classes = (value(element, "AXDOMClassList") as? [String]) ?? []
            if classes.contains(where: { $0 == "p-threads_flexpane" || $0 == "p-threads_flexpane_container" }) {
                paneFound = element
                break
            }
            let children = (value(element, kAXChildrenAttribute) as? [AXUIElement]) ?? []
            stack.append(contentsOf: children.reversed())
        }
        guard let pane = paneFound else { return nil }
        var queue: [AXUIElement] = [pane]
        visited = 0
        while !queue.isEmpty, visited < 2000 {
            let element = queue.removeFirst()
            visited += 1
            if let url = value(element, "AXURL") {
                let text = (url as? URL)?.absoluteString ?? (url as? String) ?? "\(url)"
                if text.contains("/archives/") { return text }
            }
            queue.append(contentsOf: (value(element, kAXChildrenAttribute) as? [AXUIElement]) ?? [])
        }
        return nil
    }

    /// The channel or chat open in one of Slack's views (the side view beside Activity, the main
    /// view of the Direct messages page), from its messages' links.
    private static func conversation(inView viewClass: String, of window: AXUIElement) -> String? {
        var stack: [AXUIElement] = [window]
        var visited = 0
        var view: AXUIElement?
        while let element = stack.popLast(), visited < 6000 {
            visited += 1
            let classes = (value(element, "AXDOMClassList") as? [String]) ?? []
            if classes.contains(viewClass) {
                view = element
                break
            }
            stack.append(contentsOf: ((value(element, kAXChildrenAttribute) as? [AXUIElement]) ?? []).reversed())
        }
        guard let view else { return nil }
        var links: [String] = []
        stack = [view]
        visited = 0
        while let element = stack.popLast(), visited < 6000 {
            visited += 1
            if let url = value(element, "AXURL") {
                let text = (url as? URL)?.absoluteString ?? (url as? String) ?? "\(url)"
                if text.contains("/archives/") { links.append(text) }
            }
            stack.append(contentsOf: (value(element, kAXChildrenAttribute) as? [AXUIElement]) ?? [])
        }
        return conversation(inLinks: links)
    }

    /// The conversation most of these message links belong to. A message can quote a link to
    /// another channel, but the messages' own links outnumber those.
    static func conversation(inLinks links: [String]) -> String? {
        var counts: [String: Int] = [:]
        var order: [String] = []
        for link in links {
            guard let id = conversation(inLink: link) else { continue }
            if counts[id] == nil { order.append(id) }
            counts[id, default: 0] += 1
        }
        return order.max { counts[$0]! < counts[$1]! }
    }

    /// The channel or chat in a message link like
    /// `https://acme.slack.com/archives/C0456EFGH12/p1794314111193889?thread_ts=…&cid=C0456EFGH12`.
    static func conversation(inLink link: String) -> String? {
        guard let url = URLComponents(string: link) else { return nil }
        let pattern = "^[CDG][A-Z0-9]{6,}$"
        if let cid = url.queryItems?.first(where: { $0.name == "cid" })?.value,
           cid.range(of: pattern, options: .regularExpression) != nil {
            return cid
        }
        let parts = url.path.split(separator: "/").map(String.init)
        guard let archives = parts.firstIndex(of: "archives"), archives + 1 < parts.count else { return nil }
        let candidate = parts[archives + 1]
        return candidate.range(of: pattern, options: .regularExpression) != nil ? candidate : nil
    }

    /// The address of the page in Slack's window: its web area's AXURL, a few levels down.
    private static func pageAddress(in window: AXUIElement) -> String? {
        var queue: [(AXUIElement, Int)] = [(window, 0)]
        var visited = 0
        while !queue.isEmpty, visited < 300 {
            let (element, depth) = queue.removeFirst()
            visited += 1
            if let url = value(element, "AXURL") {
                let text = (url as? URL)?.absoluteString ?? (url as? String) ?? "\(url)"
                if text.contains("app.slack.com/client/") { return text }
            }
            guard depth < 12 else { continue }
            for child in (value(element, kAXChildrenAttribute) as? [AXUIElement]) ?? [] {
                queue.append((child, depth + 1))
            }
        }
        return nil
    }

    private static func element(_ parent: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let found = value(parent, attribute), CFGetTypeID(found) == AXUIElementGetTypeID() else { return nil }
        return (found as! AXUIElement)
    }

    private static func value(_ element: AXUIElement, _ attribute: String) -> AnyObject? {
        var result: AnyObject?
        return AXUIElementCopyAttributeValue(element, attribute as CFString, &result) == .success ? result : nil
    }

    // MARK: - Parsing (no Accessibility needed)

    /// "message-list_1760000000.000100" → the message's timestamp. Day dividers and the other
    /// rows of the list ("message-list_1760003600.000200divider", "message-list_unreadDivider")
    /// aren't messages.
    static func messageTs(inRowID id: String) -> String? {
        let prefix = "message-list_"
        guard id.hasPrefix(prefix) else { return nil }
        let rest = String(id.dropFirst(prefix.count))
        return rest.range(of: #"^[0-9]{10}\.[0-9]{6}$"#, options: .regularExpression) != nil ? rest : nil
    }

    /// A row of the Threads page → its channel or chat and the thread it belongs to:
    /// "threads_view_root-C0A1B394407-1795503190.058329",
    /// "threads_view_C0A1B394407-1795503190.058329-1795524060.089719" (a reply), and the
    /// heading, footer, divider and load-older rows the same way.
    static func thread(inThreadsRowID id: String) -> (conversation: String, ts: String)? {
        let pattern = #"^threads_view_(?:[a-z_]+-)?([CDG][A-Z0-9]{6,})-([0-9]{10}\.[0-9]{6})(?:-[0-9]{10}\.[0-9]{6})?$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: id, range: NSRange(id.startIndex..., in: id)),
              let conversation = Range(match.range(at: 1), in: id),
              let ts = Range(match.range(at: 2), in: id) else { return nil }
        return (String(id[conversation]), String(id[ts]))
    }

    /// Whether a row of the list is one the eye can see: tall enough to be a message (rows
    /// scrolled away are one point high) and inside the window.
    static func isInView(row: CGRect, window: CGRect) -> Bool {
        row.height >= 12 && row.intersects(window)
    }

    /// The thread open beside the list, from an address like
    /// `https://app.slack.com/client/T0123ABCD9/C0456EFGH12/thread/C0456EFGH12-1760000000.000100`.
    static func threadTs(inAddress address: String) -> String? {
        guard let url = URL(string: address) else { return nil }
        let parts = url.pathComponents
        guard let thread = parts.firstIndex(of: "thread"), thread + 1 < parts.count else { return nil }
        let candidate = parts[thread + 1].split(separator: "-").last.map(String.init) ?? ""
        return candidate.range(of: #"^[0-9]{10}\.[0-9]{6}$"#, options: .regularExpression) != nil ? candidate : nil
    }

    /// The thread a message link belongs to: its `thread_ts`, else the message itself
    /// (`…/archives/C0456EFGH12/p1794314111193889` → "1794314111.193889").
    static func threadTs(inLink link: String) -> String? {
        guard let url = URLComponents(string: link) else { return nil }
        let pattern = #"^[0-9]{10}\.[0-9]{6}$"#
        if let ts = url.queryItems?.first(where: { $0.name == "thread_ts" })?.value,
           ts.range(of: pattern, options: .regularExpression) != nil {
            return ts
        }
        guard let last = url.path.split(separator: "/").last, last.hasPrefix("p") else { return nil }
        let digits = String(last.dropFirst())
        guard digits.range(of: "^[0-9]{16}$", options: .regularExpression) != nil else { return nil }
        return String(digits.prefix(10)) + "." + String(digits.suffix(6))
    }

    /// The workspace and conversation in an address like
    /// `https://app.slack.com/client/T0123ABCD9/C0456EFGH12/thread/…`. The conversation is nil on
    /// pages that aren't one (Activity, Later, a canvas).
    static func parse(address: String) -> (team: String, conversation: String?)? {
        guard let url = URL(string: address) else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard let client = parts.firstIndex(of: "client"), client + 1 < parts.count else { return nil }
        let team = parts[client + 1]
        guard team.range(of: "^[TE][A-Z0-9]{6,}$", options: .regularExpression) != nil else { return nil }
        var conversation: String?
        if client + 2 < parts.count {
            let candidate = parts[client + 2]
            if candidate.range(of: "^[CDG][A-Z0-9]{6,}$", options: .regularExpression) != nil {
                conversation = candidate
            }
        }
        return (team, conversation)
    }

    /// Whether the address is the Direct messages page, `https://app.slack.com/client/T0123ABCD9/dms`.
    static func isDirectMessagesPage(_ address: String) -> Bool {
        guard let url = URL(string: address) else { return false }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard let client = parts.firstIndex(of: "client"), client + 2 < parts.count else { return false }
        return parts[client + 2] == "dms"
    }

    /// "product-launch (Channel) - Acme - Slack" → name, kind and workspace. Slack may put a
    /// mark for unread messages in front ("* " or "! ") and a count of new items before
    /// "Slack" ("- 1 new item -").
    static func parse(title: String) -> Title? {
        let pattern = #"^(?:[*!] )?(.+) \(([^()]+)\) - (.+?)(?: - [0-9]+ new items?)? - Slack$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: title, range: NSRange(title.startIndex..., in: title)),
              let name = Range(match.range(at: 1), in: title),
              let kind = Range(match.range(at: 2), in: title),
              let workspace = Range(match.range(at: 3), in: title) else { return nil }
        return Title(name: String(title[name]), kind: String(title[kind]), workspace: String(title[workspace]))
    }
}
