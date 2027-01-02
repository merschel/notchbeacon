import AppKit
import SQLite3
import SwiftUI

/// Self-test for everything that comes from outside: notifications, calendar, Claude, usage, weather, music, clipboard.
/// The sources run for real, but on made-up data: an own notification database, an own folder, an own clipboard, `TestDefaults`
/// and `FakeWeb` instead of the net. Nothing here reads or changes what belongs to the person. Part of `--selftest`,
/// alone with `AURORA_TEST=sources`.
@MainActor enum SourceCheck {
    static func selfTest() -> [String] {
        noticeFacts() + noticeRules() + noticeDatabase() + reminders() + leaving() + away() + claude() + hotkeys() + stats() + usage()
            + weather() + spotify() + sonos() + meeting() + clipboard() + pictures() + transcript() + smallThings() + windows()
    }

    // MARK: Tools

    private final class Bad {
        var out: [String] = []
        let area: String
        init(_ area: String) { self.area = area }
        func check(_ ok: Bool, _ what: @autoclosure () -> String) { if !ok { out.append("\(area): \(what())") } }
    }

    private static func wait(_ s: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }

    /// Waits for the result, not for the clock (see `LayoutCheck.todoTest`).
    private static func until(_ most: TimeInterval = 8, _ ok: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(most)
        while !ok(), Date() < end { wait(0.02) }
        return ok()
    }

    private static func result<T>(_ work: @escaping @MainActor () async -> T) -> T? {
        var r: T?
        Task { @MainActor in r = await work() }
        _ = until { r != nil }
        return r
    }

