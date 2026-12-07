import Foundation
import UIKit

/// Opens other apps from chat: "open WhatsApp", "WhatsApp Sam saying I'm late", "directions to King's Cross",
/// "search the web for…". Milo only hands over; anything sent or searched happens in the other app, by you.
///
/// iOS doesn't let one app read another's data, so questions like "read my WhatsApp messages" get a plain
/// answer here rather than a guess from the model.
@MainActor final class AppLauncher {
    enum Request: Equatable {
        case open(name: String, url: URL)
        case whatsApp(text: String, to: String?)
        case directions(to: String)
        case webSearch(String)
        case cannotRead(app: String)
        case call(String, video: Bool)
        case email(to: String, about: String?)
        case play(String, app: String?)
        case searchIn(app: String, query: String)
        case shortcut(String)
        case unknownApp(String)
        case battery
        case clock(date: Bool)
    }

    /// Opens a link in another app. False if nothing could open it.
    static let system: @MainActor (URL) async -> Bool = { await UIApplication.shared.open($0) }

    private let open: @MainActor (URL) async -> Bool
    private let contacts: (any ContactFinding)?
    private let now: () -> Date
    init(open: @escaping @MainActor (URL) async -> Bool, contacts: (any ContactFinding)? = nil, now: @escaping () -> Date = { .now }) {
        self.open = open
        self.contacts = contacts
        self.now = now
    }

    /// What each app is called in speech, and the link that opens it.
    static let apps: [(names: [String], title: String, link: String)] = [
        (["whatsapp", "whats app"], "WhatsApp", "whatsapp://"),
        (["messages", "imessage", "texts"], "Messages", "sms://"),
        (["mail", "email", "apple mail"], "Mail", "message://"),
        (["gmail"], "Gmail", "googlegmail://"),
        (["outlook"], "Outlook", "ms-outlook://"),
        (["maps", "apple maps"], "Maps", "maps://"),
        (["google maps"], "Google Maps", "comgooglemaps://"),
        (["calendar", "apple calendar"], "Calendar", "calshow://"),
        (["google calendar"], "Google Calendar", "googlecalendar://"),
        (["reminders"], "Reminders", "x-apple-reminderkit://"),
        (["notes"], "Notes", "mobilenotes://"),
        (["photos"], "Photos", "photos-redirect://"),
        (["music", "apple music"], "Music", "music://"),
        (["spotify"], "Spotify", "spotify://"),
        (["podcasts"], "Podcasts", "podcasts://"),
        (["youtube"], "YouTube", "youtube://"),
        (["safari"], "Safari", "x-web-search://"),
        (["chrome", "google chrome"], "Chrome", "googlechrome://"),
        (["files"], "Files", "shareddocuments://"),
        (["shortcuts"], "Shortcuts", "shortcuts://"),
        (["facetime"], "FaceTime", "facetime://"),
        (["telegram"], "Telegram", "tg://"),
        (["signal"], "Signal", "sgnl://"),
        (["instagram"], "Instagram", "instagram://"),
        (["facebook"], "Facebook", "fb://"),
        (["messenger"], "Messenger", "fb-messenger://"),
        (["twitter", "x"], "X", "twitter://"),
        (["linkedin"], "LinkedIn", "linkedin://"),
        (["tiktok"], "TikTok", "snssdk1233://"),
        (["netflix"], "Netflix", "nflx://"),
        (["slack"], "Slack", "slack://"),
        (["teams", "microsoft teams"], "Teams", "msteams://"),
        (["zoom"], "Zoom", "zoomus://"),
        (["uber"], "Uber", "uber://"),
        (["app store"], "App Store", "itms-apps://"),
        (["settings"], "Settings", UIApplication.openSettingsURLString),
    ]

