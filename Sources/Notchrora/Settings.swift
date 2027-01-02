import SwiftUI
import AppKit
import ServiceManagement

/// Das Einstellungsfenster: alles, was vorher in Untermenüs des Menüleisten-Menüs verteilt war.
/// Bewusst ein gewöhnliches Mac-Fenster mit Reitern – Einstellungen sollen vertraut aussehen, nicht wie die Insel.
final class SettingsWindow {
    private var window: NSWindow?
    private let model: IslandModel

    init(model: IslandModel) { self.model = model }

    func show() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 540),
                             styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
            w.title = L("Notchrora – Settings")
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: SettingsView(model: model))
            w.center()
            window = w
        }
        // Die Insel klappt zu, damit sie das Fenster nicht verdeckt.
        if model.pinnedOpen { model.togglePinned() }
        if model.mode == .expanded { model.mode = .compact }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

struct SettingsView: View {
    @ObservedObject var model: IslandModel

    @State var tab = 0
    private static let tabs: [(String, String)] = [
        (L("General"), "gearshape"), (L("Notifications"), "bell"), (L("Calendar"), "calendar"),
        (L("Quick access and shelf"), "folder"), (L("Help"), "questionmark.circle"),
    ]

    var body: some View {
        VStack(spacing: 0) {
            bar
                .padding(.top, 10).padding(.bottom, 8)
                .frame(maxWidth: .infinity)
            Divider()
            Group {
                switch tab {
                case 0: GeneralPane(model: model)
                case 1: NoticesPane(model: model)
                case 2: CalendarPane(model: model)
                case 3: QuickPane(model: model)
                default: HelpPane(model: model)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 760, height: 540)
    }

    /// Eigene Reiterleiste: die von macOS versteckt Reiter hinter einem Pfeil, sobald der Platz knapp wird.
    var bar: some View {
        HStack(spacing: 4) {
            ForEach(Array(Self.tabs.enumerated()), id: \.offset) { i, t in
                Button { tab = i } label: {
                    VStack(spacing: 4) {
                        Image(systemName: t.1).font(.system(size: 17))
                        Text(t.0).font(.system(size: 11)).lineLimit(1).fixedSize()
                    }
                    .foregroundStyle(tab == i ? Color.accentColor : Color.secondary)
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 7).fill(tab == i ? Color.primary.opacity(0.10) : .clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

// MARK: Allgemein

private struct GeneralPane: View {
    @ObservedObject var model: IslandModel
    @State private var login = SMAppService.mainApp.status == .enabled
    @State private var language = Lang.saved
    /// Umgeschaltet wird erst mit dem Neustart; solange steht der Knopf dafür daneben.
    private let savedAtStart = Lang.savedAtStart

    private func part(_ title: String, _ key: String) -> some View {
        Toggle(title, isOn: Binding(get: { model.shows(key) },
                                    set: { on in if on { model.hidden.remove(key) } else { model.hidden.insert(key) } }))
    }

    /// Ohne „Bedienungshilfen“ kennt Notchrora die Lage des Docks nicht und zeigt daneben nichts.
    @State private var dockReadable = AXIsProcessTrusted()

    var body: some View {
        Form {
            // Dieselbe Liste wie Karte und Sprechblase; hier auch, was dort auf „Nicht mehr zeigen“ steht.
            if !model.gaps.isEmpty {
                Section(L("Still missing")) {
                    ForEach(model.gaps) { g in
                        LabeledContent {
                            Button(g.button) { model.fixGap?(g) }
                        } label: {
                            Text(g.title)
                            Text(g.todo(relearn: model.setupRelearn))
                        }
                    }
                }
            }
            Section {
                LabeledContent(Lang.code == "en" ? "Language" : L("Language") + " / Language") {
                    HStack {
                        if language != savedAtStart {
                            Button(L("Restart Notchrora")) { Relaunch.now() }
                        }
                        Picker("", selection: $language) {
                            Text(L("Same as system")).tag("")
                            // Each by its own name, so that whoever picked the wrong one finds the way back.
                            ForEach(Lang.available, id: \.self) { Text(Lang.name($0)).tag($0) }
                        }
                        .labelsHidden().fixedSize()
                        .onChange(of: language) { _, v in
                            if v.isEmpty { UserDefaults.standard.removeObject(forKey: Lang.key) } else { UserDefaults.standard.set(v, forKey: Lang.key) }
                        }
                    }
                }
                Toggle(L("Start Notchrora at login"), isOn: $login)
                    .onChange(of: login) { _, on in
                        do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
                        catch { log("Login-Item: \(error)") }
                        login = SMAppService.mainApp.status == .enabled
                    }
            }
            Section(L("Behaviour")) {
                LabeledContent(L("Expand after")) {
                    HStack {
                        Slider(value: $model.hoverDelay, in: 0.05...1.0, step: 0.05).frame(width: 180)
                        Text(L("\(String(format: "%.2f", locale: Lang.locale, model.hoverDelay)) s")).monospacedDigit().frame(width: 52, alignment: .trailing)
                    }
                }
                Text(L("How long the pointer has to rest on the pill before the island expands."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section(L("What the island shows")) {
                part(L("“To-dos” tab"), "tab.todo")
                part(L("“Focus, clipboard, events” tab"), "tab.work")
                part(L("“Shelf” tab"), "tab.stow")
                part(L("Overview: music"), "home.music")
                part(L("Overview: weather"), "home.weather")
                part(L("Overview: date and next event"), "home.date")
                part(L("Overview: notifications"), "home.notices")
            }
            Section(L("Recording")) {
                Toggle(L("Transcribe automatically after recording"), isOn: $model.autoTranscribe)
                Picker(L("Language of the call"), selection: $model.transcriptLanguage) {
                    Text(L("German")).tag("de-DE")
                    Text(L("English")).tag("en-US")
                }
                Text(L("Transcription runs on this Mac and the audio never leaves it. The first time, macOS downloads Apple’s speech model once."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Dock") {
                if !dockReadable, model.dockPlace == .dock && (model.dockUsageOn || model.dockEventOn) || model.dockShelfOn {
                    LabeledContent(L("Nothing appears next to the Dock because the Accessibility permission is missing.")) {
                        Button(L("Open permission")) {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                        }
                    }
                }
                Picker(L("Event and usage are shown"), selection: $model.dockPlace) {
                    ForEach(DockPlace.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Toggle(L("Claude usage"), isOn: $model.dockUsageOn)
                Text(model.dockPlace == .corners
                     ? L("Three rings at the bottom right show how much is used up in percent: 5 hours, week, week of one model. Point at them to see when they reset.")
                     : L("Shows to the right of the Dock how much of the 5-hour and weekly limits is used and when they reset."))
                    .font(.caption).foregroundStyle(.secondary)
                Toggle(L("Music lip at the right edge of the screen"), isOn: $model.dockMusicOn)
                Text(L("A slim lip with ▶ sits in the middle of the right edge of the screen. It is coloured while music is playing. Point at it and the music comes out."))
                    .font(.caption).foregroundStyle(.secondary)
                Picker(L("Music comes from"), selection: $model.musicFrom) {
                    ForEach(MusicFrom.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Text(model.musicFrom == .spotify
                     ? L("Shows and controls Spotify. For YouTube Music choose “\(MusicFrom.system.title)”.")
                     : L("Shows and controls whatever is playing on this Mac, for example YouTube Music in the browser. Videos show up here too. Instead of the cover the lip shows the icon of the app; the island at the top shows none."))
                    .font(.caption).foregroundStyle(.secondary)
                Toggle(L("Next event"), isOn: $model.dockEventOn)
                Text(model.dockPlace == .corners
                     ? L("The next event of the coming eight hours is shown at the bottom left, shortly before it with a button to join or leave. If nothing is coming up, the corner stays empty.")
                     : L("Shows the next event to the left of the Dock, with a button to join or leave. It is then not repeated in the island at the top."))
                    .font(.caption).foregroundStyle(.secondary)
                Toggle(L("Shelf next to the Dock"), isOn: $model.dockShelfOn)
                Text(L("Shows parked files to the left of the Dock, beyond the event. Only appears when something is on the shelf or you are dragging a file."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if model.musicFrom == .spotify { SpotifySection(model: model) }
            Section(L("Time to leave")) {
                Toggle(L("Remind me when it’s time to leave"), isOn: $model.leaveOn)
                Text(model.locationDenied
                     ? L("Location is off for Notchrora. Turn it on in System Settings → Privacy & Security → Location Services.")
                     : L("For events with an address, Notchrora works out the travel time with Apple Maps and tells you five minutes before you need to leave. The route opens in Google Maps."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section(L("Clipboard")) {
                Toggle(L("Keep a clipboard history"), isOn: $model.clipboardOn)
                Text(L("Notchrora remembers the last 40 texts, images and files you copied, in memory only, and forgets them when it quits. Content that password managers mark as confidential is skipped."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section(L("Appearance")) {
                Picker(L("Colours"), selection: $model.palette) {
                    ForEach(Palette.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Picker(L("Island surface"), selection: $model.glass) {
                    ForEach([GlassStyle.liquid, .frosted, .solid], id: \.self) { Text($0.title).tag($0) }
                }
                if model.hasNotch {
                    Text(L("Translucent northern lights glow around the notch, and their colour shows what Claude is doing right now (colours below). When Claude has a plan, they move from left to right below the notch: they are brightest where Claude is working, and everything to the left of that is done. With up to eight steps, the line at the edge has one piece per step. When Claude needs you, everything glows in a colour of its own (gold) and much larger. When several sessions are working at once, there is a white dot per session at the left edge (four means four or more). A red half circle at the top right means recording. You see everything else as soon as you point at the notch."))
                        .font(.caption).foregroundStyle(.secondary)
                    Toggle(L("Northern lights while Claude is working or done"), isOn: Binding(get: { model.workLight }, set: { on in
                        model.workLight = on
                        if on { model.previewLight() }
                    }))
                    NotchLight.Colors(model: model)
                    LabeledContent(L("Strength of the northern lights")) {
                        Slider(value: Binding(get: { model.auroraStrength }, set: { model.auroraStrength = ($0 * 10).rounded() / 10; model.previewLight() }), in: IslandModel.auroraRange)
                            .frame(width: 190)
                        Text(L("\(Int((model.auroraStrength * 100).rounded()))%")).monospacedDigit().foregroundStyle(.secondary).frame(width: 48, alignment: .trailing)
                    }
                    Toggle(L("Expand by itself for Claude"), isOn: $model.claudeOpens)
                    Text(L("Off: the light flares up once. When Claude is done, all colours keep glowing until you point at the notch, for a minute at most. When Claude needs you, the notch grows sideways and tells you why. You can allow and answer as soon as you point at it."))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section(L("Northern lights in the island")) {
                LabeledContent(L("Working, plan, needs you, limit warning, done")) {
                    Button(L("Show the states")) { model.runTour() }
                }
                Text(L("Red glow: 95% of the 5-hour limit is used."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in dockReadable = AXIsProcessTrusted() }
    }
}

// MARK: Mitteilungen

private struct NoticesPane: View {
    @ObservedObject var model: IslandModel

    private var apps: [(id: String, name: String)] {
        var ids = NoticeFilter.messengers + ["com.apple.mail", "com.google.chrome", "com.apple.ical", Apps.claude]
        for n in model.notices { if let a = n.appID?.lowercased(), !ids.contains(a) { ids.append(a) } }
        var seen = Set<String>()
        return ids.filter { Apps.url($0) != nil }.compactMap { id in
            let name = Apps.name(id)
            return seen.insert(name).inserted ? (id, name) : nil
        }
    }

    var body: some View {
        Form {
            Section(L("Meeting mode")) {
                Picker(L("Mode"), selection: $model.meetingSetting) {
                    Text(L("Automatic")).tag(IslandModel.Meeting.auto)
                    Text(L("Turn on now")).tag(IslandModel.Meeting.on)
                    Text(L("Off")).tag(IslandModel.Meeting.off)
                }
                .pickerStyle(.segmented)
                Text(L("Automatic: during a call, Notchrora shows notifications without their content; while you share your screen, nothing expands."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section(L("These apps may expand the island")) {
                ForEach(apps, id: \.id) { app in
                    Toggle(app.name, isOn: Binding(get: { model.filter.popsUp(app: app.id) },
                                                   set: { on in if on != model.filter.popsUp(app: app.id) { model.filter.toggle(app: app.id) } }))
                }
                Text(L("Without a tick, the app’s notifications only appear quietly in the list."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: Kalender & Wetter

private struct CalendarPane: View {
    @ObservedObject var model: IslandModel
    @State private var city = ""

    private var accounts: [String] {
        var out: [String] = []
        for c in model.calendars where !out.contains(c.account) { out.append(c.account) }
        return out
    }

    var body: some View {
        Form {
            Section(L("Weather")) {
                HStack {
                    TextField(L("Place"), text: $city, prompt: Text(L("e.g. London")))
                        .onSubmit { model.setWeatherCity?(city) }
                    Button(L("Save")) { model.setWeatherCity?(city) }.disabled(city == model.weatherCity)
                }
                Text(L("The place name is sent to the weather service Open-Meteo. Leave it empty to turn weather off."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section(L("Reminders")) {
                Toggle(L("Sound when an event starts"), isOn: Binding(
                    get: { UserDefaults.standard.object(forKey: "calendarSound") as? Bool ?? true },
                    set: { UserDefaults.standard.set($0, forKey: "calendarSound") }))
                Button(L("Play sound")) { IslandModel.playMeetingSound() }
                Text(L("Notchrora reminds you five minutes before without sound (for twelve seconds) and at the start with sound. That reminder stays for one minute, or until you dismiss it or join. During a call the sound stays off."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if model.calendars.isEmpty {
                Section(L("Calendar")) { Text(L("No calendars found.")).foregroundStyle(.secondary) }
            } else {
                Section {
                    Text(L("Mark each calendar as work or private. Events then carry a briefcase or a house, the week view can be filtered by it, and in meeting mode Notchrora shows private events without a title."))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            ForEach(accounts, id: \.self) { account in
                Section(account) {
                    ForEach(model.calendars.filter { $0.account == account }) { c in
                        HStack {
                            Toggle(c.title, isOn: Binding(get: { c.enabled }, set: { _ in model.toggleCalendar?(c.id) }))
                            Spacer()
                            Picker("", selection: Binding(get: { c.role }, set: { model.setCalendarRole?(c.id, $0) })) {
                                ForEach(CalRole.allCases, id: \.self) { Text($0.title).tag($0) }
                            }
                            .labelsHidden().frame(width: 130).disabled(!c.enabled)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { city = model.weatherCity }
    }
}

// MARK: Schnellzugriff und Ablage

private struct QuickPane: View {
    @ObservedObject var model: IslandModel
    @State private var folders: [String] = []

    var body: some View {
        Form {
            Section(L("Quick access to folders")) {
                if folders.isEmpty { Text(L("No folder chosen yet.")).foregroundStyle(.secondary) }
                ForEach(folders, id: \.self) { path in
                    HStack {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable().frame(width: 18, height: 18)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(FileManager.default.displayName(atPath: path))
                            Text((path as NSString).abbreviatingWithTildeInPath).font(.caption).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.middle)
                        }
                        Spacer()
                        Button(L("Remove")) { save(folders.filter { $0 != path }) }
                    }
                }
                Button(L("Add folder …")) { add() }
                Text(L("Open the folders with the folder icon at the top right of the island."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section(L("Shelf")) {
                Picker(L("Files leave the shelf"), selection: $model.shelfMinutes) {
                    Text(L("after 10 minutes")).tag(10)
                    Text(L("after 30 minutes")).tag(30)
                    Text(L("after 1 hour")).tag(60)
                    Text(L("after 4 hours")).tag(240)
                    Text(L("never")).tag(0)
                }
                Text(L("The shelf only remembers where a file is. Drag it into a folder and it moves there, as in the Finder; hold ⌥ to copy it. Nothing is deleted when a file leaves the shelf."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear { folders = UserDefaults.standard.stringArray(forKey: "quickFolders") ?? [] }
    }

    private func save(_ list: [String]) {
        folders = list
        UserDefaults.standard.set(list, forKey: "quickFolders")
    }

    private func add() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = true
        panel.prompt = L("Add")
        panel.message = L("Choose folders for quick access in Notchrora.")
        panel.begin { answer in
            guard answer == .OK else { return }
            var list = folders
            for u in panel.urls where !list.contains(u.path) { list.append(u.path) }
            save(list)
        }
    }
}

// MARK: Kurz erklärt

private struct HelpPane: View {
    @ObservedObject var model: IslandModel

    private static let keys: [(String, String)] = [
        ("⌃⌥I", L("Open the island and keep it open")), ("Esc", L("Close the island again")),
        ("⌃⌥J", L("Jump to the Claude session that needs you")),
        ("⌃⌥Y", L("Allow the visible Claude request (not if it is risky or not fully visible)")),
        ("⌃⌥N", L("Deny the visible Claude request")),
    ]
    private static let tricks: [(String, String)] = [
        (L("Park files"), L("Drag files onto the island. They wait in the “Shelf” tab, and you can drag them into any app.")),
        (L("Convert images"), L("Click “Convert images” on the shelf. The copy lands next to the original.")),
        (L("Paste something you copied earlier"), L("The tab with the clock holds the clipboard history. Click an entry, then paste as usual.")),
        (L("Calendar and weather"), L("Clicking the tile opens the app.")),
        (L("Read a notice later"), L("“Later” closes the card, the notice stays in the list.")),
    ]

    var body: some View {
        Form {
            Section(L("Keyboard shortcuts")) {
                ForEach(Self.keys, id: \.0) { key, what in
                    LabeledContent(what) { Text(key).font(.system(.body, design: .monospaced)) }
                }
            }
            Section(L("Easy to miss")) {
                ForEach(Self.tricks, id: \.0) { title, what in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                        Text(what).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Section {
                Button(L("Open setup again")) { model.openSetup?() }
                Button(L("Show a test notice")) {
                    model.post(Notice(kind: .claude, appID: Apps.claude, appName: "Notchrora", title: L("This is what a notice looks like"),
                                      body: L("Move the pointer over the island to see everything.")))
                }
            }
        }
        .formStyle(.grouped)
    }
}

/// Spotify Connect: Client-ID eintragen, anmelden, abmelden. Für die Raumwahl im Musik-Widget am Dock.
private struct SpotifySection: View {
    @ObservedObject var model: IslandModel
    @State private var id = SpotifyConnect.shared.clientID

    var body: some View {
        Section(L("Music in other rooms")) {
            if model.spotifyConnected {
                HStack {
                    Label(L("Connected to Spotify"), systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    Spacer()
                    Button(L("Sign out")) { SpotifyConnect.shared.signOut() }
                }
                Text(L("Use the speaker button in the music lip to send the music to a Sonos room or another device."))
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                TextField(L("Client ID"), text: $id).textFieldStyle(.roundedBorder)
                    .onChange(of: id) { _, v in SpotifyConnect.shared.clientID = v }
                HStack {
                    Button(L("Sign in to Spotify")) { SpotifyConnect.shared.signIn() }.disabled(id.trimmingCharacters(in: .whitespaces).isEmpty)
                    Button(L("Open Spotify developer page")) { NSWorkspace.shared.open(URL(string: "https://developer.spotify.com/dashboard")!) }
                }
                Text(L("Once only: create an app on the developer page, enter \(SpotifyConnect.redirect) as “Redirect URI” and tick “Web API”. Paste the client ID here and sign in. Requires Spotify Premium."))
                    .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
    }
}

extension Demo {
    /// Probebild der Einstellungen (`--snapshot-settings <png> <reiter 0…5>`): echtes Fenster außerhalb des Bildschirms,
    /// damit AppKit-Bedienelemente mitgezeichnet werden.
    @MainActor static func snapshotSettings(to path: String, tab: Int) {
        let m = IslandModel(persist: false)
        m.calendars = [CalendarChoice(id: "1", title: L("Work"), account: "Google", enabled: true),
                       CalendarChoice(id: "2", title: L("Private"), account: "Google", enabled: true)]
        // AURORA_NOTCH=1: as at a notch; AURORA_SCROLL=600 shows what lies further down.
        let env = ProcessInfo.processInfo.environment
        if env["AURORA_NOTCH"] != nil { m.hasNotch = true; m.notchWidth = 185 }
        let host = NSHostingView(rootView: SettingsView(model: m, tab: tab))
        host.frame = NSRect(x: 0, y: 0, width: 760, height: 540)
        let w = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        w.appearance = NSAppearance(named: ProcessInfo.processInfo.environment["AURORA_LIGHT"] == "1" ? .aqua : .darkAqua)
        w.contentView = host
        w.setFrameOrigin(NSPoint(x: -4000, y: -4000)); w.orderFront(nil)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(1.0))
        if let down = env["AURORA_SCROLL"].flatMap(Double.init) {
            func find(_ v: NSView) -> NSScrollView? { v as? NSScrollView ?? v.subviews.lazy.compactMap(find).first }
            if let scroll = find(host) {
                scroll.contentView.scroll(to: NSPoint(x: 0, y: down)); scroll.reflectScrolledClipView(scroll.contentView)
                RunLoop.main.run(until: Date().addingTimeInterval(0.5))
            }
        }
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}
