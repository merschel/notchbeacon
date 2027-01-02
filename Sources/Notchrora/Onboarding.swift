import SwiftUI
import AppKit
import Combine
import EventKit
import ServiceManagement

/// Der Einrichtungsassistent für den ersten Start. Er führt durch alles, was Notchrora von außen braucht:
/// die Verbindung zu Claude Code, den Kalender, die Mitteilungen anderer Apps (samt Chrome) und die
/// Freigaben, die nur du selbst in den Systemeinstellungen erteilen kannst.
/// Jeder Schritt zeigt live, ob er erledigt ist; nichts davon ist Pflicht.
final class OnboardingWindow: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let model: IslandModel

    init(model: IslandModel) { self.model = model }

    static var done: Bool {
        get { UserDefaults.standard.bool(forKey: "onboarded") }
        set { UserDefaults.standard.set(newValue, forKey: "onboarded") }
    }

    func show() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 540),
                             styleMask: [.titled, .closable], backing: .buffered, defer: false)
            w.title = L("Set up Notchrora")
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.contentView = NSHostingView(rootView: OnboardingView(model: model) { [weak self] in self?.finish() })
            w.center()
            window = w
        }
        if model.pinnedOpen { model.togglePinned() }
        if model.mode == .expanded { model.mode = .compact }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    private func finish() {
        window?.close()
    }

    /// Auch wer das Fenster einfach schließt, wird beim nächsten Start nicht erneut gefragt.
    func windowWillClose(_ notification: Notification) {
        Self.done = true
        UserDefaults.standard.set(true, forKey: "snapAsked")
        window = nil
    }
}

/// Was der Assistent über den Zustand des Macs weiß. Wird im Sekundentakt neu gelesen.
struct SetupStatus: Equatable {
    var hooks = ClaudeHooks.State.missing
    /// Die anderen Coding-KIs auf diesem Mac und ob sie verbunden sind.
    var others: [Agent: ClaudeHooks.State] = [:]
    var claudeApp = false
    var calendar = EKAuthorizationStatus.notDetermined
    var notices = false
    var chrome = false
    var accessibility = false
    /// Claude Code wird auf diesem Mac benutzt (sonst fehlt an den Hooks nichts).
    var claudeCode = false
    /// Zahl der Kalender, die macOS kennt; nil = noch nicht gelesen.
    var calendars: Int?

    static func read(model: IslandModel) -> SetupStatus {
        SetupStatus(hooks: ClaudeHooks.state(),
                    others: Dictionary(uniqueKeysWithValues: Agent.others.filter(\.found).map { ($0, ClaudeHooks.state($0)) }),
                    claudeApp: Apps.url(Apps.claude) != nil,
                    calendar: EKEventStore.authorizationStatus(for: .event),
                    notices: !model.notificationsDenied,
                    chrome: Apps.url("com.google.Chrome") != nil,
                    accessibility: Accessibility.trusted,
                    claudeCode: FileManager.default.fileExists(atPath: NSHomeDirectory() + "/.claude"),
                    calendars: model.calendarsRead ? model.calendars.count : nil)
    }

    /// Kurzfassung als Text. Die laufende App schreibt sie nach „einrichtung.txt“, damit auch Claude den Stand prüfen kann.
    var report: String {
        func line(_ ok: Bool, _ name: String, _ todo: String) -> String { (ok ? "✓ " : "– ") + name + (ok ? "" : " – " + todo) }
        return ([
            line(hooks == .connected, L("Claude Code connected"),
                 hooks == .unreadable ? L("~/.claude/settings.json is not valid JSON") : L("click “Connect to Claude” in the setup assistant")),
        ] + Agent.others.compactMap { a in others[a].map {
            line($0 == .connected, L("\(a.name) connected (optional)"),
                 $0 == .unreadable ? L("~/\(a.settingsPath) is not valid JSON") : L("connect it in the setup assistant under “Other AIs”"))
        } } + [
            line(claudeApp, L("Claude app found"), L("install Claude for Mac (needed to jump to sessions and for usage levels)")),
            line(calendar == .fullAccess && calendars != 0, L("Calendar access"), calendar == .fullAccess
                 ? L("granted, but no account found: System Settings → Internet Accounts → add account, turn on “Calendars”")
                 : L("allow it in the setup assistant or in System Settings → Privacy & Security → Calendars → Notchrora: Full Access")),
            line(notices, L("Notifications from other apps readable"), L("System Settings → Privacy & Security → Full Disk Access → turn on Notchrora, then restart Notchrora")),
            line(accessibility, L("Accessibility (optional, for displays next to the Dock)"), L("System Settings → Privacy & Security → Accessibility → turn on Notchrora")),
        ]).joined(separator: "\n")
    }
}