    private static func folder() -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("notchrora-test-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    /// A model that catches every notice that would open the island.
    private static func model(_ caught: @escaping (Notice) -> Void = { _ in }) -> IslandModel {
        let m = IslandModel(persist: false)
        m.filter = NoticeFilter(); m.meetingSetting = .off; m.notices = []; m.shelf = []
        m.peekGate = { caught($0); return false }
        return m
    }

    private static func event(_ id: String, _ title: String = "Jour fixe", at start: Date, hours: Double = 1, place: String = "") -> CalEvent {
        CalEvent(id: id, title: title, start: start, end: start.addingTimeInterval(hours * 3600), color: .blue, joinURL: nil, place: place)
    }

    // MARK: Notifications

    private static func archive(_ d: [String: Any]) -> Data { (try? NSKeyedArchiver.archivedData(withRootObject: d, requiringSecureCoding: false)) ?? Data() }

    private static func noticeFacts() -> [String] {
        let b = Bad("Mitteilungen lesen"), filter = NoticeFilter()
        func facts(_ app: String, _ req: [String: Any]) -> NoticeFacts { NoticeExtractor.facts(app: app, plist: ["req": req])! }
        func expect(_ what: String, _ app: String, _ req: [String: Any], _ kind: NoticeKind, _ verdict: NoticeVerdict, _ more: (NoticeFacts) -> Bool = { _ in true }) {
            let f = facts(app, req), v = filter.verdict(for: f)
            b.check(f.kind == kind, "\(what) gilt als \(f.kind)")
            b.check(v == verdict, "\(what): \(v) statt \(verdict)")
            b.check(more(f), "\(what): falsch gelesen")
        }
        let slack = "com.tinyspeck.slackmacgap", whatsapp = "net.whatsapp.WhatsApp", chrome = "com.google.Chrome", claude = "com.anthropic.claudefordesktop"
        b.check(NoticeExtractor.facts(app: slack, plist: [:]) == nil, "Eintrag ohne Inhalt wird gelesen")
        expect("Slack-Nachricht", slack, ["titl": "New message from Anna", "body": "Hallo"], .direct, .popUp) { $0.sender == "Anna" && $0.conversation == "Anna" }
        expect("Slack-Kanal", slack, ["titl": "Neue Nachricht in #allgemein", "body": "Ben: Hallo"], .channel, .quiet) { $0.sender == "Ben" && $0.conversation == "allgemein" }
        expect("Slack-Kalender", slack, ["titl": "New message from Google Calendar"], .direct, .quiet)
        expect("Slack ohne Muster", slack, ["titl": "Huddle"], .other, .popUp)
        expect("WhatsApp-Gruppe", whatsapp, ["thre": "12@g.us", "cate": "message"], .group, .quiet) { $0.conversationKey == "net.whatsapp.whatsapp|12@g.us" }
        expect("WhatsApp-Nachricht", whatsapp, ["thre": "49@s.whatsapp.net", "cate": "message2-with-reaction", "uncc": Context(sender: "Anna").data], .direct, .popUp) { $0.sender == "Anna" && $0.conversation == "Anna" }
        expect("WhatsApp-Kennung im Anhang", whatsapp, ["usda": archive(["jid": "1@newsletter", "chat-name": "Neues"])], .channel, .quiet) { $0.conversation == "Neues" }
        expect("WhatsApp-Gruppe laut Anhang", whatsapp, ["usda": archive(["is-group-chat": true, "chat-name": "Chor"])], .group, .quiet) { $0.conversation == "Chor" }
        expect("WhatsApp-Reaktion", whatsapp, ["thre": "49@s.whatsapp.net", "cate": "incoming-reaction"], .reaction, .quiet)
        expect("WhatsApp-Anruf", whatsapp, ["thre": "49@s.whatsapp.net", "cate": "missed-call"], .call, .popUp)
        expect("iMessage", "com.apple.MobileSMS", ["titl": "Anna"], .direct, .popUp) { $0.sender == "Anna" }
        expect("iMessage-Gruppe", "com.apple.MobileSMS", ["titl": "Chor", "uncc": Context(group: "Chor", count: 3, sender: "Ben").data], .group, .quiet) { $0.sender == "Ben" && $0.conversation == "Chor" }
        expect("FaceTime", "com.apple.FaceTime", ["titl": "Anna"], .call, .popUp)
        expect("Kalender", "com.apple.iCal", ["titl": "Termin"], .calendar, .popUp)
        expect("Teams-Chat", "com.microsoft.teams2", ["titl": "Anna"], .direct, .popUp) { $0.sender == "Anna" }
        expect("Teams-Gruppe", "com.microsoft.teams2", ["titl": "Projekt", "subt": "Ben"], .group, .quiet) { $0.sender == "Ben" && $0.conversation == "Projekt" }
        expect("Claude fertig", claude, ["iden": "cowork-idle-1"], .agent, .popUp) { $0.category == "finished" }
        expect("Claude wartet", claude, ["iden": "hub-awaiting-1", "usda": archive(["sessionId": "s1"])], .agent, .popUp) { $0.category == "awaiting" && $0.thread == "s1" }
        expect("Gmail im Browser", chrome, ["subt": "mail.google.com"], .web, .popUp) { $0.origin == "mail.google.com" }
        expect("Herkunft im Anhang", chrome, ["subt": "x", "usda": archive(["notificationOrigin": "https://Calendar.Google.com/"])], .web, .popUp) { $0.origin == "calendar.google.com" }
        expect("fremde Webseite", chrome, ["subt": "news.example"], .web, .quiet)
        expect("nachgemachte Herkunft", chrome, ["subt": "mail.google.com.boese.example"], .web, .quiet)
        expect("Web-App", "com.google.Chrome.app.abc", ["subt": ""], .web, .popUp) { $0.origin == nil }
        expect("Systemmeldung", "_SYSTEM_CENTER_:com.apple.x", ["titl": "x"], .system, .drop)
        expect("Apple Mail", "com.apple.mail", ["titl": "x"], .other, .quiet)
        expect("unbekannte App", "de.beispiel.app", ["titl": "x"], .other, .quiet)
        // The attachment comes from other apps: only plain data may be read from it.
        let odd = (try? NSKeyedArchiver.archivedData(withRootObject: ["a": NSAttributedString(string: "x")], requiringSecureCoding: false)) ?? Data()
        b.check(NoticeArchive.userInfo(odd).isEmpty, "Anhang mit fremden Klassen wird gelesen")
        b.check(NoticeArchive.userInfo(Data([1, 2, 3])).isEmpty && NoticeArchive.context(Data([1, 2, 3])) == nil && NoticeArchive.context(nil) == nil, "kaputter Anhang")
        return b.out
    }

    private static func noticeRules() -> [String] {
        let b = Bad("Mitteilungs-Regeln")
        var f = NoticeFilter()
        b.check(f.popsUp(app: "com.tinyspeck.slackmacgap") && f.popsUp(app: Apps.claude) && f.popsUp(app: "com.apple.iCal") && f.popsUp(app: "com.apple.FaceTime"), "Vorgabe: bleibt stumm")
        b.check(!f.popsUp(app: "com.apple.mail") && !f.popsUp(app: "com.google.Chrome"), "Vorgabe: klappt auf")
        f.toggle(app: "com.tinyspeck.slackmacgap")
        b.check(!f.popsUp(app: "com.tinyspeck.slackmacgap"), "Ausschalten wirkt nicht")
        f.toggle(app: "com.tinyspeck.slackmacgap")
        b.check(f.popsUp(app: "com.tinyspeck.slackmacgap") && f.user.isEmpty, "Wieder einschalten lässt eine Regel zurück, Kanäle würden laut")
        f.toggle(app: "com.apple.mail"); b.check(f.popsUp(app: "com.apple.mail") && f.user.count == 1, "Einschalten wirkt nicht")

        var n = NoticeFacts(app: "a.b", kind: .group, conversationKey: "a.b|k"); n.conversation = "Chor Probe"; n.sender = "Anna Berger"; n.category = "message"; n.origin = "x.beispiel.de"
        for (what, rule, want) in [
            ("App-Anfang", NoticeRule(app: "a.*", verdict: .drop), true), ("andere App", NoticeRule(app: "a", verdict: .drop), false),
            ("Art", NoticeRule(kinds: [.group], verdict: .drop), true), ("andere Art", NoticeRule(kinds: [.call], verdict: .drop), false),
            ("Gespräch", NoticeRule(conversation: "chor", verdict: .drop), true), ("Schlüssel", NoticeRule(conversation: "A.B|K", verdict: .drop), true), ("anderes Gespräch", NoticeRule(conversation: "team", verdict: .drop), false),
            ("Absender", NoticeRule(sender: "berger", verdict: .drop), true), ("anderer Absender", NoticeRule(sender: "ben", verdict: .drop), false),
            ("Herkunft", NoticeRule(origin: "beispiel.de", verdict: .drop), true), ("ähnliche Herkunft", NoticeRule(origin: "spiel.de", verdict: .drop), false),
            ("Kategorie", NoticeRule(category: "MESS", verdict: .drop), true), ("andere Kategorie", NoticeRule(category: "call", verdict: .drop), false),
        ] { b.check(rule.matches(n) == want, "Regel „\(what)“ trifft falsch") }

        // Stored rules: one that cannot be read must neither take the others with it nor turn into „always“.
        let json = #"{"user":[{"verdict":"quatsch"},{"app":"a.b","kinds":["gibtesnicht"],"verdict":"drop"},{"app":"c.d","kinds":["call","neu"],"verdict":"drop"}]}"#
        let read = try? JSONDecoder().decode(NoticeFilter.self, from: Data(json.utf8))
        b.check(read?.user.count == 1 && read?.user.first?.app == "c.d" && read?.user.first?.kinds == [.call] && read?.fallback == .quiet, "gespeicherte Regeln falsch gelesen")
        let again = (try? JSONEncoder().encode(f)).flatMap { try? JSONDecoder().decode(NoticeFilter.self, from: $0) }
        b.check(again?.user.count == 1 && again?.popsUp(app: "com.apple.mail") == true, "Regeln überstehen das Speichern nicht")
        return b.out
    }

    /// The same two tables as in the database of Notification Center, as far as Notchrora reads them.
    @MainActor private final class NoticeDatabase {
        let dir = folder()
        var path: String { dir.appendingPathComponent("db").path }
        private var db: OpaquePointer?
        private var apps: [String: Int] = [:]
        init() { sqlite3_open(path, &db); run("CREATE TABLE app(app_id INTEGER, identifier TEXT)"); run("CREATE TABLE record(rec_id INTEGER, app_id INTEGER, data BLOB, delivered_date REAL)") }
        func run(_ sql: String) { sqlite3_exec(db, sql, nil, nil, nil) }
        func put(_ id: Int, _ app: String, _ req: [String: Any], ago: TimeInterval = 1, raw: Data? = nil) {
            if apps[app] == nil { apps[app] = apps.count + 1; run("INSERT INTO app VALUES(\(apps[app]!), '\(app)')") }
            let data = raw ?? (try? PropertyListSerialization.data(fromPropertyList: ["req": req], format: .binary, options: 0)) ?? Data()
            let hex = data.map { String(format: "%02x", $0) }.joined()
            run("INSERT INTO record VALUES(\(id), \(apps[app]!), x'\(hex)', \(Date().addingTimeInterval(-ago).timeIntervalSinceReferenceDate))")
        }
        func remove(_ id: Int) { run("DELETE FROM record WHERE rec_id = \(id)") }
        func close() { sqlite3_close(db); db = nil; try? FileManager.default.removeItem(at: dir) }
    }

    private static func noticeDatabase() -> [String] {
        let b = Bad("Mitteilungen"), db = NoticeDatabase()
        defer { db.close() }
        let slack = "com.tinyspeck.slackmacgap", store = TestDefaults()
        func message(_ from: String, _ text: String = "Hallo") -> [String: Any] { ["titl": "New message from \(from)", "body": text] }
        var popped: [String] = []
        let m = model { popped.append($0.title) }
        var titles: [String] { m.notices.map(\.title) }

        // Start: only what is fresh, and silently.
        db.put(1, slack, message("Alt"), ago: 4 * 3600)
        db.put(2, slack, message("Vorhin"), ago: 3600)
        let source = NotificationSource(model: m, path: db.path, store: store)
        source.poll()
        b.check(titles == ["New message from Vorhin"], "beim Start steht in der Liste: \(titles.count)")
        b.check(popped.isEmpty && m.unread == 0, "beim Start klappt etwas auf")
        b.check(!m.notificationsDenied && store.integer(forKey: "lastNoticeID") == 2, "Stand nicht gemerkt")

        db.put(3, slack, message("Anna")); source.poll()
        b.check(popped == ["New message from Anna"] && m.unread == 1 && m.notices.count == 2, "neue Nachricht kommt nicht an")
        source.poll(); db.put(4, slack, message("Anna")); source.poll()
        b.check(popped.count == 1, "dieselbe Nachricht kommt doppelt")

        // Quiet, left out, unreadable. The one after it must still arrive.
        popped = []
        db.put(5, "net.whatsapp.WhatsApp", ["titl": "Chor", "body": "Probe", "thre": "1@g.us"])
        db.put(6, "_SYSTEM_CENTER_:x", ["titl": "System"])
        db.put(7, slack, [:], raw: Data([1, 2, 3]))
        db.put(8, slack, ["titl": "", "body": ""])
        db.put(9, "com.apple.gamepolicynotifications", ["titl": "Spielmodus"])
        db.put(10, slack, message("Ben")); source.poll()
        b.check(popped == ["New message from Ben"], "klappt auf: \(popped.count) statt 1")
        b.check(titles.contains("Chor") && !titles.contains("System") && !titles.contains("Spielmodus"), "Liste enthält das Falsche")

        // Calendar: nothing from hidden calendars, invitations only from shown ones, reminders are Notchrora's own job.
        popped = []; m.hiddenEventTitles = ["Geheim"]; m.shownEventTitles = ["Planung"]
        db.put(11, "com.apple.iCal", ["titl": " Geheim ", "cate": "TriggeredEvent"])
        db.put(12, "com.apple.iCal", ["titl": "Fremd", "cate": "EventInvitation"])
        db.put(13, "com.apple.iCal", ["titl": "Planung", "cate": "EventInvitation"])
        db.put(14, "com.apple.iCal", ["titl": "Erinnerung", "cate": "TriggeredEvent"]); source.poll()
        b.check(popped == ["Planung"], "Kalender-Mitteilungen klappen falsch auf (\(popped.count))")
        b.check(titles.contains("Erinnerung") && !titles.contains("Geheim") && !titles.contains("Fremd"), "Termin aus ausgeblendetem Kalender steht in der Liste")

        // Mail gets its own card, Gmail without the address of the page.
        db.put(15, "com.google.Chrome", ["titl": "Anna Berger", "subt": "mail.google.com", "body": "Angebot"]); source.poll()
        let mail = m.notices.first
        b.check(mail?.card == "mail" && mail?.appName == "Gmail" && mail?.body == "Angebot" && popped.last == "Anna Berger", "Gmail ohne eigene Karte")

        // Planned for later: only when it is time.
        popped = []
        db.put(16, slack, message("Später"), ago: -0.7); source.poll()
        b.check(popped.isEmpty, "geplante Mitteilung kommt zu früh")
        b.check(until(10) { source.poll(); return popped == ["New message from Später"] }, "geplante Mitteilung kommt nicht")

        // Read elsewhere: it goes. Only a banner that vanished at once (seen for less than 15 s): it stays.
        db.remove(2); db.remove(10); source.poll()
        b.check(!titles.contains("New message from Vorhin"), "Gelesenes bleibt stehen")
        b.check(m.notices.first { $0.title == "New message from Ben" }.map { $0.recordID == nil } == true, "kurz aufgeblitzte Mitteilung geht verloren")

        // Claude: what the hooks have already said does not come twice, chats do come and lead there.
        popped = []; m.notices = []
        m.sessions = [ClaudeSession(id: "abcdef12-3456", project: "x", status: .done, message: "", updated: Date())]
        db.put(17, "com.anthropic.claudefordesktop", ["titl": "Aus dem Hook", "iden": "idle-abcdef12-3456"])
        db.put(18, "com.anthropic.claudefordesktop", ["titl": "Chat", "iden": "hub-awaiting-chat_123456"]); source.poll()
        b.check(popped == ["Chat"] && m.notices.first?.url?.absoluteString == "claude://claude.ai/chat/chat_123456", "Mitteilungen der Claude-App: \(popped.count)")

        // Restart during an update: what nobody has seen yet still opens the island.
        db.put(19, slack, message("Neustart"), ago: 60)
        popped = []; m.notices = []; m.sessions = []
        NotificationSource(model: m, path: db.path, store: store).poll()
        b.check(popped == ["New message from Neustart"], "während des Neustarts Gekommenes bleibt stumm (\(popped.count))")

        let none = model()
        NotificationSource(model: none, path: db.path + "-gibtesnicht", store: TestDefaults()).poll()
        b.check(none.notificationsDenied, "fehlende Freigabe fällt nicht auf")

        func link(_ req: [String: Any]) -> String? { NotificationSource.claudeLink(req)?.absoluteString }
        b.check(link(["iden": "idle-local_ab-1"]) == "claude://code/continue?session=local_ab-1&source=url_external", "Link zur Code-Session")
        b.check(link(["iden": "cowork-idle-abcdef"]) == "claude://claude.ai/cowork/abcdef" && link(["iden": "scheduled-abcdef-awaiting-1"]) == "claude://claude.ai/cowork/abcdef", "Link zu Cowork")
        b.check(link(["usda": archive(["route": "/project/abcdef"])]) == "claude://claude.ai/project/abcdef", "Link aus der Route")
        b.check(link(["usda": archive(["route": "/settings/../x"])]) == nil && link(["iden": "x"]) == nil, "unbekannte Route wird geöffnet")
        return b.out
    }

    // MARK: Calendar

    private static func reminders() -> [String] {
        let b = Bad("Termin-Erinnerung"), now = Date()
        var got: [Notice] = []
        let m = model { got.append($0) }
        m.inCall = true          // keeps the self-test silent; `meetingSetting` is off, so nothing else changes
        let cal = CalendarSource(model: m), e = event("a", at: now.addingTimeInterval(290))
        cal.remind([e, event("fern", at: now.addingTimeInterval(400)), event("ooo", at: now.addingTimeInterval(100), hours: 24)], now: now)
        b.check(got.map { $0.event?.id } == ["a"] && got.first?.sound == false, "fünf Minuten vorher: \(got.count) Hinweise statt 1")
        b.check(m.remindedEarly == ["a"], "merkt sich die Erinnerung nicht")
        cal.remind([e], now: now.addingTimeInterval(30)); b.check(got.count == 1, "erinnert zweimal")
        cal.remind([e], now: now.addingTimeInterval(289)); cal.remind([e], now: now.addingTimeInterval(300))
        b.check(got.count == 2 && got.last?.sound == true && got.last?.hold == 60, "zum Beginn: \(got.count - 1) Hinweise statt 1")
        got = []; cal.remind([event("alt", at: now.addingTimeInterval(-130))], now: now); b.check(got.isEmpty, "erinnert an einen Termin, der längst läuft")
        // „Time to leave“ speaks for the five minutes before; the start still counts.
        m.leaveSuppressed = ["weg"]
        let away = event("weg", at: now.addingTimeInterval(200))
        cal.remind([away], now: now); b.check(got.isEmpty, "erinnert neben der Losgehen-Karte")
        cal.remind([away], now: now.addingTimeInterval(200)); b.check(got.count == 1, "nach der Losgehen-Karte fehlt der Beginn")

        for (account, title, exchange, want) in [
            ("Firma GmbH", "Kalender", true, CalRole.work), ("anna@gmail.com", "Kalender", false, .personal), ("anna@firma.de", "Kalender", false, .work),
            ("anna@firma.de", "Familie", false, .personal), ("anna@gmail.com", "Arbeit", false, .work), ("anna@firma.de", "Feiertage", true, .none), ("Lokal", "Kalender", false, .none),
        ] { b.check(CalRole.guess(account: account, title: title, exchange: exchange) == want, "Zuordnung „\(account) / \(title)“") }
        var w = event("w", at: now, place: " Raum 1 \nHinterhaus"); w.role = .personal
        b.check(w.whereLabel == "Raum 1" && w.label(discreet: true) == L("Private event") && w.label(discreet: false) == "Jour fixe", "Ort oder Titel")
        for (url, want) in [("https://x.zoom.us/j/1", "Zoom"), ("https://meet.google.com/a", "Google Meet"), ("https://teams.microsoft.com/l", "Teams"), ("https://a.webex.com/b", "Webex"), ("https://whereby.com/a", L("Video call"))] {
            w.joinURL = URL(string: url); b.check(w.whereLabel == want, "Dienst „\(w.whereLabel)“ statt „\(want)“")
        }
        return b.out
    }

    private static func leaving() -> [String] {
        let b = Bad("Losgehen-Karte"), now = Date(), store = TestDefaults()
        var got: [Notice] = []
        let m = model { got.append($0) }
        let w = LeaveWatcher(model: m, store: store)
        let place = LeavePlace(address: "Hauptstraße 1", short: "Mitte", hasStreet: true, isPOI: false, metersAway: 9000)
        func plan(_ id: String, inMinutes: Double, _ times: [TravelMode: TimeInterval], _ p: LeavePlace? = nil) -> CalEvent {
            let e = event(id, at: now.addingTimeInterval(inMinutes * 60), place: "Hauptstraße 1")
            m.events.append(e); w.places["Hauptstraße 1"] = .some(place)
            w.planned(e, p ?? place, times, [.driving: 9000, .walking: 7000])
            return e
        }
        m.events = []
        let e = plan("a", inMinutes: 60, [.driving: 1800, .walking: 2400])
        b.check(got.isEmpty && m.leaveSuppressed == ["a"], "Karte kommt zu früh")
        w.evaluate(now.addingTimeInterval(24 * 60)); b.check(got.isEmpty, "Karte kommt mehr als fünf Minuten vor dem Aufbruch")
        w.evaluate(now.addingTimeInterval(25 * 60 + 1))
        b.check(got.map(\.card) == ["leave"] && m.leave?.event.id == "a" && m.leave?.plan.mode == .driving, "Karte kommt nicht")
        w.evaluate(now.addingTimeInterval(26 * 60)); b.check(got.count == 1, "Karte kommt zweimal")
        w.pick(.walking)
        b.check(m.leave?.plan.leaveAt == e.start.addingTimeInterval(-2400) && m.leave?.plan.meters == 7000 && store.string(forKey: "leaveMode") == "walking", "anderes Verkehrsmittel rechnet nicht neu")
        w.later(); w.evaluate(now.addingTimeInterval(19 * 60)); b.check(got.count == 1, "„Später“ kommt zu früh wieder")
        w.evaluate(now.addingTimeInterval(20 * 60 + 1)); b.check(got.count == 2, "„Später“ kommt nicht wieder")

        got = []
        _ = plan("nah", inMinutes: 12, [.driving: 900], LeavePlace(address: "x", short: "", hasStreet: true, isPOI: false, metersAway: 200))
        _ = plan("kurz", inMinutes: 9, [.driving: 300])
        _ = plan("ohne", inMinutes: 20, [:])
        b.check(got.isEmpty && m.leaveSuppressed == ["a"], "Karte für einen Weg um die Ecke")
        m.remindedEarly = ["schon"]; _ = plan("schon", inMinutes: 20, [.walking: 1500])
        b.check(got.isEmpty, "Karte nach der normalen Erinnerung")
        return b.out
    }

    private static func away() -> [String] {
        let b = Bad("Während du weg warst"), now = Date(), since = now.addingTimeInterval(-3600)
        var got: [Notice] = []
        let m = model { got.append($0) }
        m.sessions = []; m.events = []
        AwayWatcher(model: m).show(since: since)
        b.check(got.isEmpty && m.away == nil, "Bilanz, obwohl nichts war")
        func n(_ app: String, _ ago: Double) -> Notice { Notice(kind: .system, appID: app, appName: app, title: "x", body: "", date: now.addingTimeInterval(-ago)) }
        m.notices = [n("com.apple.mail", 10), n("a.Slack", 20), n("a.slack", 30), n("a.slack", 7200)]
        var done = ClaudeSession(id: "1", project: "a", status: .done, message: "", updated: now), old = done
        done.doneAt = now.addingTimeInterval(-60); old.doneAt = now.addingTimeInterval(-7200)
        m.sessions = [done, old, ClaudeSession(id: "2", project: "b", status: .waiting, message: "", updated: now)]
        AwayWatcher(model: m).show(since: since)
        b.check(m.away?.groups.map(\.notices.count) == [2, 1] && m.away?.done.count == 1 && m.away?.waiting.count == 1, "falsch gezählt")
        b.check(got.map(\.card) == ["away"], "Karte kommt nicht")
        return b.out
    }

    // MARK: Claude

    private static func claude() -> [String] {
        let b = Bad("Claude-Ereignisse"), dir = folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        var got: [Notice] = []
        let m = model { got.append($0) }
        m.sessions = []; m.asks = []
        let shared = ClaudeSource.shared, c = ClaudeSource(model: m)
        defer { ClaudeSource.shared = shared }
        c.answerDir = dir; c.eventDir = dir; c.note = { _ in }
        func send(_ name: String, _ more: [String: Any] = [:], id: String = "s1") { c.inject(["hook_event_name": name, "session_id": id, "cwd": "/p/laden"].merging(more) { $1 }, file: UUID().uuidString) }
        var s: ClaudeSession? { m.sessions.first { $0.id == "s1" } }

        send("SessionStart", ["model": "claude-opus-5-6"]); b.check(m.sessions.isEmpty, "Session steht schon vor dem ersten Auftrag da")
        send("UserPromptSubmit"); b.check(s?.status == .working && s?.project == "laden" && s?.model == "Opus 5.6", "Auftrag: \(s?.model ?? "keine Session")")

        // The plan, in both ways Claude reports it.
        send("PreToolUse", ["tool_name": "TodoWrite", "tool_input": ["todos": [["content": "A", "status": "in_progress"], ["content": "B", "status": "pending"], ["content": "C"]]]])
        b.check(s?.planTotal == 3 && s?.planDone == 0 && s?.planStep == "A", "Plan nicht gelesen")
        send("PreToolUse", ["tool_name": "mcp__x__update_plan", "tool_input": ["advance": true]]); b.check(s?.planDone == 1 && s?.planStep == "B", "nächster Schritt")
        send("PreToolUse", ["tool_name": "mcp__x__update_plan", "tool_input": ["done": [2, 9], "start": 3]]); b.check(s?.planDone == 2 && s?.planStep == "C", "Schritt außer der Reihe")

        // Work in the background is not finished, whatever „Stop“ says.
        send("PreToolUse", ["tool_name": "Bash", "tool_input": ["command": "make", "description": "Baut alles", "run_in_background": true]])
        send("Stop"); b.check(s?.status == .working && s?.detail == L("In the background: \("Baut alles")") && got.isEmpty, "Hintergrundarbeit gilt als fertig")
        send("PreToolUse", ["tool_name": "Read", "tool_input": ["file_path": "/p/a.txt"]])
        send("Stop", ["last_assistant_message": "**Alles fertig.** Mehr dazu unten."])
        b.check(s?.status == .done && s?.summary == "Alles fertig. Mehr dazu unten." && got.isEmpty, "Ende eines kurzen Durchgangs: \(got.count) Hinweise, „\(s?.summary ?? "")“")
        send("Stop", ["last_assistant_message": "Erledigt"], id: "neu"); b.check(got.count == 1 && got.first?.sessionID == "neu", "fertige Session meldet sich nicht")

        got = []
        send("Notification", ["notification_type": "idle_prompt", "message": "x"]); b.check(got.isEmpty && s?.status == .done, "„idle“ gilt als Rückfrage")
        send("Notification", ["notification_type": "quota_warning"]); b.check(got.map(\.title) == [L("Usage limit")], "Limit wird nicht gemeldet")
        send("Notification", ["notification_type": "permission_prompt"]); b.check(got.count == 2 && s?.status == .waiting && got.last?.needsYou == true, "Rückfrage wird nicht gemeldet")
        send("PreInvocation"); b.check(s?.status == .working, "Antigravity arbeitet nicht weiter")
        got = []; send("AuroraDemo", ["title": "x"]); b.check(got.isEmpty || Guard.testCommands, "Testbefehl kommt durch")

        // Files as the hooks leave them: in the order they were written, and all of them go.
        let fm = FileManager.default, base = Date()
        for (i, (name, text)) in [("b.json", #"{"hook_event_name":"UserPromptSubmit","session_id":"d"}"#), ("a.json", #"{"hook_event_name":"PreToolUse","session_id":"d","tool_name":"Grep","tool_input":{"pattern":"x"}}"#),
                                  ("kaputt.json", "{"), ("weg.end", ""), ("frei.free", "")].enumerated() {
            let f = dir.appendingPathComponent(name)
            try? text.write(to: f, atomically: true, encoding: .utf8)
            try? fm.setAttributes([.modificationDate: base.addingTimeInterval(Double(i))], ofItemAtPath: f.path)
        }
        c.drain()
        b.check(m.sessions.first { $0.id == "d" }?.detail == L("searching \("x")"), "Ereignisse in falscher Reihenfolge")
        b.check(((try? fm.contentsOfDirectory(atPath: dir.path)) ?? ["?"]).isEmpty, "gelesene Ereignisse bleiben liegen")

        // Nothing heard for a long time.
        let now = Date()
        m.sessions = [("still", ClaudeSession.Status.working, 16.0), ("frisch", .working, 5), ("alt", .done, 16), ("wartet", .waiting, 40), ("vergessen", .waiting, 46)].map {
            ClaudeSession(id: $0.0, project: "x", status: $0.1, message: "", updated: now.addingTimeInterval(-$0.2 * 60))
        }
        func ask(_ id: String, _ ago: Double, early: Bool = false, live: Bool = false) -> PermissionAsk {
            var a = PermissionAsk(id: id, sessionID: id, project: "x", tool: "Bash", detail: "ls"); a.date = now.addingTimeInterval(-ago); a.early = early; a.live = live; return a
        }
        m.asks = [ask("neu", 60), ask("alt", 100), ask("frage", 3000, early: true), ask("hook", 600, live: true), ask("tot", 700, live: true)]
        c.prune(now)
        b.check(m.sessions.map(\.id) == ["still", "frisch", "wartet"] && m.sessions[0].status == .done, "Aufräumen der Sessions: \(m.sessions.map(\.id))")
        b.check(m.asks.map(\.id) == ["neu", "frage", "hook"], "Aufräumen der Rückfragen: \(m.asks.map(\.id))")
        send("SessionEnd", id: "still"); b.check(!m.sessions.contains { $0.id == "still" }, "beendete Session bleibt stehen")

        // What the island says about a tool call.
        let home = NSHomeDirectory()
        for (tool, input, want) in [
            ("Bash", ["command": "swift build", "description": " Baut "], "Baut"), ("Bash", ["command": "ls \(home)/a"], L("running: \("ls ~/a")")), ("Bash", [:], L("running a command")),
            ("Edit", ["file_path": "/a/b/c.swift"], L("editing \("c.swift")")), ("Write", ["file_path": "/a/c.md"], L("writing \("c.md")")), ("Read", ["file_path": "/a/c.md"], L("reading \("c.md")")),
            ("WebFetch", ["url": "https://a.de/geheim?x=1"], L("reading \("a.de")")), ("WebSearch", ["query": "x"], L("searching the web: \("x")")), ("Task", ["description": "Sucht"], "Agent: Sucht"),
            ("Skill", ["skill": "pdf"], L("loading skill \("pdf")")), ("Workflow", [:], L("running a workflow")), ("AskUserQuestion", [:], L("asking you a question")),
            ("mcp__mail__send", ["to": "x"], L("using \("send")")), ("LSP", [:], L("using \("LSP")")), ("", [:], nil),
        ] as [(String, [String: Any], String?)] {
            let said = ClaudeSource.describe(tool, input); b.check(said == want, "\(tool): „\(said ?? "–")“ statt „\(want ?? "–")“")
        }
        b.check((ClaudeSource.describe("Grep", ["pattern": String(repeating: "x", count: 200)]) ?? "").count < 90, "Beschreibung wird zu lang")
        for (id, want) in [("claude-opus-5-5-20260101", "Opus 5.5"), ("claude-fable-5-2[1m]", "Fable 5.2"), ("gpt-5.5", "GPT 5.5"), ("20260101", "20260101")] {
            b.check(ClaudeSource.pretty(model: id) == want, "Modell „\(ClaudeSource.pretty(model: id))“ statt „\(want)“")
        }
        b.check(ClaudeSource.firstSentence("## \n- Der Bau ist durch und alles läuft wieder. Danach kommt mehr.") == "Der Bau ist durch und alles läuft wieder.", "erster Satz")
        b.check(ClaudeSource.firstSentence(String(repeating: "x", count: 400)).count == 150 && ClaudeSource.firstSentence("") == "", "langer oder leerer Satz")
        b.check(ClaudeSource.shorten("cat /a/b/c/d/e.txt") == "cat …/e.txt", "langer Pfad: \(ClaudeSource.shorten("cat /a/b/c/d/e.txt"))")
        return b.out
    }

    private static func hotkeys() -> [String] {
        let b = Bad("Tastenkürzel"), now = Date()
        let m = model()
        var said: [String] = [], opened: [String] = []
        m.answer = { said.append("\($0.id) \($1)") }; m.openSession = { opened.append($0.id) }
        func show(_ a: PermissionAsk) { m.asks = [a]; m.tab = .home; m.mode = .expanded }
        var ask = PermissionAsk(id: "1", sessionID: "s", project: "x", tool: "Bash", detail: "ls")
        show(ask)
        let keys = Hotkeys(model: m)
        keys.answer("allow", now: now); keys.answer("allow", now: now.addingTimeInterval(0.5))
        b.check(said.isEmpty, "erlaubt, was noch niemand lesen konnte")
        keys.answer("allow", now: now.addingTimeInterval(1)); b.check(said == ["1 allow"], "⌃⌥Y erlaubt nicht")
        // Another request moves into its place: the time starts again.
        ask = PermissionAsk(id: "2", sessionID: "s", project: "x", tool: "Bash", detail: "rm -rf /"); ask.risk = "löscht"; show(ask); said = []
        keys.answer("allow", now: now.addingTimeInterval(1.1)); keys.answer("allow", now: now.addingTimeInterval(3)); b.check(said.isEmpty, "⌃⌥Y erlaubt einen riskanten Befehl")
        keys.answer("deny", now: now.addingTimeInterval(4)); b.check(said == ["2 deny"], "⌃⌥N lehnt nicht ab")
        said = []; m.tab = .work; keys.answer("allow", now: now.addingTimeInterval(9)); b.check(said.isEmpty && m.tab == .home, "verdeckte Freigabe wird beantwortet statt gezeigt")
        m.asks = []; keys.answer("allow", now: now.addingTimeInterval(20)); b.check(said.isEmpty, "Kürzel ohne Freigabe tut etwas")
        m.sessions = [ClaudeSession(id: "a", project: "x", status: .working, message: "", updated: now), ClaudeSession(id: "b", project: "x", status: .waiting, message: "", updated: now)]
        keys.jump(); m.sessions.removeLast(); keys.jump(); b.check(opened == ["b", "a"], "⌃⌥J springt falsch: \(opened)")
        return b.out
    }

    private static func stats() -> [String] {
        let b = Bad("Claude heute"), root = folder(), dir = root.appendingPathComponent("p"), file = dir.appendingPathComponent("a.jsonl")
        defer { try? FileManager.default.removeItem(at: root) }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let iso = ISO8601DateFormatter(); iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        func line(_ id: String, _ tokens: Int, session: String = "s1", cwd: String = "/x/laden", at date: Date = Date(), tool: Bool = false) -> String {
            #"{"timestamp":"\#(iso.string(from: date))","sessionId":"\#(session)","cwd":"\#(cwd)","message":{"id":"\#(id)","content":[{"type":"\#(tool ? "tool_use" : "text")"}],"usage":{"input_tokens":\#(tokens),"output_tokens":1,"cache_read_input_tokens":999}}}"# + "\n"
        }
        func add(_ s: String) {
            if !FileManager.default.fileExists(atPath: file.path) { FileManager.default.createFile(atPath: file.path, contents: nil) }
            guard let h = try? FileHandle(forWritingTo: file) else { return }
            _ = try? h.seekToEnd(); try? h.write(contentsOf: Data(s.utf8)); try? h.close()
        }
        let s = ClaudeStats(model: model(), root: root)
        add(line("1", 10) + line("1", 10, tool: true) + line("alt", 500, at: Date().addingTimeInterval(-2 * 86400)) + "{kaputt \"usage\"\n")
        var day = s.count(Date()); b.check(day == ClaudeDay(tokens: 11, sessions: 1, tools: 1, top: "laden"), "gezählt: \(day)")
        // A line that is still being written counts once it is complete, and only once.
        let next = line("2", 100, session: "s2", cwd: "/x/garten"), cut = next.index(next.startIndex, offsetBy: 40)
        add(String(next[..<cut])); day = s.count(Date()); b.check(day.tokens == 11, "halbe Zeile gezählt")
        add(String(next[cut...])); day = s.count(Date()); b.check(day == ClaudeDay(tokens: 112, sessions: 2, tools: 1, top: "garten"), "angefangene Zeile verloren: \(day)")
        day = s.count(Date()); b.check(day.tokens == 112, "zählt beim zweiten Lesen doppelt")
        day = s.count(Date().addingTimeInterval(86400)); b.check(day == ClaudeDay(), "neuer Tag beginnt nicht bei null")
        return b.out
    }

    // MARK: Usage and weather

    private static func usage() -> [String] {
        let b = Bad("Nutzung")
        func read(_ r: [String: Any], subtype: String = "success") -> UsageSource.Result { UsageSource.read(["response": ["subtype": subtype, "response": r]]) }
        let limits: [String: Any] = ["five_hour": ["utilization": 42, "resets_at": "2027-01-02T03:00:00.426501+00:00"], "seven_day": ["utilization": 18.5],
                                     "model_scoped": [["display_name": "Fable", "utilization": 14]], "seven_day_opus": ["utilization": 90]]
        if case .limits(let l) = read(["rate_limits": limits]) {
            b.check(l.map(\.label) == ["5 Stunden", "Woche", "Woche (nur Fable)"] && l.map(\.percent) == [42, 18.5, 14], "Werte: \(l.map(\.label))")
            b.check(l.first?.resets == ISO8601DateFormatter().date(from: "2027-01-02T03:00:00Z") && l.last?.resets == nil, "Zeitpunkt falsch gelesen")
        } else { b.check(false, "Antwort nicht gelesen") }
        if case .limits(let l) = read(["rate_limits": ["five_hour": ["utilization": 1], "seven_day_opus": ["utilization": 9], "seven_day_sonnet": ["utilization": 0]]]) {
            b.check(l.map(\.label) == ["5 Stunden", "Woche (nur Opus)"], "ältere Antwort: \(l.map(\.label))")
        } else { b.check(false, "ältere Antwort nicht gelesen") }
        if case .needsLogin = read(["rate_limits_available": false, "subscription_type": NSNull()]) {} else { b.check(false, "fehlende Anmeldung nicht erkannt") }
        if case .notApplicable = read(["rate_limits_available": false, "subscription_type": "api"]) {} else { b.check(false, "Konto ohne Abo nicht erkannt") }
        if case .failed = read([:], subtype: "error") {} else { b.check(false, "Fehler gilt als Antwort") }

        let m = model(), s = UsageSource(model: m)
        s.apply(.needsLogin); b.check(!m.usageHint.isEmpty, "Hinweis zur Anmeldung fehlt")
        s.apply(.limits([UsageLimit(label: "Woche", percent: 3)])); b.check(m.usageHint.isEmpty && m.limits.count == 1 && m.limitsUpdated != nil, "Werte kommen nicht an")
        s.apply(.failed("x")); b.check(m.limits.count == 1, "ein Fehler löscht die letzten Werte")
        return b.out
    }

    private static func weather() -> [String] {
        let b = Bad("Wetter"), now = Date(), store = TestDefaults()
        let m = model(); m.weather = nil; m.forecast = []
        let hour = (now.timeIntervalSince1970 / 3600).rounded(.down) * 3600
        FakeWeb.start { r, _ in
            if r.url?.host == "geocoding-api.open-meteo.com" {
                return (200, r.url?.query?.contains("Nirgendwo") == true ? "{}" : #"{"results":[{"name":"Jena","latitude":50.9271,"longitude":11.5892}]}"#)
            }
            return (200, #"{"current":{"temperature_2m":-0.6,"weather_code":71,"is_day":0},"daily":{"temperature_2m_max":[2.4],"temperature_2m_min":[-3.5]},"hourly":{"time":[\#(hour - 7200),\#(hour + 3600),\#(hour + 7200)],"temperature_2m":[9,1,2],"weather_code":[0,0,61],"precipitation_probability":[0,null,80],"is_day":[1,0,1]}}"#)
        }
        defer { FakeWeb.stop() }
        let s = WeatherSource(model: m, store: store)
        s.refresh(); wait(0.1); b.check(FakeWeb.asked.isEmpty, "fragt ohne Ort im Netz")
        store.set(" jena ", forKey: "weatherCity"); s.refresh()
        b.check(until { m.weather != nil }, "kein Wetter")
        b.check(m.weather == Weather(city: "Jena", temperature: -1, high: 2, low: -4, symbol: "cloud.snow.fill"), "gelesen: \(m.weather.map { "\($0)" } ?? "nichts")")
        b.check(m.forecast.map(\.temperature) == [1, 2] && m.forecast.map(\.rain) == [0, 80] && m.forecast.map(\.symbol) == ["moon.stars.fill", "cloud.rain.fill"], "Stunden: \(m.forecast)")
        // Only the place leaves the Mac, and only roughly.
        let sent = FakeWeb.asked.compactMap { $0.request.url?.query }.joined(separator: "&")
        b.check(sent.contains("name=jena") && sent.contains("latitude=50.93") && !sent.contains("50.9271"), "gesendet: \(sent)")
        m.weather = nil; store.set("Nirgendwo", forKey: "weatherCity"); let other = WeatherSource(model: m, store: store)
        other.refresh(); _ = until(1) { FakeWeb.asked.count >= 3 }; wait(0.1); b.check(m.weather == nil, "Wetter für einen Ort, den es nicht gibt")
        b.check(WeatherSource.read([:], city: "x", now: now) == nil, "leere Antwort")
        for (code, want) in [(0, "sun.max.fill"), (2, "cloud.sun.fill"), (3, "cloud.fill"), (45, "cloud.fog.fill"), (81, "cloud.heavyrain.fill"), (96, "cloud.bolt.rain.fill"), (1000, "cloud.fill")] {
            b.check(WeatherSource.symbol(code, day: true) == want, "Zeichen für \(code)")
        }
        return b.out
    }

    // MARK: Music

    private static func spotify() -> [String] {
        let b = Bad("Spotify")
        let m = model(), s = SpotifyConnect()
        s.model = m; s.access = ("probe", Date().addingTimeInterval(600))          // no token file, no sign-in
        m.spotifyDevices = []
        var code = 204
        FakeWeb.start { r, _ in
            switch r.url?.path {
            case "/v1/me/player/devices": return (200, #"{"devices":[{"id":"1","name":"iPhone","type":"Smartphone"},{"id":"2","name":"Küche","type":"Speaker","is_active":true,"volume_percent":30},{"name":"ohne Kennung"}]}"#)
            case "/v1/me/player" where r.httpMethod == "GET":
                return (200, #"{"is_playing":true,"progress_ms":61000,"context":{"uri":"spotify:album:A"},"device":{"id":"2","name":"Küche","type":"Speaker"},"item":{"name":"Lied","uri":"spotify:track:T","duration_ms":200000,"artists":[{"name":"A"},{"name":"B"}]}}"#)
            default: return (code, "")
            }
        }
        defer { FakeWeb.stop() }
        _ = result { await s.refreshDevices(); return true }
        b.check(m.spotifyDevices.map(\.name) == ["Küche", "iPhone"] && m.spotifyDevices.first?.volume == 30, "Geräte: \(m.spotifyDevices.map(\.name))")
        if case .remote(let r)? = result({ await s.player() }) { b.check(r.device.name == "Küche" && r.track.artist == "A, B" && r.track.position == 61, "Wiedergabe falsch gelesen") }
        else { b.check(false, "Wiedergabe nicht gelesen") }
        b.check(result { await s.playing() } == Sonos.Playing(track: "spotify:track:T", context: "spotify:album:A", seconds: 61), "Übergabe an Sonos")
        b.check(result { await s.command("playpause", playing: true) } == true, "Taste abgelehnt")
        let last = FakeWeb.asked.last?.request
        b.check(last?.url?.path == "/v1/me/player/pause" && last?.httpMethod == "PUT" && last?.value(forHTTPHeaderField: "Authorization") == "Bearer probe", "Taste geht an die falsche Adresse")
        b.check(result { await s.setVolume(m.spotifyDevices[0], 0.5) } == true && FakeWeb.asked.last?.request.url?.query == "volume_percent=50&device_id=2", "Lautstärke")
        code = 403
        b.check(result { await s.command("next track", playing: true) } == false && result { await s.setVolume(m.spotifyDevices[0], 0.5) } == false, "Ablehnung gilt als Erfolg")
        let n = FakeWeb.asked.count
        b.check(result { await s.command("unfug", playing: true) } == false && FakeWeb.asked.count == n, "unbekannte Taste wird gesendet")
        b.check(!SpotifyConnect.describe(code: 200, Data(#"{"device":{"type":"Speaker","name":"Küche"},"item":{"name":"Lied"}}"#.utf8)).contains("Küche") && SpotifyConnect.describe(code: 500, Data()).contains("500"), "Protokollzeile nennt Namen")
        b.check(Set((0..<20).map { _ in SpotifyConnect.randomString(64) }).count == 20 && SpotifyConnect.randomString(64).count == 64, "Zufallstext")
        for (type, want) in [("Computer", "laptopcomputer"), ("Smartphone", "iphone"), ("TV", "tv"), ("Tablet", "ipad"), ("Speaker", "hifispeaker.fill")] {
            b.check(SpotifyConnect.device(["id": "1", "name": "x", "type": type])?.symbol == want, "Zeichen für \(type)")
        }
        return b.out
    }

    private static func sonos() -> [String] {
        let b = Bad("Sonos im Netz"), room = SonosRoom(id: "R", name: "Küche", host: "10.0.0.3")
        var code = 200
        FakeWeb.start { r, _ in
            let action = (r.value(forHTTPHeaderField: "SOAPACTION") ?? "").components(separatedBy: "#").last?.replacingOccurrences(of: "\"", with: "") ?? ""
            switch action {
            case "GetTransportInfo": return (code, "<CurrentTransportState>PLAYING</CurrentTransportState>")
            case "GetPositionInfo": return (code, "<TrackMetaData>" + Sonos.esc("<dc:title>Lied</dc:title><dc:creator>A</dc:creator>") + "</TrackMetaData>")
            case "GetGroupVolume": return (code, "<CurrentVolume>25</CurrentVolume>")
            case "GetGroupMute": return (code, "<CurrentMute>0</CurrentMute>")
            default: return (code, "<ok/>")
            }
        }
        defer { FakeWeb.stop() }
        func actions(_ work: @escaping @MainActor () async -> Void) -> [String] {
            let n = FakeWeb.asked.count
            _ = result { await work(); return true }
            return FakeWeb.asked.dropFirst(n).map { ($0.request.value(forHTTPHeaderField: "SOAPACTION") ?? "").components(separatedBy: "#").last?.replacingOccurrences(of: "\"", with: "") ?? "" }
        }
        b.check(result { await Sonos.status(room) } == .some(Sonos.Status(playing: true, title: "Lied", artist: "A", art: nil)), "Zustand")
        b.check(FakeWeb.asked.first?.request.url?.absoluteString == "http://10.0.0.3:1400/MediaRenderer/AVTransport/Control", "falsche Adresse")
        for (cmd, playing, want) in [("playpause", true, "Pause"), ("playpause", false, "Play"), ("pause", false, "Pause"), ("play", true, "Play"), ("next track", true, "Next"), ("previous track", true, "Previous")] {
            let sent = actions { await Sonos.control(room, cmd, playing: playing) }; b.check(sent == [want], "Taste „\(cmd)“ sendet \(sent)")
        }
        b.check(result { await Sonos.volume(room) } == .some(RoomVolume.Reading(level: 0.25, muted: false)), "Lautstärke lesen")
        let first = actions { _ = await Sonos.setVolume(room, 0.4, first: true) }, more = actions { _ = await Sonos.setVolume(room, 0.5, first: false) }
        b.check(first == ["SnapshotGroupVolume", "SetGroupMute", "SetGroupVolume"] && more == ["SetGroupVolume"], "Lautstärke stellen: \(first) \(more)")
        b.check(FakeWeb.asked.contains { $0.body.contains("<DesiredMute>0</DesiredMute>") }, "stumme Räume bleiben stumm")
        b.check(FakeWeb.asked.last?.body.contains("<DesiredVolume>50</DesiredVolume>") == true, "falscher Wert gesendet")
        code = 500
        b.check(result { await Sonos.setVolume(room, 0.4, first: false) } == false && result { await Sonos.status(room) } == .some(nil), "Fehler gilt als Erfolg")
        return b.out
    }

    // MARK: Call, clipboard, files

    private static func meeting() -> [String] {
        let b = Bad("Besprechung erkennen"), d = MeetingDetector(), screen = [CGSize(width: 1512, height: 982)]
        b.check(MeetingDetector.matches("us.zoom.xos", d.callApps) && !MeetingDetector.matches("com.apple.VoiceMemos", d.callApps), "Call-App")
        b.check(MeetingDetector.matches("com.google.Chrome.helper", d.browserApps), "Hilfsprozess des Browsers")
        b.check(MeetingDetector.isCall(callMic: false, browser: false, camera: true, appRuns: true) && !MeetingDetector.isCall(callMic: false, browser: false, camera: true, appRuns: false), "Kamera allein (Photo Booth) gilt als Call")
        b.check(MeetingDetector.isCall(callMic: true, browser: false, camera: false, appRuns: true) && !MeetingDetector.isCall(callMic: false, browser: false, camera: false, appRuns: true), "laufende App gilt als Call")
        func browser(_ cam: Bool, _ hint: Bool, _ waited: Double) -> Bool { MeetingDetector.browserCounts(camera: cam, hint: hint, waited: waited, grace: 8) }
        b.check(!browser(false, false, 3) && browser(false, false, 8) && browser(true, false, 0) && browser(false, true, 0), "Mikrofon im Browser")
        func sharing(_ w: [CGSize]) -> Bool { MeetingDetector.covers(w, screens: screen) }
        b.check(sharing([CGSize(width: 1512, height: 944)]), "Rahmen über den ganzen Bildschirm")
        b.check(sharing([CGSize(width: 1512, height: 4), CGSize(width: 4, height: 982)]), "Rahmen aus Streifen")
        b.check(!sharing([CGSize(width: 1512, height: 4)]) && !sharing([CGSize(width: 400, height: 300), CGSize(width: 1512, height: 38)]) && !sharing([]), "gewöhnliche Fenster gelten als Teilen")
        return b.out
    }

    private static func clipboard() -> [String] {
        // Never the real one. withUniqueName() gives two processes the same name when they ask at the same moment, as the languages do on GitHub.
        let b = Bad("Zwischenablage"), pb = NSPasteboard(name: .init("notchrora-selftest-\(UUID().uuidString)"))
        defer { pb.releaseGlobally() }
        let m = model(); m.clipboardOn = true; m.clips = []
        let s = ClipboardSource(model: m, board: pb)
        func copy(_ text: String, _ more: String? = nil) {
            pb.clearContents(); pb.setString(text, forType: .string)
            if let more { pb.setString("", forType: .init(more)) }
            s.check()
        }
        copy("eins"); copy("zwei"); copy("eins"); s.check()
        b.check(m.clips.map(\.text) == ["eins", "zwei"], "Verlauf: \(m.clips.count) Einträge")
        copy("geheim", "org.nspasteboard.ConcealedType"); copy("kurz", "org.nspasteboard.TransientType"); copy("  \n")
        b.check(m.clips.count == 2, "Kennwort oder Leeres landet im Verlauf")
        copy(String(repeating: "x", count: 30_000)); b.check(m.clips.first?.text.count == 20_000, "langer Text ungekürzt")
        pb.clearContents(); pb.writeObjects([URL(fileURLWithPath: "/etc/hosts") as NSURL]); s.check()
        b.check(m.clips.first?.kind == .files([URL(fileURLWithPath: "/etc/hosts")]) && m.clips.first?.text == "hosts", "Datei")
        for i in 1...10 { pb.clearContents(); pb.setData(picture(i, 4) ?? Data(), forType: .png); s.check() }
        let images = m.clips.filter { $0.thumbnail != nil }
        b.check(images.count == ClipboardSource.imageLimit && images.first?.text == L("Image \(10) × \(4)"), "Bilder im Verlauf: \(images.count), „\(images.first?.text ?? "")“")
        for i in 0..<50 { copy("Nr. \(i)") }
        b.check(m.clips.count == ClipboardSource.limit, "Verlauf wächst über \(ClipboardSource.limit)")
        let old = m.clips[5]; s.copy(old); s.check()
        b.check(pb.string(forType: .string) == old.text && m.clips.first?.id == old.id && m.clips.count == ClipboardSource.limit, "erneut kopieren")
        m.clipboardOn = false; copy("aus"); b.check(m.clips.isEmpty, "ausgeschaltet wird weiter mitgelesen")
        return b.out
    }

    private static func picture(_ w: Int, _ h: Int) -> Data? {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        return rep?.representation(using: .png, properties: [:])
    }

    private static func pictures() -> [String] {
        let b = Bad("Bilder umwandeln"), dir = folder(), fm = FileManager.default
        defer { try? fm.removeItem(at: dir) }
        let wide = dir.appendingPathComponent("breit.png"), tall = dir.appendingPathComponent("hoch.png"), text = dir.appendingPathComponent("text.png")
        try? picture(2400, 1200)?.write(to: wide); try? picture(100, 300)?.write(to: tall); try? Data("kein Bild".utf8).write(to: text)
        let before = try? Data(contentsOf: wide)
        func size(_ u: URL?) -> [Int] { u.flatMap { NSImageRep(contentsOf: $0) }.map { [$0.pixelsWide, $0.pixelsHigh] } ?? [] }
        let web = Stow.run(.web, files: [wide, text])
        b.check(web.map(\.lastPathComponent) == ["breit-web.jpg"] && size(web.first) == [2000, 1000], "fürs Web: \(web.map(\.lastPathComponent)) \(size(web.first))")
        b.check(Stow.run(.web, files: [wide]).first?.lastPathComponent == "breit-web 2.jpg", "überschreibt eine vorhandene Datei")
        b.check(size(Stow.run(.send, files: [wide]).first) == [1280, 640] && size(Stow.run(.send, files: [tall]).first) == [100, 300], "zum Verschicken")
        let same = Stow.run(.format("png"), files: [wide]).first
        b.check(same?.lastPathComponent == "breit 2.png" && size(same) == [2400, 1200], "anderes Format: \(same?.lastPathComponent ?? "nichts")")
        b.check((try? Data(contentsOf: wide)) == before, "Original verändert")
        let pdf = Stow.run(.print, files: [wide, tall, text]).first, doc = pdf.flatMap { CGPDFDocument($0 as CFURL) }
        b.check(doc?.numberOfPages == 2 && doc?.page(at: 1)?.getBoxRect(.mediaBox).width == 842 && doc?.page(at: 2)?.getBoxRect(.mediaBox).width == 595, "PDF")
        b.check(pdf.map { ToClaude.detail($0) } == L("PDF · \(count: 2) pages"), "Beschreibung des PDFs")
        let n = (try? fm.contentsOfDirectory(atPath: dir.path))?.count
        b.check(Stow.run(.print, files: [text]).isEmpty && Stow.run(.format("gibtesnicht"), files: [wide]).isEmpty && (try? fm.contentsOfDirectory(atPath: dir.path))?.count == n, "lässt eine leere Datei liegen")
        b.check(Stow.isImage(wide) && Stow.thumbnail(wide) != nil && Stow.thumbnail(text) == nil, "Vorschau")
        return b.out
    }

    private static func transcript() -> [String] {
        guard #available(macOS 26.0, *) else { return [] }
        let b = Bad("Transkript"), dir = folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let text = Transcriber.layout([(1, "Hallo"), (4, "zusammen."), (12, "Neuer Gedanke"), (3700, "Ende")])
        b.check(text == "[00:01] Hallo zusammen.\n\n[00:12] Neuer Gedanke\n\n[1:01:40] Ende", "Absätze: \(text)")
        b.check(Transcriber.layout((0..<12).map { (Double($0) * 5, "x") }).components(separatedBy: "\n\n").count == 2, "Absatz ohne Pause wird zu lang")
        let file = try? Transcriber.write("", for: dir.appendingPathComponent("Call.m4a"))
        b.check(file?.lastPathComponent == "Call.txt" && file.flatMap { try? String(contentsOf: $0, encoding: .utf8) }?.hasSuffix(L("(No speech recognised.)")) == true, "leeres Transkript")
        return b.out
    }

    private static func smallThings() -> [String] {
        let b = Bad("Kleines")
        b.check([Notice.Kind(demo: "calendar"), .init(demo: "claude"), .init(demo: "info"), .init(demo: "?")] == [.calendar, .claude, .info, .system], "Art der Vorführung")
        let m = model()
        var s = ClaudeSession(id: "abcdef12-3456", project: "x", status: .done, message: "", updated: Date()); s.host = "local_99887766"; m.sessions = [s]
        b.check(m.isHookSession(thread: "", ident: "idle-ABCDEF12-3456") && m.isHookSession(thread: "local_99887766", ident: "") && !m.isHookSession(thread: "x", ident: "y"), "Session in der Mitteilung")
        s = ClaudeSession(id: "a", project: "x", status: .done, message: "", updated: Date()); m.sessions = [s]
        b.check(!m.isHookSession(thread: "a", ident: "a"), "kurze Kennung trifft alles")
        let link = ToClaude.link(task: "1+1 & mehr", folder: "/a b", files: [URL(fileURLWithPath: "/x/y.txt")])
        let q = link.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?.queryItems ?? []
        b.check(link?.absoluteString.hasPrefix("claude://code/new?") == true && link?.absoluteString.contains("1%2B1") == true, "Link an Claude")
        b.check(q.first?.value == "1+1 & mehr\n\n" + L("File:\n") + "- /x/y.txt" && q.last?.value == "/a b", "Auftrag an Claude")
        let status = SetupStatus(), lines = status.report.components(separatedBy: "\n")
        b.check(lines.allSatisfy { $0.hasPrefix("– ") }, "ohne Freigaben steht etwas auf erledigt")
        var all = SetupStatus(); all.hooks = .connected; all.claudeApp = true; all.calendar = .fullAccess; all.notices = true; all.accessibility = true; all.calendars = 2
        b.check(all.report.components(separatedBy: "\n").allSatisfy { $0.hasPrefix("✓ ") }, "mit allen Freigaben steht etwas offen")
        all.calendars = 0; b.check(all.report.contains("– "), "Kalender ohne Konto gilt als erledigt")
        return b.out
    }

    // MARK: Windows

    private static func windows() -> [String] {
        let b = Bad("Fenster")
        func window(_ v: NSView, _ size: CGSize = CGSize(width: 760, height: 540)) -> NSWindow {
            v.frame = CGRect(origin: .zero, size: size)
            let w = NSWindow(contentRect: v.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false; w.contentView = v; w.setFrameOrigin(NSPoint(x: -4000, y: -4000)); w.orderFront(nil)
            v.layoutSubtreeIfNeeded()
            return w
        }
        // Settings: every tab is there, and the bar with its names fits in every language.
        let m = model()
        m.calendars = [CalendarChoice(id: "1", title: L("Work"), account: "Google", enabled: true, role: .work)]
        let bar = NSHostingView(rootView: SettingsView(model: m).bar).fittingSize.width
        b.check(bar > 200 && bar <= 740, "Reiter der Einstellungen sind \(Int(bar)) pt breit")
        func scroll(_ v: NSView) -> NSScrollView? { v as? NSScrollView ?? v.subviews.lazy.compactMap(scroll).first }
        for tab in 0...4 {
            let host = NSHostingView(rootView: SettingsView(model: m, tab: tab)), w = window(host)
            let full = until { (scroll(host)?.documentView?.frame.height ?? 0) > 150 }
            b.check(full, "Einstellungen, Reiter \(tab) ist leer")
            if let s = scroll(host), let d = s.documentView { b.check(d.frame.width <= s.contentSize.width + 1, "Einstellungen, Reiter \(tab) ist zu breit") }
            w.orderOut(nil); w.contentView = nil
        }
        // Assistant: no page reaches into the line with the buttons.
        defer { Spot.probe = nil; Probe.setupStep = 0 }
        for step in 0...6 {
            var spots: [String: CGRect] = [:]
            Spot.probe = { spots[$0] = $1 }; Probe.setupStep = step
            let w = window(Demo.setupHost())
            let there = until { (spots["page"]?.height ?? 0) > 40 && spots["line"] != nil }; wait(0.1)      // the state of this Mac comes a moment later
            b.check(there, "Assistent, Schritt \(step) ist leer")
            if let p = spots["page"], let l = spots["line"] { b.check(p.maxY <= l.minY, "Assistent, Schritt \(step) ragt \(Int(p.maxY - l.minY)) pt in die Knöpfe") }
            w.orderOut(nil); w.contentView = nil
        }
        Spot.probe = nil
        // Lower corner: the window is as wide as its text needs, otherwise the title is cut.
        for title in ["Jour fixe", "Abstimmung", "Ärztin", "Call", "Werkstatt"] {
            for (mins, join) in [(12.0, true), (95, false), (-10, false)] {
                for role in CalRole.allCases {
                    m.now = Date(); m.leave = nil
                    var e = event("x", title, at: m.now.addingTimeInterval(mins * 60)); e.role = role
                    if join { e.joinURL = URL(string: "https://zoom.us/j/1") }
                    m.events = [e]
                    let need = NSHostingView(rootView: CornerView(model: m, left: true).fixedSize()).fittingSize.width - Corner.ear, have = Corner.eventWidth(m, e)
                    b.check(need > 60 && (need <= have || have == Corner.most), "Ecke: „\(title)“ (\(role)) braucht \(need) pt, hat \(have)")
                }
            }
        }
        // Music menu: fixed height, so the content must fit into it.
        for music in [true, false] {
            m.track = music ? Track(title: "Weightless", artist: "Marconi Union", isPlaying: true, position: 92, duration: 250) : nil
            let view = MusicLipMenu(model: m).content.padding(LipSpot.menuPad).frame(width: LipSpot.menuSize.width)
            let need = NSHostingView(rootView: view).fittingSize.height, have = LipSpot.menuHeight(music: music)
            b.check(need > 60 && need <= have + 0.5, "Musik-Menü \(music ? "mit" : "ohne") Musik braucht \(need) pt, hat \(have)")
        }
        return b.out
    }
}

/// Writes what macOS keeps about a conversation, under the names of its private classes.
@objc(AuroraTestContact) private final class Contact: NSObject, NSCoding {
    let name: String
    init(_ n: String) { name = n }
    init?(coder: NSCoder) { nil }
    func encode(with c: NSCoder) { c.encode(name as NSString, forKey: "displayName") }
}
@objc(AuroraTestContext) private final class Context: NSObject, NSCoding {
    let group: String?, count: Int, sender: Contact
    init(group: String? = nil, count: Int = 0, sender: String) { self.group = group; self.count = count; self.sender = Contact(sender) }
    init?(coder: NSCoder) { nil }
    func encode(with c: NSCoder) {
        if let group { c.encode(group as NSString, forKey: "displayName") }
        c.encode(count, forKey: "recipientCount"); c.encode(sender, forKey: "sender")
    }
    var data: Data {
        let a = NSKeyedArchiver(requiringSecureCoding: false)
        a.setClassName("_UNNotificationCommunicationContext", for: Context.self)
        a.setClassName("_UNNotificationContact", for: Contact.self)
        a.encode(self, forKey: NSKeyedArchiveRootObjectKey); a.finishEncoding()
        return a.encodedData
    }
}

/// Stands in for the net during the self-test. While it runs, no request leaves the Mac.
private final class FakeWeb: URLProtocol {
    typealias Answer = (URLRequest, String) -> (code: Int, body: String)
    nonisolated(unsafe) private static var answer: Answer?
    nonisolated(unsafe) private static var log: [(request: URLRequest, body: String)] = []
    private static let lock = NSLock()
    static var asked: [(request: URLRequest, body: String)] { lock.lock(); defer { lock.unlock() }; return log }

    static func start(_ a: @escaping Answer) {
        URLCache.shared = URLCache(memoryCapacity: 0, diskCapacity: 0)          // leaves no file in ~/Library/Caches
        lock.lock(); answer = a; log = []; lock.unlock(); URLProtocol.registerClass(FakeWeb.self)
    }
    static func stop() { URLProtocol.unregisterClass(FakeWeb.self); lock.lock(); answer = nil; lock.unlock() }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        var body = ""
        if let s = request.httpBodyStream {
            s.open(); defer { s.close() }
            var data = Data(), buf = [UInt8](repeating: 0, count: 4096)
            while case let n = s.read(&buf, maxLength: buf.count), n > 0 { data.append(buf, count: n) }
            body = String(decoding: data, as: UTF8.self)
        }
        Self.lock.lock(); let a = Self.answer; Self.log.append((request, body)); Self.lock.unlock()
        guard let a, let url = request.url else { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)); return }
        let r = a(request, body)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: r.code, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(r.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