    static func app(named raw: String) -> (title: String, url: URL)? {
        let name = raw.lowercased().replacingOccurrences(of: #"^(the|my) | app$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " .!?"))
        guard let hit = apps.first(where: { $0.names.contains(name) }), let url = URL(string: hit.link) else { return nil }
        return (hit.title, url)
    }

    private static func groups(_ pattern: String, in text: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (1..<m.numberOfRanges).map { Range(m.range(at: $0), in: text).map { String(text[$0]) } ?? "" }
    }

    static func parse(_ raw: String) -> Request? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let polite = #"^(?:hey |hi |ok |okay )?(?:milo[, ]+)?(?:please |can you |could you )?"#

        // Reading another app's messages: not possible on iOS.
        let lowerAll = text.lowercased()
        let inbox = #"(?:messages?|chats?|texts?|emails?|mail|inbox|notifications?|dms?)"#
        let asksToRead = groups(#"\b(?:read|check|show|see|tell me|what(?:'s| is| are| was| were)|any|do i have|have i got|did i get|who (?:messaged|texted|emailed|wrote))\b.*\b(?:my|new|unread|latest|last|recent|any)\b.*\b\#(inbox)\b"#, in: text) != nil
            || groups(#"\bwhat did .+ (?:say|send|write|text)\b.*\b(?:on|in|via) (?:whats ?app|telegram|signal|messenger|instagram|imessage|messages|slack|teams)\b"#, in: text) != nil
            || groups(#"\b(?:read|check|show)\b.*\b(?:whats ?app|telegram|signal|messenger|instagram|slack|teams)s?\b(?!.*\b(?:saying|to say)\b)"#, in: text) != nil
        if asksToRead, groups(#"\b(?:saying|to say|that says)\b"#, in: text) == nil {
            let readable = ["whatsapp", "whats app", "telegram", "signal", "messenger", "instagram", "imessage", "gmail", "outlook", "slack", "teams", "mail", "email", "messages"]
            let named = readable.first { lowerAll.range(of: "\\b\($0)s?\\b", options: .regularExpression) != nil && !($0 == "messages" && !lowerAll.contains("messages app")) }
            return .cannotRead(app: named.flatMap { app(named: $0)?.title } ?? "")
        }

        // The phone itself.
        if groups(#"\b(?:battery|charge) ?(?:level|left|percentage|status)?\b.*\?|\bhow much (?:battery|charge)\b|^(?:battery|battery level)\W*$"#, in: text) != nil { return .battery }
        if groups(#"^\W*(?:hey milo[, ]+)?(?:what(?:'s| is) the time|what time is it|do you have the time|tell me the time)\b"#, in: text) != nil { return .clock(date: false) }
        if groups(#"^\W*(?:hey milo[, ]+)?(?:what(?:'s| is) (?:the|today'?s) date|what day is it|what(?:'s| is) today)\b"#, in: text) != nil { return .clock(date: true) }

        // "run my Morning shortcut", "run the shortcut called Lights off"
        for p in [polite + #"(?:run|start|do|trigger|use) (?:my |the )?shortcut (?:called |named )?(.+?)[.?!]*$"#,
                  polite + #"(?:run|start|do|trigger|use) (?:my |the )?(.+?) shortcut[.?!]*$"#] {
            if let g = groups(p, in: text), !g[0].isEmpty { return .shortcut(g[0].trimmingCharacters(in: CharacterSet(charactersIn: "\"\u{201C}\u{201D}' "))) }
        }

        // "call Ana", "ring mum", "FaceTime Sam"
        if let g = groups(polite + #"(facetime|video call|call|ring|phone|dial) (.+?)(?: (?:on|with|via|using) (facetime|video|the phone|mobile))?[.?!]*$"#, in: text),
           !g[1].isEmpty, g[1].split(separator: " ").count <= 4, g[1].lowercased().range(of: #"^(me|it|this|that|a |an |the (?:function|method|api))"#, options: .regularExpression) == nil {
            let video = g[0].lowercased().contains("facetime") || g[0].lowercased().contains("video") || g[2].lowercased().contains("facetime") || g[2].lowercased().contains("video")
            return .call(g[1], video: video)
        }

        // "email Sam", "email Sam about the invoice", "send an email to Sam about…"
        if let g = groups(polite + #"(?:send (?:an )?|write (?:an )?|compose (?:an )?|draft (?:an )?)?e-?mail(?: to)? (.+?)(?: (?:about|regarding|re|saying|to say) (.+?))?[.?!]*$"#, in: text),
           !g[0].isEmpty, g[0].split(separator: " ").count <= 4 {
            return .email(to: g[0], about: g[1].isEmpty ? nil : g[1])
        }

        // "play Radiohead on Spotify", "play some jazz"
        if let g = groups(polite + #"play (?:me )?(?:some |the song |the album |the artist )?(.+?)(?: (?:on|in|with|using) (spotify|youtube|apple music|music|podcasts))?[.?!]*$"#, in: text),
           !g[0].isEmpty, g[0].lowercased().range(of: #"^(a |an |games?|chess|with|along|it|that|this|the role|devil)"#, options: .regularExpression) == nil {
            return .play(g[0], app: g[1].isEmpty ? nil : g[1].lowercased())
        }

        // "search YouTube for…", "find … on Spotify", "look up … in the App Store"
        let searchable = #"(youtube|spotify|apple music|music|maps|apple maps|google maps|app store|podcasts)"#
        for (p, appFirst) in [(polite + #"(?:search|look) (?:on |in |up on |up in )?(?:the )?\#(searchable) for (.+?)[.?!]*$"#, true),
                              (polite + #"(?:search for|search|find|look up|look for) (.+?) (?:on|in) (?:the )?\#(searchable)[.?!]*$"#, false)] {
            if let g = groups(p, in: text) {
                let (name, q) = appFirst ? (g[0], g[1]) : (g[1], g[0])
                if !q.isEmpty { return .searchIn(app: name.lowercased(), query: q) }
            }
        }

        // "open WhatsApp", "launch Spotify", "go to settings"
        if let g = groups(polite + #"(?:open|launch|start|go to|take me to|show me|bring up)(?: up)? (.+?)[.?!]*$"#, in: text),
           let hit = app(named: g[0]) {
            return .open(name: hit.title, url: hit.url)
        }
        // "open Duolingo": an app Milo has no link for.
        if let g = groups(polite + #"(?:open|launch)(?: up)? (?:the |my )?(.+?)(?: app)?[.?!]*$"#, in: text),
           !g[0].isEmpty, g[0].split(separator: " ").count <= 3, g[0].lowercased().range(of: #"\b(door|window|file|document|pdf|link|page|tab|chat|conversation|it|this|that|about|your|a|an|with|to|for|me|up|new)s?\b"#, options: .regularExpression) == nil {
            return .unknownApp(g[0])
        }

        // "WhatsApp Sam saying I'm running late" / "send a WhatsApp to Sam saying…" / "message Sam on WhatsApp saying…"
        for p in [polite + #"(?:send (?:a )?)?whats ?app(?: message)?(?: to)? (.+?) (?:saying|to say|that says|that) (.+)$"#,
                  polite + #"(?:text|message|send a message to) (.+?) (?:on|via|using|through) whats ?app (?:saying|to say|that says|that) (.+)$"#] {
            if let g = groups(p, in: text), !g[1].isEmpty { return .whatsApp(text: sentence(g[1]), to: g[0]) }
        }

        // "directions to…", "navigate to…", "take me to…", "how do I get to…"
        if let g = groups(polite + #"(?:get |give me |show (?:me )?)?(?:directions|navigate|navigation|take me|how do i get|route)(?: me)? to (.+?)[.?!]*$"#, in: text), !g[0].isEmpty {
            return .directions(to: g[0])
        }

        // "search the web for…", "google…", "look up … online"
        for p in [polite + #"(?:search|look) (?:the )?(?:web|internet|online|safari|google)(?: up)? for (.+?)[.?!]*$"#,
                  polite + #"(?:google|search for|look up) (.+?) (?:on the web|online|on the internet|on google|in safari)[.?!]*$"#,
                  polite + #"google (.+?)[.?!]*$"#] {
            if let g = groups(p, in: text), !g[0].isEmpty, app(named: "google " + g[0]) == nil { return .webSearch(g[0]) }
        }

        return nil
    }

    private static func sentence(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines).capitalisedFirst
        if let last = t.last, !".!?".contains(last) { t += "." }
        return t
    }

    private static func query(_ s: String) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=?#")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }

    static let noContacts = "I can't see your contacts. To let me, allow Milo in the iPhone's Settings \u{2192} Milo \u{2192} Contacts."

    /// Where a search or "play" goes in each app.
    static func searchLink(app: String, query q: String) -> (title: String, link: String) {
        let e = query(q)
        switch app {
        case "spotify": return ("Spotify", "spotify:search:\(e)")
        case "youtube": return ("YouTube", "youtube://results?search_query=\(e)")
        case "maps", "apple maps": return ("Maps", "maps://?q=\(e)")
        case "google maps": return ("Google Maps", "comgooglemaps://?q=\(e)")
        case "app store": return ("the App Store", "itms-apps://search.itunes.apple.com/WebObjects/MZSearch.woa/wa/search?media=software&term=\(e)")
        case "podcasts": return ("Podcasts", "podcasts://search?term=\(e)")
        default: return ("Music", "music://music.apple.com/search?term=\(e)")
        }
    }

    func intercept(_ text: String) async -> Interception? {
        guard let request = Self.parse(text) else { return nil }
        switch request {
        case .cannotRead(let app):
            let which = app.isEmpty ? "other apps'" : "\(app)"
            let offer = Self.app(named: app).map { " I can open \($0.title) for you: say \u{201C}open \($0.title)\u{201D}." } ?? ""
            return Interception(reply: "I can't read \(which) messages. iOS keeps every app's messages private from other apps, Milo included.\(offer)")
        case .open(let name, let url):
            return Interception(reply: await open(url) ? "Opening \(name)." : "I couldn't open \(name). It may not be installed on this iPhone.")
        case .whatsApp(let body, let to):
            // With the person's number from Contacts, WhatsApp opens straight on their chat.
            var phone = "", who = to.map { " Choose \($0.capitalisedFirst) there and send it yourself." } ?? ""
            if let to, case .found(let c)? = await contacts?.find(to), let number = c.phones.lazy.compactMap({ PhoneNumber.international($0) }).first {
                phone = "phone=\(number)&"
                who = " It's ready in your chat with \(c.name); send it yourself."
            }
            guard let url = URL(string: "whatsapp://send?\(phone)text=\(Self.query(body))") else { return nil }
            return Interception(reply: await open(url) ? "Opening WhatsApp with \u{201C}\(body)\u{201D}.\(who)" : "I couldn't open WhatsApp. It may not be installed on this iPhone.")
        case .call(let who, let video):
            let digits = PhoneNumber.dialable(who)
            if digits.count >= 5, who.filter(\.isLetter).isEmpty {
                guard let url = URL(string: "\(video ? "facetime" : "tel")://\(digits)") else { return nil }
                return Interception(reply: await open(url) ? "Calling \(who)." : "I couldn't start the call.")
            }
            switch await contacts?.find(who) ?? .notFound {
            case .noAccess: return Interception(reply: Self.noContacts)
            case .notFound: return Interception(reply: "I can't find \u{201C}\(who.capitalisedFirst)\u{201D} in your contacts.")
            case .found(let c):
                guard let target = c.phones.first.map(PhoneNumber.dialable) ?? (video ? c.emails.first : nil),
                      let url = URL(string: "\(video ? "facetime" : "tel")://\(target)") else {
                    return Interception(reply: "\(c.name) has no phone number in your contacts.")
                }
                return Interception(reply: await open(url) ? (video ? "Starting FaceTime with \(c.name)." : "Calling \(c.name). iOS will ask you to confirm.") : "I couldn't start the call.")
            }
        case .email(let to, let about):
            var address = to.contains("@") ? to : "", name = to.capitalisedFirst
            if address.isEmpty {
                switch await contacts?.find(to) ?? .notFound {
                case .noAccess: return Interception(reply: Self.noContacts)
                case .notFound: return Interception(reply: "I can't find \u{201C}\(name)\u{201D} in your contacts.")
                case .found(let c):
                    guard let first = c.emails.first else { return Interception(reply: "\(c.name) has no email address in your contacts.") }
                    address = first; name = c.name
                }
            }
            let subject = about.map { "?subject=\(Self.query($0.capitalisedFirst))" } ?? ""
            guard let url = URL(string: "mailto:\(address)\(subject)") else { return nil }
            return Interception(reply: await open(url) ? "Opening an email to \(name). Write and send it yourself." : "I couldn't open Mail.")
        case .play(let what, let app):
            let (title, link) = Self.searchLink(app: app ?? "music", query: what)
            guard let url = URL(string: link) else { return nil }
            return Interception(reply: await open(url) ? "Opening \(title) on \u{201C}\(what)\u{201D}. Tap play there." : "I couldn't open \(title). It may not be installed on this iPhone.")
        case .searchIn(let app, let q):
            let (title, link) = Self.searchLink(app: app, query: q)
            guard let url = URL(string: link) else { return nil }
            return Interception(reply: await open(url) ? "Searching \(title) for \u{201C}\(q)\u{201D}." : "I couldn't open \(title). It may not be installed on this iPhone.")
        case .shortcut(let name):
            guard let url = URL(string: "shortcuts://run-shortcut?name=\(Self.query(name))") else { return nil }
            return Interception(reply: await open(url) ? "Running your \u{201C}\(name)\u{201D} shortcut." : "I couldn't open Shortcuts.")
        case .unknownApp(let name):
            // Many apps answer to their own name as a link.
            let guess = name.lowercased().filter { $0.isLetter || $0.isNumber }
            if !guess.isEmpty, let url = URL(string: "\(guess)://"), await open(url) { return Interception(reply: "Opening \(name.capitalisedFirst).") }
            return Interception(reply: "I don't have a way to open \u{201C}\(name.capitalisedFirst)\u{201D} directly. If you make a shortcut for it in the Shortcuts app, say \u{201C}run my \(name) shortcut\u{201D} and I'll run it.")
        case .battery:
            UIDevice.current.isBatteryMonitoringEnabled = true
            let level = UIDevice.current.batteryLevel
            guard level >= 0 else { return Interception(reply: "I can't read the battery level right now.") }
            let state = UIDevice.current.batteryState
            return Interception(reply: "The battery is at \(Int((level * 100).rounded()))%\(state == .charging ? " and charging" : state == .full ? " and full" : "").")
        case .clock(let date):
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_GB")
            f.dateFormat = date ? "EEEE d MMMM yyyy" : "HH:mm"
            return Interception(reply: date ? "It's \(f.string(from: now()))." : "It's \(f.string(from: now())).")
        case .directions(let place):
            guard let url = URL(string: "maps://?daddr=\(Self.query(place))") else { return nil }
            return Interception(reply: await open(url) ? "Opening Maps with directions to \(place)." : "I couldn't open Maps.")
        case .webSearch(let q):
            guard let url = URL(string: "x-web-search://?\(Self.query(q))") else { return nil }
            return Interception(reply: await open(url) ? "Searching the web for \u{201C}\(q)\u{201D} in Safari." : "I couldn't open Safari.")
        }
    }
}