private struct OnboardingView: View {
    @ObservedObject var model: IslandModel
    let close: () -> Void
    @State var step = Probe.setupStep
    @State private var status = SetupStatus()
    @State private var hookError = ""
    @State private var city = ""
    @State private var login = SMAppService.mainApp.status == .enabled
    @State private var copied = ""
    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private static let steps = [L("Welcome"), "Claude", L("Other AIs"), L("Calendar"), L("Notifications"), L("Extras"), L("Done")]

    private func ok(_ i: Int) -> Bool? {
        switch i {
        case 1: return status.hooks == .connected
        case 3: return status.calendar == .fullAccess
        case 4: return status.notices
        default: return nil
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            // Links: die Schritte mit ihrem Stand.
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Image(nsImage: AuroraSymbol.menuBar()).foregroundStyle(Color.accentColor)
                    Text("Notchrora").font(.system(size: 15, weight: .semibold))
                }
                .padding(.bottom, 14).padding(.leading, 8)
                ForEach(Array(Self.steps.enumerated()), id: \.offset) { i, name in
                    Button { step = i } label: {
                        HStack(spacing: 8) {
                            Group {
                                if let ok = ok(i) {
                                    Image(systemName: ok ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(ok ? Color.green : Color.secondary)
                                } else {
                                    Image(systemName: "circle.fill").font(.system(size: 5)).foregroundStyle(.tertiary)
                                }
                            }
                            .frame(width: 16)
                            Text(name).font(.system(size: 13, weight: step == i ? .semibold : .regular))
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 8).padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 7).fill(step == i ? Color.primary.opacity(0.10) : .clear))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }
            .padding(14)
            .frame(width: 176)
            .background(Color.primary.opacity(0.04))
            Divider()
            // Rechts: der Schritt selbst, darunter Zurück/Weiter.
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 12) { page }
                    .background { if let probe = Spot.probe { GeometryReader { g in let _ = probe("page", g.frame(in: .global)); Color.clear } } }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(.horizontal, 26).padding(.top, 24)
                Divider().background { if let probe = Spot.probe { GeometryReader { g in let _ = probe("line", g.frame(in: .global)); Color.clear } } }
                HStack {
                    if step > 0 { Button(L("Back")) { step -= 1 } }
                    Spacer()
                    if step < Self.steps.count - 1 {
                        Button(ok(step) == false ? L("Skip") : L("Next")) { step += 1 }.keyboardShortcut(.defaultAction)
                    } else {
                        Button(L("Show demo")) { close(); model.runTour() }
                        Button(L("Let’s go")) { close() }.keyboardShortcut(.defaultAction)
                    }
                }
                .padding(.horizontal, 20).padding(.vertical, 12)
            }
        }
        .frame(width: 760, height: 540)
        .onAppear {
            status = .read(model: model)
            city = model.weatherCity
        }
        .onReceive(tick) { _ in
            let now = SetupStatus.read(model: model)
            if now != status { status = now }
        }
    }

    // MARK: Bausteine

    private func title(_ t: String, _ sub: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(t).font(.system(size: 20, weight: .semibold))
            Text(sub).font(.system(size: 13)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.bottom, 4)
    }

    private func state(_ ok: Bool, _ yes: String, _ no: String) -> some View {
        Label(ok ? yes : no, systemImage: ok ? "checkmark.circle.fill" : "exclamationmark.circle")
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(ok ? Color.green : Color.orange)
    }

    private func note(_ t: String) -> some View {
        Text(t).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func point(_ n: String, _ t: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(n).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary).frame(width: 14, alignment: .trailing)
            Text(.init(t)).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func open(_ url: String) { if let u = URL(string: url) { NSWorkspace.shared.open(u) } }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { if copied == text { copied = "" } }
    }

    private func restart() { Relaunch.now() }

    // MARK: Seiten

    @ViewBuilder private var page: some View {
        switch step {
        case 0: welcome
        case 1: claude
        case 2: others
        case 3: calendar
        case 4: notices
        case 5: extras
        default: finish
        }
    }

    @ViewBuilder private var welcome: some View {
        title(L("Welcome to Notchrora"), L("Notchrora is the small island at the top centre of your screen. It shows what Claude is working on, your next event, music and notifications, and it expands when you rest the pointer on it."))
        point("1", L("**Pointer on the island:** it expands. Pointer away: it closes again."))
        point("2", L("The **gear** at the top right of the open island, or the mountains in the menu bar, open the settings."))
        point("3", L("**Drag files onto the island** to park them on the shelf for a while."))
        Spacer().frame(height: 6)
        note(L("The next steps connect Notchrora to Claude, your calendar and your apps’ notifications. Only you can grant some of the permissions, in System Settings. The assistant opens the right place each time and shows when it has worked. You can skip any step and come back later via Settings → Help."))
    }

    @ViewBuilder private var claude: some View {
        title(L("Connect Claude"), L("Notchrora adds a few hooks to Claude Code’s settings so the island can show what Claude Code is working on, when it is done and when it needs an approval."))
        switch status.hooks {
        case .connected: state(true, L("Claude Code is connected."), "")
        case .partial: state(false, "", L("The connection is incomplete. Please connect again."))
        case .missing: state(false, "", L("Claude Code is not connected yet."))
        case .unreadable: state(false, "", L("The file ~/.claude/settings.json is damaged. Notchrora won’t touch it."))
        }
        if status.hooks != .connected, status.hooks != .unreadable {
            Button(L("Connect to Claude")) {
                do { try ClaudeHooks.install(); hookError = "" } catch { hookError = error.localizedDescription }
                status = .read(model: model)
            }
            .controlSize(.large)
        }
        if !hookError.isEmpty { Text(hookError).font(.system(size: 12)).foregroundStyle(.red) }
        if status.hooks == .connected {
            note(L("Important: the hooks only apply to sessions that start afterwards. A Claude session that is already running appears in the island once you restart it or open a new one."))
        }
        Spacer().frame(height: 2)
        note(L("What happens: Notchrora adds entries to ~/.claude/settings.json and first makes a one-time backup next to it, settings.json.vor-notchrora. Entries from other tools are left alone. The hooks pass on only what is needed (project, status, tool name), no file contents and no prompts, and everything stays on this Mac."))
        if !status.claudeApp {
            state(false, "", L("The Claude app for Mac was not found."))
            note(L("Without it you can’t jump to a session or see usage levels (5-hour and weekly limit)."))
        } else {
            note(L("Usage levels (5-hour and weekly limit): Claude Code has to be signed in once in the terminal. Open Terminal, run “claude”, then “/login”. Without the sign-in, only this display stays empty."))
        }
    }

    @ViewBuilder private var others: some View {
        title(L("Connect other AIs"), L("If you also use another coding AI, the island shows it the same way: what it is working on and when it is done. Everything here is optional."))
        ForEach(Agent.others.filter { status.others[$0] != nil }) { a in
            let now = status.others[a] ?? .missing
            HStack(spacing: 8) {
                Image(systemName: now == .connected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(now == .connected ? Color.green : Color.secondary).frame(width: 16)
                    .accessibilityLabel(now == .connected ? L("connected") : L("not connected"))
                VStack(alignment: .leading, spacing: 2) {
                    Text(a.title).font(.system(size: 13, weight: .medium))
                    Text(now == .unreadable ? L("~/\(a.settingsPath) is damaged. Notchrora won’t touch it.") : a.offers)
                        .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                if now != .unreadable {
                    Button(now == .connected ? L("Disconnect") : L("Connect")) {
                        do {
                            if now == .connected { try ClaudeHooks.remove(a) } else { try ClaudeHooks.install(a) }
                            hookError = ""
                        } catch { hookError = error.localizedDescription }
                        status = .read(model: model)
                    }
                    .accessibilityLabel(now == .connected ? L("Disconnect \(a.name)") : L("Connect \(a.name)"))
                }
            }
        }
        if status.others.isEmpty { state(false, "", L("No other coding AI was found on this Mac.")) }
        if !hookError.isEmpty { Text(hookError).font(.system(size: 12)).foregroundStyle(.red) }
        if status.others[.codex] == .connected {
            note(L("Codex asks once whether to trust Notchrora’s hooks. Until then it reports nothing: in the ChatGPT app under Settings → Hooks, in the terminal with “/hooks”."))
        }
        Spacer().frame(height: 2)
        note(L("The connection applies to sessions that start afterwards. Notchrora only adds its own entries and first makes a backup next to the file (ending in .vor-notchrora). It doesn’t pass on prompts or file contents, and everything stays on this Mac."))
        note(L("Claude and Codex also report when you use them in VS Code. Cloud tasks don’t run on this Mac and therefore don’t appear."))
    }

    private var accounts: [String] {
        var out: [String] = []
        for c in model.calendars where !out.contains(c.account) { out.append(c.account) }
        return out
    }

    @ViewBuilder private var calendar: some View {
        title(L("Calendar"), L("Notchrora shows your next event, reminds you five minutes before and at the start, and offers “Join” for Zoom, Teams and Meet links. It reads the calendars set up in your Mac’s Calendar app."))
        switch status.calendar {
        case .fullAccess:
            state(true, L("Calendar access granted."), "")
            if model.calendars.isEmpty {
                note(L("No calendars were found. Add your account (e.g. Google) under System Settings → Internet Accounts and turn on “Calendars” there."))
                Button(L("Open Internet Accounts")) { open("x-apple.systempreferences:com.apple.Internet-Accounts-Settings.extension") }
            } else {
                note(L("Which calendars should appear in the island, and which are work or private? Notchrora has made a suggestion, so correct whatever is wrong. In meeting mode, Notchrora shows private events without a title."))
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(accounts, id: \.self) { account in
                            Text(account).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).padding(.top, 6)
                            ForEach(model.calendars.filter { $0.account == account }) { c in
                                HStack {
                                    Toggle(c.title, isOn: Binding(get: { c.enabled }, set: { _ in model.toggleCalendar?(c.id) }))
                                        .toggleStyle(.checkbox).font(.system(size: 13))
                                    Spacer()
                                    Picker("", selection: Binding(get: { c.role }, set: { model.setCalendarRole?(c.id, $0) })) {
                                        ForEach(CalRole.allCases, id: \.self) { Text($0.title).tag($0) }
                                    }
                                    .labelsHidden().controlSize(.small).frame(width: 120).disabled(!c.enabled)
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 190)
                note(L("Missing an account? System Settings → Internet Accounts → add account and turn on “Calendars”."))
            }
        case .notDetermined:
            state(false, "", L("Notchrora can’t read the calendar yet."))
            Button(L("Allow calendar access")) { model.requestCalendar?() }.controlSize(.large)
            note(L("macOS will ask in a moment. Please choose “Allow Full Access”. Notchrora only reads events and changes nothing."))
        default:
            state(false, "", L("Calendar access was denied or only partly granted."))
            Button(L("Open System Settings")) { open("x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") }
            note(L("Choose “Full Access” for Notchrora there. If nothing changes here afterwards, restart Notchrora."))
            Button(L("Restart Notchrora")) { restart() }
        }
    }

    @ViewBuilder private var notices: some View {
        title(L("Notifications from other apps"), L("Notchrora has no direct line to Slack, Mail or Chrome. It reads what macOS puts into Notification Center, and that requires Full Disk Access."))
        state(status.notices, L("Notchrora can read notifications."), L("Full Disk Access is still missing."))
        if !status.notices {
            point("1", L("Open System Settings and turn on the switch for **Notchrora**."))
            point("2", L("macOS will then want to restart Notchrora. That is as it should be."))
            HStack {
                Button(L("Open Full Disk Access")) { open("x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") }.controlSize(.large)
                Button(L("Restart Notchrora")) { restart() }
            }
        }
        Divider().padding(.vertical, 2)
        Text(L("To make sure something arrives")).font(.system(size: 13, weight: .semibold))
        point("•", L("**Don’t turn an app’s notifications off completely**, or macOS records nothing and Notchrora sees nothing. If the banners bother you, go to System Settings → Notifications → the app and untick only **“Desktop”**; “Notification Center” has to stay on."))
        if status.chrome {
            point("•", L("**Gmail in Chrome:** in Gmail, turn on Settings → General → “Desktop notifications” and let Chrome show notifications for mail.google.com."))
            point("•", L("**Block Google Calendar in Chrome** (calendar.google.com). Notchrora announces events itself, otherwise each one arrives twice. You can block claude.ai too if you like."))
            HStack {
                Button(L("Notifications in System Settings")) { open("x-apple.systempreferences:com.apple.Notifications-Settings.extension") }
                Button(copied.isEmpty ? L("Copy Chrome address") : L("Copied, paste into Chrome")) { copy("chrome://settings/content/notifications") }
            }
        } else {
            Button(L("Notifications in System Settings")) { open("x-apple.systempreferences:com.apple.Notifications-Settings.extension") }
        }
        note(L("You can choose later which apps may expand the island, under Settings → Notifications."))
    }

    @ViewBuilder private var extras: some View {
        title(L("Extras"), L("Everything here is optional and can be changed later in the settings."))
        HStack {
            Text(L("Weather location")).font(.system(size: 13))
            TextField(L("Place"), text: $city, prompt: Text(L("e.g. London"))).frame(width: 200)
                .onSubmit { model.setWeatherCity?(city) }
            Button(L("Save")) { model.setWeatherCity?(city) }.disabled(city == model.weatherCity)
        }
        note(L("Only the place name goes to the weather service Open-Meteo. Leave it empty to turn weather off."))
        Picker(L("Colours"), selection: $model.palette) {
            ForEach(Palette.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        .frame(width: 330)
        Toggle(L("Start Notchrora at login"), isOn: $login)
            .onChange(of: login) { _, on in
                do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
                catch { login = SMAppService.mainApp.status == .enabled }
            }
        Divider().padding(.vertical, 2)
        note(L("macOS asks for these only when you first use them: recording a call (screen and system audio recording, microphone), transcripts (speech recognition) and music control for Spotify (automation). Allow each one. Notchrora only records when you press “Record audio” yourself, and everything stays on this Mac."))
    }

    @ViewBuilder private var finish: some View {
        title(L("Ready to go"), L("This is where your setup stands:"))
        state(status.hooks == .connected, L("Claude Code is connected."), L("Claude Code is not connected, so the island shows no sessions."))
        state(status.calendar == .fullAccess, L("Calendar access is granted."), L("No calendar access, so events and reminders are missing."))
        state(status.notices, L("Notifications from other apps are arriving."), L("No Full Disk Access, so notifications from other apps are missing."))
        Spacer().frame(height: 4)
        note(L("You can click open items directly on the left. You will find the assistant later under Settings → Help → “Open setup again”. If something doesn’t work, ~/Library/Logs/Notchrora.log shows what Notchrora is doing (in German). Claude can read the file for you."))
    }
}

extension Demo {
    /// Probebild einer Assistenten-Seite: `Notchrora --snapshot-setup <png> <schritt 0…6>`.
    @MainActor static func snapshotSetup(to path: String, step: Int) {
        Probe.setupStep = step
        let host = setupHost()
        host.frame = NSRect(x: 0, y: 0, width: 760, height: 540)
        let w = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        w.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }

    /// The assistant at the step in `Probe.setupStep`, for previews and the self-test.
    @MainActor static func setupHost() -> NSView {
        let m = IslandModel(persist: false)
        m.calendars = [CalendarChoice(id: "1", title: L("Work"), account: "Google", enabled: true),
                       CalendarChoice(id: "2", title: L("Private"), account: "Google", enabled: true),
                       CalendarChoice(id: "3", title: L("Holidays in Germany"), account: "Google", enabled: false)]
        return NSHostingView(rootView: OnboardingView(model: m) {})
    }
}
