import AppKit
import Combine
import SwiftUI
import ServiceManagement

/// Ends a self-test that hangs and prints where it stands. Without this GitHub cancels the job after 20 minutes and the log stays empty.
enum SelfTestLimit {
    static func start() {
        let seconds = Double(ProcessInfo.processInfo.environment["AURORA_TEST_LIMIT"] ?? "") ?? 300
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds) {
            let p = Process(), pipe = Pipe()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
            p.arguments = ["\(getpid())", "1", "-mayDie"]
            p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
            var text = ""
            if (try? p.run()) != nil { text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self) }
            // Only the main thread: from its line to the next thread.
            let graph = text.components(separatedBy: "\n").drop { !$0.contains("Thread_") }
            let main = graph.prefix(1) + graph.dropFirst().prefix { !$0.contains("Thread_") }
            print("Selbsttest: nach \(Int(seconds)) Sekunden abgebrochen, er steht hier:\n" + main.prefix(150).joined(separator: "\n"))
            fflush(stdout)
            _exit(1)
        }
    }
}

// MARK: - Fenster

class IslandPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        ignoresMouseEvents = true
        isMovable = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        // Tastatur nur, wenn ein Textfeld (Aufgabe, Notiz) angeklickt wird – nie für Knöpfe.
        becomesKeyOnlyIfNeeded = true
        allowsToolTipsWhenApplicationIsInactive = true      // Notchrora ist nie die aktive App
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Notchrora has no menu bar of its own, and without an Edit menu macOS does not know ⌘V and the others in text fields.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let text = firstResponder as? NSTextView, text.isEditable, let action = Self.editing(event) { return NSApp.sendAction(action, to: text, from: self) }
        return super.performKeyEquivalent(with: event)
    }
    static func editing(_ e: NSEvent) -> Selector? {
        let flags = e.modifierFlags.intersection([.command, .shift, .option, .control])
        switch (e.charactersIgnoringModifiers?.lowercased(), flags) {
        case ("v", .command): return #selector(NSText.paste(_:))
        case ("c", .command): return #selector(NSText.copy(_:))
        case ("x", .command): return #selector(NSText.cut(_:))
        case ("a", .command): return #selector(NSText.selectAll(_:))
        case ("z", .command): return Selector(("undo:"))
        case ("z", [.command, .shift]): return Selector(("redo:"))
        default: return nil
        }
    }

    /// macOS zeichnet Glas in Fenstern, die nicht aktiv sind, absichtlich matt (keine Lichtkante, keine
    /// Lichtbrechung). Die Insel ist nie das aktive Fenster – deshalb meldet sie sich hier als aktiv.
    /// Das ist eine interne AppKit-Abfrage: Fällt sie in einem späteren macOS weg, wird das Glas wieder matt.
    @objc(_hasActiveAppearance) func auroraHasActiveAppearance() -> Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    /// Film-Aufnahme: Das Fenster gibt sich als Retina aus. So zeichnet SwiftUI Schrift und Nordlicht in doppelter Auflösung,
    /// und zusammen mit der doppelten Größe landet jedes dieser Pixel genau auf einem Bildschirmpixel.
    override var backingScaleFactor: CGFloat { FilmState.active ? 2 : super.backingScaleFactor }
}

final class HostView: NSHostingView<IslandView> {
    weak var model: IslandModel?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    /// Ein Klick auf Knöpfe soll das Fenster nicht zum Tastaturfenster machen. SwiftUI meldet hier „ja“, sobald irgendwo
    /// auswählbarer Text steht (der Befehl einer Freigabe) – dann machte schon „Erlauben“ die Insel zum Tastaturfenster,
    /// und sie blieb offen, obwohl die Maus längst weg war. Die Tastatur gibt es nur, wo ein Eingabefeld steht
    /// (Auftrag an Claude, Suche in der Zwischenablage); SwiftUI-Textfelder sind keine eigenen Ansichten, sie fragen hier mit.
    override var needsPanelToBecomeKey: Bool { (model?.wantsKeyboard ?? false) && super.needsPanelToBecomeKey }
    /// Was SwiftUI selbst melden würde (Testtreiber).
    var systemNeedsKey: Bool { super.needsPanelToBecomeKey }

    // Dateien, die auf die Insel gezogen werden, landen in der Ablage.
    private func files(_ sender: NSDraggingInfo) -> [URL] {
        (sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { files(sender).isEmpty ? [] : .copy }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard !files(sender).isEmpty else { return [] }
        if let model {
            // Über welcher Session schwebt die Datei? Die Ziele melden ihre Lage in Koordinaten mit Ursprung oben links.
            var p = convert(sender.draggingLocation, from: nil)
            if !isFlipped { p.y = bounds.height - p.y }
            let hit = model.mode == .drop ? model.dropFrames.first { $0.value.insetBy(dx: -3, dy: -3).contains(p) }?.key
                : model.mode == .expanded && model.tab == .todo ? model.todoFrames.first { $0.value.contains(p) }?.key.uuidString : nil
            model.dropOver(hit)
        }
        return .copy
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { if model?.dropTarget != nil { model?.dropTarget = nil } }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { true }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = files(sender)
        guard !urls.isEmpty, let model else { return false }
        let key = model.dropTarget
        let target = key.flatMap { id in model.dropSessions.first { $0.id == id } }   // nur, was auch angezeigt wird
        model.dropTarget = nil
        if target == nil, model.dropOnTodo(urls, key: key) { return true }
        if let s = target { ToClaude.give(model, files: urls, to: s) } else { model.acceptDrop(urls) }
        return true
    }
}

final class IslandController {
    static let size = CGSize(width: TodoView.width + 40, height: 1400)    // Höhe wird auf den Bildschirm begrenzt; zu knapp schiebt macOS den Inhalt nach oben
    private(set) var model: IslandModel
    let panel = IslandPanel()
    private let flare = FlareWindow()
    private var flares: AnyCancellable?
    private var monitors: [Any] = []
    private var tracker: Timer?
    private var wasInside = false
    private var ticks = 0
    private var peekAnchor: NSPoint?
    private var reach = BubbleReach()
    private var mouseWasDown = false
    private var dragCountAtDown = 0
    private var draggingFiles = false
    /// Testtreiber (`AuroraDrive`): Statt der echten Maus zählt diese Angabe – true = Zeiger liegt auf der Insel (Kopfzeile).
    /// Solange sie gesetzt ist, nimmt die Insel keine echten Klicks an, damit ein Test nichts Ungewolltes trifft.
    var virtualMouse: Bool?
    /// Testtreiber: gerade werden (angeblich) Dateien gezogen.
    var virtualDrag: Bool?

    init(model: IslandModel) {
        self.model = model
        if FilmState.active {
            // Film-Aufnahme: Die Insel wird vergrößert gezeichnet (Standard 2×), damit die Aufnahme auch auf einem
            // Bildschirm ohne Retina scharf genug für Nahaufnahmen ist.
            let k = FilmState.scale
            let film = NSHostingView(rootView: IslandView(model: model)
                .frame(width: Self.size.width, height: 880, alignment: .top)
                .scaleEffect(k, anchor: .top)
                .frame(width: Self.size.width * k, height: 880 * k, alignment: .top))
            film.sizingOptions = []
            panel.contentView = film
        } else {
        let stage = IslandStage(model: model)
        stage.host.registerForDraggedTypes([.fileURL])
        panel.contentView = stage
        }
        model.releaseKeyboard = { [weak self] in self?.releaseKeyboard() }
        model.takeKeyboard = { [weak self] in self?.panel.makeKey() }
        Aurora.live = true
        RingSight.shared.watch(panel)
        let real = model
        Stage.windows.append { [weak self] m in
            guard let self, let stage = self.panel.contentView as? IslandStage else { return }
            self.model = m ?? real
            stage.show(self.model)
        }
        flares = model.$flare.removeDuplicates().sink { [weak self] f in
            guard let self else { return }
            guard let f, self.panel.isOnActiveSpace, let s = self.panel.screen ?? NSScreen.screens.first else { self.flare.clear(); return }
            self.flare.show(f, on: s.frame, middle: self.panel.frame.midX, edge: MainActor.assumeIsolated { .of(self.model) }, late: f.look == .waiting, behind: self.panel)
        }
        reposition()
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.reposition() }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.reposition() }

        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged], handler: { [weak self] _ in
            self?.checkMouse()
        }) { monitors.append(m) }
        // Klicks in der Insel mitschreiben – hilft zu prüfen, ob Knöpfe ankommen.
        if let m = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown], handler: { e in
            log("Klick in Insel bei \(Int(e.locationInWindow.x)),\(Int(e.locationInWindow.y))"); return e
        }) { monitors.append(m) }
        // Globale Maus-Events kommen nicht zuverlässig an – deshalb zusätzlich die Mausposition direkt abfragen.
        // In allen Run-Loop-Modi laufen lassen: Sonst steht die Maus-Prüfung still, solange ein Dialog oder Menü offen ist,
        // und die Insel bleibt aufgeklappt über dem Dialog hängen.
        let t = Timer(timeInterval: 1.0 / 15, repeats: true) { [weak self] _ in self?.checkMouse() }
        RunLoop.main.add(t, forMode: .common)
        tracker = t
        RunLoop.main.add(tracker!, forMode: .common)
        panel.orderFrontRegardless()
    }

    /// Die Insel sitzt auf dem Bildschirm mit der Menüleiste: am Notch, sonst als Pille oben mittig.
    private var notchShift: CGFloat = 0

    /// Höhe des schwarzen Streifens am Notch: bis zur Unterkante der Menüleiste, wenn die knapp darunter endet. Ist sie ausgeblendet, zählt
    /// nur die Aussparung.
    static func stripHeight(notch: CGFloat, menu: CGFloat) -> CGFloat { menu > notch && menu <= notch + 4 ? menu : notch }

    func reposition() {
        // Für die Film-Aufnahme: der Bildschirm mit Notch, auch wenn ein anderer der Hauptbildschirm ist.
        guard let s = (FilmState.active ? NSScreen.screens.first { $0.safeAreaInsets.top > 0 } : nil) ?? NSScreen.screens.first else { return }
        let notchH = s.safeAreaInsets.top
        let menuH = s.frame.maxY - s.visibleFrame.maxY
        model.hasNotch = notchH > 0
        if notchH > 0, let l = s.auxiliaryTopLeftArea, let r = s.auxiliaryTopRightArea {
            model.notchWidth = s.frame.width - l.width - r.width
            // Die Menüleiste ist am MacBook 1 pt höher als die Aussparung (39 statt 38), Fenster beginnen erst darunter. Nur so hoch wie die
            // Aussparung ließ die Insel dort einen Spalt, durch den das Hintergrundbild schien: Die Unterkante wirkte schief.
            model.topInset = Self.stripHeight(notch: notchH, menu: menuH)
            model.notchHeight = notchH; model.notchRoom = min(l.width, r.width)
            // Die Aussparung sitzt nicht immer genau in der Bildschirmmitte (MacBook Pro 14": 1,5 pt nach rechts).
            notchShift = l.width + model.notchWidth / 2 - s.frame.width / 2
        } else {
            model.notchWidth = 0; model.notchHeight = 0; model.notchRoom = 0
            model.topInset = min(max(menuH, 26), 34)
            notchShift = 0
        }
        if FilmState.active {
            // Im Film sitzt die Insel immer an einem Notch – auch wenn dieser Bildschirm keinen hat.
            model.hasNotch = true; model.notchWidth = 185; model.notchHeight = 32; model.topInset = 32
            let k = FilmState.scale, w = Self.size.width * k, fh = 880 * k
            panel.setFrame(NSRect(x: s.frame.midX - w / 2, y: s.frame.maxY - fh, width: w, height: fh), display: true)
            panel.orderFrontRegardless()
            return
        }
        let h = min(Self.size.height, s.frame.height)      // nie höher als der Bildschirm
        // Auf ganze Pixel, nicht auf ganze Punkte: Am MacBook liegt die Mitte der Aussparung auf einem halben Punkt.
        let px = s.backingScaleFactor
        panel.setFrame(NSRect(x: ((s.frame.midX + notchShift - Self.size.width / 2) * px).rounded() / px, y: s.frame.maxY - h,
                              width: Self.size.width, height: h), display: true)
        panel.orderFrontRegardless()
    }

    /// Tastatur wieder an die vorherige App abgeben (Esc in Aufgabe/Notiz).
    private func releaseKeyboard() {
        panel.makeFirstResponder(nil)
        guard panel.isKeyWindow else { return }
        panel.orderOut(nil)
        panel.orderFrontRegardless()
    }

    /// Erkennt, ob gerade Dateien durch die Gegend gezogen werden.
    private func detectFileDrag() -> Bool {
        let down = NSEvent.pressedMouseButtons & 1 == 1
        let board = NSPasteboard(name: .drag)
        if down, !mouseWasDown { dragCountAtDown = board.changeCount; draggingFiles = false }
        if down, !draggingFiles, board.changeCount != dragCountAtDown {
            draggingFiles = board.types?.contains(.fileURL) ?? false
            dragCountAtDown = board.changeCount
        }
        if !down { draggingFiles = false }
        mouseWasDown = down
        return draggingFiles
    }

    /// Einmal beim Start gelesen: Die Umgebung bei jeder Mausbewegung abzufragen kostete mehr als das ganze Nordlicht.
    private static let debug = ProcessInfo.processInfo.environment["AURORA_DEBUG"] != nil

    private func checkMouse() {
        if FilmState.active { return }       // während der Aufnahme steuert das Drehbuch, nicht die Maus
        let p = NSEvent.mouseLocation
        let f = panel.frame
        let visible = panel.isOnActiveSpace      // in Vollbild-Spaces ist die Insel nicht zu sehen
        if model.islandVisible != visible { model.islandVisible = visible }
        let dragging = virtualDrag ?? (visible && detectFileDrag())
        model.setDragging(dragging)

        let margin: CGFloat = dragging ? 36 : (model.mode == .compact ? 0 : 10)
        var size = model.pillSize
        // Zugeklappt zählt die berechnete Pillengröße. Die gemessene kann veraltet sein – etwa solange ein Dialog offen ist
        // und die Insel nicht neu gezeichnet wird; dann klappte sie schon weit vor der Pille auf.
        if model.mode == .compact {
            size = CGSize(width: IslandView.compactWidth(model), height: min(size.height, max(model.topInset, 30)))
        }
        let rect = NSRect(x: f.midX - size.width / 2 - margin, y: f.maxY - size.height - margin,
                          width: size.width + 2 * margin, height: size.height + margin + 4)
        // Wird gerade ein Fenster an den Rand gezogen, bleibt die Insel zu.
        let over = model.hasNotch ? reach.over(p, rect, top: f.maxY, closed: model.mode == .compact, notch: model.notchWidth, strip: model.topInset) : rect.contains(p)
        let inside = virtualMouse ?? (visible && over)

        // Klappt ein Hinweis unter dem ruhenden Zeiger auf, soll das nicht gleich alles öffnen:
        // erst eine echte Mausbewegung zählt als Hover.
        var trigger = inside
        if model.mode == .peek {
            if peekAnchor == nil { peekAnchor = p }
            // Über der Karte selbst klappt nichts auf – dort will man die Knöpfe treffen. Die große Insel
            // öffnet sich aus einem Hinweis heraus nur über die Kopfzeile ganz oben.
            let inHeader = virtualMouse != nil || p.y >= f.maxY - model.topInset
            let moved = virtualMouse != nil || hypot(p.x - peekAnchor!.x, p.y - peekAnchor!.y) > 6
            trigger = inside && inHeader && model.peekAsk == nil && model.peekNotice?.card != IslandModel.payCard && moved
            model.holdPeek(inside && !inHeader)
        } else {
            peekAnchor = nil
        }
        // Offen bleiben, solange getippt wird oder die Ablage auf eine Entscheidung wartet. Nur Tastaturfenster sein reicht
        // nicht (z. B. nach dem Markieren des Befehls): Gezählt wird ein Eingabefeld, in dem gerade geschrieben wird.
        let field = panel.isKeyWindow ? panel.firstResponder as? NSTextView : nil
        // A to-do was entered and the line is empty again: whoever leaves now is done.
        if let field, field.isEditable, model.todoAdded, !inside {
            if field.string.isEmpty { releaseKeyboard() }
        }
        let typing = panel.isKeyWindow && ((panel.firstResponder as? NSTextView)?.isEditable ?? false)
        let hold = visible && (typing || model.pinned)

        ticks += 1
        if Self.debug, ticks % 15 == 0 {
            log("debug maus \(p) rect \(rect) pill \(size) mode \(model.mode) drag \(dragging) key \(panel.isKeyWindow)")
        }
        let clickable = inside || hold
        if clickable != wasInside {
            wasInside = clickable
            panel.ignoresMouseEvents = !clickable || virtualMouse != nil
            log("Maus \(clickable ? "über" : "verlässt") Insel, Größe \(Int(size.width))×\(Int(size.height))")
        }
        if !dragging { model.setHover(trigger || hold) }
    }

    /// Frischer Maus-Takt außerhalb des Timers (Testtreiber nach dem Setzen der virtuellen Maus).
    func tick() { checkMouse() }
}

/// Where the pointer counts as being on the island that hangs on the notch as a bubble. Beside its neck lies the menu bar: it stays free, also
/// for clicks. Only if the island opened under the pointer while text stood beside the notch (`NotchWings`), that place counts until the
/// pointer has left it. Otherwise the island closed at once, the text came back under the pointer, and it opened and closed again and again.
struct BubbleReach {
    private var wings: NSRect?

    /// `rect`: the island with its margin, `top`: upper edge of the screen.
    mutating func over(_ p: NSPoint, _ rect: NSRect, top: CGFloat, closed: Bool, notch: CGFloat, strip: CGFloat) -> Bool {
        let head = strip + IslandShape.gap
        if closed {
            let on = rect.contains(p)
            // Down to the body, so that nothing lies in between on the way there.
            wings = on && rect.width > notch + 1 ? NSRect(x: rect.minX, y: top - head, width: rect.width, height: head + 4) : nil
            return on
        }
        if let w = wings, !w.contains(p) { wings = nil }
        let neck = NSRect(x: rect.midX - notch / 2, y: top - head - 8, width: notch, height: head + 12)
        return wings != nil || neck.contains(p) || rect.contains(p) && p.y < top - head + 3
    }

    static func selfTest() -> [String] {
        var out: [String] = [], r = BubbleReach()
        func check(_ ok: Bool, _ what: String) { if !ok { out.append("Maus am Notch: \(what)") } }
        let top: CGFloat = 982, small = NSRect(x: 473, y: top - 33, width: 565, height: 37), open = NSRect(x: 366, y: top - 596, width: 780, height: 600), hidden = NSRect(x: 663, y: top - 32, width: 185, height: 36)
        func at(_ x: CGFloat, _ down: CGFloat, _ closed: Bool, _ rect: NSRect? = nil) -> Bool {
            r.over(NSPoint(x: x, y: top - down), rect ?? (closed ? small : open), top: top, closed: closed, notch: 185, strip: 33)
        }
        check(at(520, 10, true), "Text neben dem Notch öffnet nicht")
        check((0..<20).allSatisfy { _ in at(520, 10, false) }, "Insel geht unter dem ruhenden Zeiger wieder zu")
        check((0...80).allSatisfy { at(520, 10 + CGFloat($0), false) }, "Lücke auf dem Weg vom Text in die Insel")
        check(!at(520, 10, false), "Menüleiste bleibt nach dem Verlassen belegt")
        check(at(520, 10, true) && !at(300, 10, false) && !at(520, 10, false), "Menüleiste bleibt nach dem Wegfahren belegt")
        check(at(700, 10, true, hidden) && at(700, 20, false) && !at(520, 10, false), "ohne Text belegt die offene Insel die Menüleiste")
        return out
    }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let meetMenu = NSMenu()
    private let payItem = NSMenuItem(title: "", action: #selector(showPayments), keyEquivalent: "")
    private lazy var settings = SettingsWindow(model: model)
    private lazy var onboarding = OnboardingWindow(model: model)

    @objc private func openSettings() { settings.show() }
    @objc private func showPayments() { model.showPayments() }

    var model: IslandModel!
    var controller: IslandController?
    var sources: [Any] = []
    var statusItem: NSStatusItem?
    private var statusTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = CommandLine.arguments
        // Probe ohne Insel: `Notchrora --transcribe <Tondatei> [Sprache]` schreibt den Text auf die Konsole.
        if let i = args.firstIndex(of: "--transcribe"), args.count > i + 1 {
            let file = URL(fileURLWithPath: args[i + 1]), language = args.count > i + 2 ? args[i + 2] : Lang.speech
            Task {
                if #available(macOS 26.0, *) {
                    do { print(try await Transcriber.transcribe(file, language: language) { print("…", $0) }) }
                    catch { print("FEHLER:", error) }
                }
                exit(0)
            }
            return
        }
        if let i = args.firstIndex(of: "--layout-report") {
            LayoutCheck.report(args.count > i + 1 ? args[i + 1].components(separatedBy: ",") : LayoutCheck.modes)
            exit(0)
        }
        if args.contains("--dock-report") { DockCheck.report(); exit(0) }
        if args.contains("--dock-icon") { DockProbe.icon() }
        if let i = args.firstIndex(of: "--lip-run"), args.count > i + 1 {
            let dir = URL(fileURLWithPath: args[i + 1])
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let r = LipRun(dir: dir); sources = [r]; r.run()
            return
        }
        if let i = args.firstIndex(of: "--lip-load") {
            let r = LipRun(dir: nil); sources = [r]; r.load(args.count > i + 1 ? Double(args[i + 1]) ?? 20 : 20)
            return
        }
        if let i = args.firstIndex(of: "--ring-load"), args.count > i + 1 {
            let r = RingLoad(mode: args[i + 1]); sources = [r]; r.run(args.count > i + 2 ? Double(args[i + 2]) ?? 10 : 10)
            return
        }
        if let i = args.firstIndex(of: "--ring-film"), args.count > i + 3 {
            let dir = URL(fileURLWithPath: args[i + 2]), r = args.dropFirst(i + 4).compactMap(Double.init)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let f = RingFilm(mode: args[i + 1], dir: dir, crop: r.count == 4 ? CGRect(x: r[0], y: r[1], width: r[2], height: r[3]) : nil)
            sources = [f]; f.run(Double(args[i + 3]) ?? 5)
            return
        }
        if let i = args.firstIndex(of: "--dock-probe") { DockProbe.run(args.count > i + 1 ? Int(args[i + 1]) ?? 5 : 5) }
        if let i = args.firstIndex(of: "--peek-film"), args.count > i + 1 { IslandFlow.peekFilm(URL(fileURLWithPath: args[i + 1])); exit(0) }
        if let i = args.firstIndex(of: "--ring-compare"), args.count > i + 1 {
            let dir = URL(fileURLWithPath: args[i + 1], isDirectory: true)
            AuroraView.compare(dir); GlowLayerView.compare(dir); FlareLayerView.film(dir); exit(0)
        }
        if args.contains("--selftest") {
            SelfTestLimit.start()
            // AURORA_TEST=todo: only what belongs to the to-dos, in a few seconds.
            // AURORA_TEST=sources: notices, calendar, usage, weather and so on, with made-up data.
            let only = ProcessInfo.processInfo.environment["AURORA_TEST"]
            let problems = only == "todo" ? TodoBoard.selfTest() + LayoutCheck.todoTest() : only == "sources" ? SourceCheck.selfTest() : Lang.selfTest() + TestDefaults.selfTest() + IslandFlow.selfTest() + BubbleReach.selfTest() + Risk.selfTest() + ClaudeHooks.selfTest() + Agent.selfTest() + Leave.selfTest() + Corner.selfTest() + DockSpot.selfTest() + LipSpot.selfTest() + LipContrast.selfTest() + ResumePlan.selfTest() + UsageText.selfTest() + DockShelfLayout.selfTest() + DockEvent.selfTest() + SpotifyConnect.selfTest() + NowPlayingSource.selfTest() + Sonos.selfTest() + RoomVolume.selfTest() + KnobTrack.selfTest() + LayoutCheck.selfTest() + IslandStage.selfTest() + DockCheck.selfTest() + AuroraView.selfTest() + HookScripts.selfTest() + LogFile.selfTest() + Guard.selfTest() + SetupGap.selfTest() + Payment.selfTest() + TodoBoard.selfTest() + SourceCheck.selfTest()
            print(problems.isEmpty ? "Selbsttest: Insel-Abläufe, Risiko-Regeln, Hooks aller Coding-KIs, Losgehen und Dock-Musik in Ordnung" : problems.joined(separator: "\n"))
            exit(problems.isEmpty ? 0 : 1)
        }
        // Für die Installation durch Claude: Hooks eintragen und wieder entfernen.
        // `--connect-claude`, `--disconnect-claude`, ebenso mit codex, copilot, grok und antigravity; mehrere auf einmal gehen auch.
        let on = Agent.allCases.filter { args.contains("--connect-\($0.rawValue)") }
        let off = Agent.allCases.filter { args.contains("--disconnect-\($0.rawValue)") }
        if !on.isEmpty || !off.isEmpty {
            var failed = false
            func run(_ work: () throws -> Void) { do { try work() } catch { print(L("ERROR: \(error.localizedDescription)")); failed = true } }
            for a in on { run { try ClaudeHooks.install(a); print(L("\(a.title) connected: hooks are in ~/\(a.settingsPath)")) } }
            for a in off { run { try ClaudeHooks.remove(a); print(L("Notchrora’s hooks have been removed from ~/\(a.settingsPath)")) } }
            exit(failed ? 1 : 0)
        }
        // Film-Aufnahme: spielt eine Vorführung am Notch ab und schneidet dabei nur das eigene Insel-Fenster mit.
        if let i = args.firstIndex(of: "--film"), args.count > i + 1 {
            FilmState.active = true
            let (m, _) = Demo.build(mode: "week", notch: true)
            let fleet = Demo.build(mode: "multi", notch: true).0.sessions
            m.mode = .compact; m.tab = .home; m.showWeek = false; m.sessions = []; m.notices = []; m.unread = 0
            m.palette = .amber; Theme.palette = .amber; m.glass = .liquid
            model = m
            controller = IslandController(model: m)
            if #available(macOS 15.0, *) {
                let film = Film(model: m, panel: controller!.panel, dir: URL(fileURLWithPath: args[i + 1]), fleet: fleet)
                sources = [film]
                film.start()
            }
            return
        }
        if let i = args.firstIndex(of: "--snapshot-settings"), args.count > i + 2 {
            Demo.snapshotSettings(to: args[i + 1], tab: Int(args[i + 2]) ?? 0)
            NSApp.terminate(nil)
            return
        }
        if let i = args.firstIndex(of: "--snapshot-setup"), args.count > i + 2 {
            Demo.snapshotSetup(to: args[i + 1], step: Int(args[i + 2]) ?? 0)
            NSApp.terminate(nil)
            return
        }
        if let i = args.firstIndex(of: "--snapshot"), args.count > i + 2 {
            Demo.snapshot(to: args[i + 1], mode: args[i + 2], notch: args.contains("--notch"))
            NSApp.terminate(nil)
            return
        }

        // Ab hier wird es echt: Skripte, Ereignisse, Einstellungen, Assistent.
        if let why = Guard.refusal(bundle: Bundle.main.bundlePath, arguments: args) {
            FileHandle.standardError.write(Data((why + "\n").utf8)); exit(2)
        }
        model = IslandModel()
        controller = IslandController(model: model)
        let cal = CalendarSource(model: model), claude = ClaudeSource(model: model)
        let notes = NotificationSource(model: model), music = MusicSource(model: model)
        model.toggleCalendar = { [weak cal] id in cal?.toggleCalendar(id) }
        model.requestCalendar = { [weak cal] in cal?.request() }
        model.setCalendarRole = { [weak cal] id, role in cal?.setRole(id, role) }
        model.openSetup = { [weak self] in self?.onboarding.show() }
        let usage = UsageSource(model: model)
        cal.start(); claude.start(); notes.start(); music.start(); usage.start()
        let keys = Hotkeys(model: model)
        keys.start()
        let macVolume = MacVolume(model: model)
        macVolume.start()
        let roomVolume = RoomVolumeSource(model: model)
        roomVolume.start()
        var recorder: Any = 0
        if #available(macOS 15.0, *) {
            let r = CallRecorder(model: model)
            r.start()
            recorder = r
        }
        let scribe = TranscriptBridge(model: model)
        scribe.start()
        let stats = ClaudeStats(model: model)
        stats.start()
        let clipboard = ClipboardSource(model: model)
        clipboard.start()
        let weather = WeatherSource(model: model)
        weather.start()
        model.askWeatherCity = { [weak self] in self?.openSettings() }
        model.openSettings = { [weak self] in self?.openSettings() }
        SpotifyConnect.shared.model = model
        model.sonosActive = nil   // von früheren Fassungen gemerkter Sonos-Raum: Es gilt nur noch Spotify
        model.spotifyConnected = SpotifyConnect.shared.likelyConnected   // ohne Schlüsselbund, damit der Start nicht wartet
        // Gleich die Sonos-Räume suchen, damit die Tasten einen spielenden Raum steuern können.
        if model.sonosActive != nil || model.spotifyConnected { Task { await SpotifyConnect.shared.refreshRooms() } }
        model.showFolders = { [weak self] in self?.showFolders() }
        let meeting = MeetingDetector()
        meeting.calendarHint = { [weak self] in
            guard let self else { return false }
            let now = Date()
            return self.model.events.contains { $0.joinURL != nil && $0.start <= now && $0.end > now }
        }
        meeting.onChange = { [weak self] call, share in
            guard let self else { return }
            if call != self.model.inCall || share != self.model.sharing {
                log("Besprechungsmodus: Call \(call ? "ja" : "nein"), Bildschirmfreigabe \(share ? "erkannt" : "nein")")
            }
            self.model.inCall = call
            self.model.sharing = share
        }
        meeting.start()
        let dockMusic = DockMusicWindow(model: model)
        dockMusic.start()
        let dockUsage = DockUsageWindow(model: model)
        dockUsage.start()
        let dockEvent = DockEventWindow(model: model)
        dockEvent.start()
        let corners = CornerWindows(model: model)
        corners.start()
        let dockShelf = DockShelfWindow(model: model)
        dockShelf.start()
        let away = AwayWatcher(model: model)
        away.start()
        model.showAway = { [weak away] since in away?.show(since: since) }
        let leave = LeaveWatcher(model: model)
        leave.start()
        let payments = PaymentWatcher(model: model)
        payments.start()
        sources = [cal, claude, notes, music, usage, keys, meeting, macVolume, roomVolume, weather, clipboard, recorder, stats, scribe, away, leave, payments, dockMusic, dockUsage, dockEvent, corners, dockShelf]
        Driver.shared = Driver(model: model, controller: controller!)
        setupMenu()
        log("Notchrora gestartet")
        // Stand der Einrichtung als Textdatei – so kann auch Claude nachsehen, was noch fehlt.
        let statusFile = ClaudeSource.base.appendingPathComponent("einrichtung.txt")
        var lastReport = ""
        let setup = SetupWatcher(model: model)
        let writeStatus = { [weak self] in
            guard let self else { return }
            cal.check()
            let status = SetupStatus.read(model: self.model)
            setup.tick(status)
            let r = status.report
            if r != lastReport { lastReport = r; try? (r + "\n").write(to: statusFile, atomically: true, encoding: .utf8) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { writeStatus() }
        statusTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in writeStatus() }
        // Erster Start: durch die Einrichtung führen.
        if !OnboardingWindow.done || args.contains("--setup") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.onboarding.show() }
        }
    }

    private func setupMenu() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = AuroraSymbol.menuBar()
        let menu = NSMenu()
        menu.delegate = self
        payItem.target = self
        menu.addItem(payItem)
        // Das Menü bleibt kurz: Alles Einstellbare steht im Einstellungsfenster. Nur der Besprechungsmodus
        // ist hier direkt erreichbar, weil man ihn mitten im Call schnell braucht.
        menu.addItem(withTitle: L("Settings …"), action: #selector(openSettings), keyEquivalent: ",").target = self
        let meet = NSMenuItem(title: L("Meeting mode"), action: nil, keyEquivalent: "")
        meetMenu.delegate = self
        meet.submenu = meetMenu
        menu.addItem(meet)
        menu.addItem(.separator())
        menu.addItem(withTitle: L("Quit Notchrora"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu
        statusItem = item
    }

    // MARK: Wetter-Ort und Schnellzugriff auf Ordner

    /// Vor einem Dialog klappt die Insel zu; der Dialog liegt außerdem über ihr.
    private func makeRoom(for window: NSWindow) {
        if model.pinnedOpen { model.togglePinned() }
        withAnimation(Motion.size(IslandModel.spring)) { if model.mode == .expanded { model.mode = .compact } }
        window.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 4)
    }

    private var folders: [String] {
        get { UserDefaults.standard.stringArray(forKey: "quickFolders") ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: "quickFolders") }
    }

    /// Kleines Menü am Ordner-Symbol: festgelegte Ordner öffnen, hinzufügen, entfernen.
    private func showFolders() {
        let menu = NSMenu()
        for path in folders {
            let i = menu.addItem(withTitle: FileManager.default.displayName(atPath: path), action: #selector(openFolder(_:)), keyEquivalent: "")
            i.target = self; i.representedObject = path
            i.image = NSWorkspace.shared.icon(forFile: path); i.image?.size = NSSize(width: 16, height: 16)
        }
        if !folders.isEmpty { menu.addItem(.separator()) }
        menu.addItem(withTitle: L("Add folder …"), action: #selector(addFolder), keyEquivalent: "").target = self
        if !folders.isEmpty {
            let remove = NSMenuItem(title: L("Remove folder"), action: nil, keyEquivalent: "")
            let sub = NSMenu()
            for path in folders {
                let i = sub.addItem(withTitle: FileManager.default.displayName(atPath: path), action: #selector(removeFolder(_:)), keyEquivalent: "")
                i.target = self; i.representedObject = path
            }
            remove.submenu = sub
            menu.addItem(remove)
        }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    @objc private func openFolder(_ sender: NSMenuItem) {
        if let path = sender.representedObject as? String { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
    }

    @objc private func addFolder() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = true
        panel.prompt = L("Add")
        panel.message = L("Choose folders for quick access in Notchrora.")
        makeRoom(for: panel)
        // Nicht blockierend öffnen: So läuft Notchrora währenddessen normal weiter.
        panel.begin { [weak self] answer in
            guard let self, answer == .OK else { return }
            var list = self.folders
            for u in panel.urls where !list.contains(u.path) { list.append(u.path) }
            self.folders = list
        }
        panel.makeKeyAndOrderFront(nil)
    }

    @objc private func removeFolder(_ sender: NSMenuItem) {
        if let path = sender.representedObject as? String { folders.removeAll { $0 == path } }
    }

    @objc private func setMeeting(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let m = IslandModel.Meeting(rawValue: raw) else { return }
        model.meetingSetting = m
        sender.menu?.items.forEach { $0.state = ($0.representedObject as? String) == raw ? .on : .off }
        log("Besprechungsmodus eingestellt: \(raw)")
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === statusItem?.menu {
            // Ohne Ziel graut macOS den Eintrag aus: Im Call und beim Teilen bleibt der Code zu.
            payItem.isHidden = model.payments.isEmpty
            payItem.title = model.payments.count == 1 ? L("Show payment") : L("Show \(count: model.payments.count) payments")
            payItem.target = model.discreet ? nil : self
            payItem.action = model.discreet ? nil : #selector(showPayments)
            return
        }
        if menu === meetMenu {
            // Jedes Mal neu aufbauen: Der Modus lässt sich auch im Einstellungsfenster umstellen.
            menu.removeAllItems()
            for (mode, title) in [(IslandModel.Meeting.auto, L("Automatic (no contents during calls, silent while sharing)")),
                                  (.on, L("Turn on now (silent until I turn it off)")), (.off, L("Off"))] {
                let i = menu.addItem(withTitle: title, action: #selector(setMeeting(_:)), keyEquivalent: "")
                i.target = self; i.representedObject = mode.rawValue; i.state = model.meetingSetting == mode ? .on : .off
            }
            return
        }
    }

}

// MARK: - Beispielbild (zum Prüfen des Layouts ohne Bildschirmaufnahme)

enum Demo {
    /// Hintergrund der Dock-Probebilder: Verlauf wie ein Schreibtisch, mit `AURORA_BG=key` magenta zum Ausmessen.
    @MainActor static var dockBackdrop: AnyView {
        ProcessInfo.processInfo.environment["AURORA_BG"] == "key" ? AnyView(Color(red: 1, green: 0, blue: 1))
            : AnyView(LinearGradient(colors: [Color(red: 0.55, green: 0.62, blue: 0.78), Color(red: 0.80, green: 0.62, blue: 0.55)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
    }
    /// Höhe des Dock-Glases auf dem Arbeitsbildschirm (Symbolliste laut Bedienungshilfen 70 pt), änderbar mit `AURORA_DOCK_H`.
    static var dockHeight: CGFloat { ProcessInfo.processInfo.environment["AURORA_DOCK_H"].flatMap { Double($0) }.map { CGFloat($0) } ?? 70 }
    /// Dunkel, mit `AURORA_LIGHT=1` hell.
    static var dockScheme: ColorScheme { ProcessInfo.processInfo.environment["AURORA_LIGHT"] == "1" ? .light : .dark }
    static var dockScale: CGFloat { ProcessInfo.processInfo.environment["AURORA_SCALE"].flatMap { Double($0) }.map { CGFloat($0) } ?? 2 }
    @MainActor static func snapshot(to path: String, mode: String, notch: Bool) {
        let (m, tall) = build(mode: mode, notch: notch)
        if mode == "dock-shelf" || mode == "dock-shelf-leer" {
            if mode == "dock-shelf" { m.shelf = ["/Applications/Safari.app", "/System/Library/Desktop Pictures/Solid Colors/Teal.png", "/etc/hosts",
                       "/Library/Fonts/Arial Unicode.ttf", "/System/Applications/Calendar.app", "/System/Applications/Notes.app",
                       "/System/Applications/Maps.app"].map { ShelfItem(url: URL(fileURLWithPath: $0), added: Date()) } } else { m.shelf = [] }
            let r = ImageRenderer(content: DockShelfView(model: m).frame(width: DockShelfLayout.width(count: m.shelf.count, height: Demo.dockHeight), height: Demo.dockHeight).padding(24)
                .background(dockBackdrop).environment(\.colorScheme, dockScheme))
            r.scale = dockScale
            if let img = r.nsImage, let tiff = img.tiffRepresentation,
               let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: path))
            }
            return
        }
        // Lower corners: corner-usage, corner-usage-login, corner-event, corner-event-leave.
        if mode.hasPrefix("corner-") {
            if mode == "corner-usage-login" { m.limits = []; m.usageHint = "Nutzung: Claude Code im Terminal neu anmelden (claude, dann /login)." }
            if mode == "corner-event-leave" { m.leave = LeaveCard.demo(now: Date(), minutesToLeave: 5); m.events = [m.leave!.event] }
            let left = mode.hasPrefix("corner-event"), w = left ? Corner.event(m.events, now: m.now).map { Corner.eventWidth(m, $0) } ?? 0 : UsagePlan(m).login ? Corner.loginWidth : Corner.usageWidth
            let r = ImageRenderer(content: CornerView(model: m, left: left).frame(width: w + Corner.ear, height: Corner.height + Corner.ear)
                .frame(width: 300, height: 90, alignment: left ? .bottomLeading : .bottomTrailing).background(dockBackdrop))
            r.scale = dockScale
            if let img = r.nsImage, let tiff = img.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) { try? png.write(to: URL(fileURLWithPath: path)) }
            return
        }
        let narrow = mode.hasSuffix("-narrow")
        let base = narrow ? String(mode.dropLast(7)) : mode
        if base == "dock-event" || base == "dock-event-leave" || base == "dock-event-ooo" || base == "dock-event-ooo-laeuft" {
            if base.hasPrefix("dock-event-ooo") {
                let start = Calendar.current.date(byAdding: .day, value: base.hasSuffix("laeuft") ? -1 : 1, to: Calendar.current.startOfDay(for: Date()))!
                m.events = [CalEvent(id: "ooo", title: "OOO", start: start, end: Calendar.current.date(byAdding: .day, value: 14, to: start)!,
                                     color: Theme.accent, joinURL: nil)]
            }
            if base == "dock-event-leave" { m.leave = LeaveCard.demo(now: Date(), minutesToLeave: 5); m.events = [m.leave!.event] }
            let r = ImageRenderer(content: DockEventView(model: m, narrow: narrow).frame(width: narrow ? DockSpot.narrowWidth : DockSpot.width, height: Demo.dockHeight).padding(24)
                .background(dockBackdrop).environment(\.colorScheme, dockScheme))
            r.scale = dockScale
            if let img = r.nsImage, let tiff = img.tiffRepresentation,
               let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: path))
            }
            return
        }
        if base == "dock-usage" || base == "dock-usage-login" {
            if base == "dock-usage-login" { m.limits = []; m.usageHint = Lang.sample("Nutzung: Claude Code im Terminal neu anmelden (claude, dann /login).", "Usage: sign in to Claude Code again in the terminal (claude, then /login).") }
            let r = ImageRenderer(content: DockUsageView(model: m).frame(width: UsagePlan(m).width(height: Demo.dockHeight, room: narrow ? 0 : .infinity), height: Demo.dockHeight).padding(24)
                .background(dockBackdrop).environment(\.colorScheme, dockScheme))
            r.scale = dockScale
            if let img = r.nsImage, let tiff = img.tiffRepresentation,
               let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: path))
            }
            return
        }
        // Nordlicht: alle Zustände nebeneinander
        if base == "ring-sheet" {
            let r = ImageRenderer(content: AuroraSymbol.Sheet().environment(\.colorScheme, .dark))
            r.scale = 2
            if let img = r.nsImage, let tiff = img.tiffRepresentation,
               let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: path))
            }
            return
        }
        // Bewegung der Musik-Lippe als Einzelbilder (30 je Sekunde) in den Ordner `path`: aufklappen, kurz offen, zuklappen.
        // Gerechnet mit derselben Feder wie in der App (`IslandModel.spring`) und denselben Einblend-Zeiten.
        if base == "dock-music-lippe-film" {
            m.track?.artwork = NSWorkspace.shared.icon(forFile: "/Applications/Spotify.app")
            m.track?.isPlaying = true; m.track?.position = 92; m.track?.duration = 250; m.track?.positionAt = Date()
            m.room.demo(.init(level: 0.35, muted: false))
            try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
            func ease(_ x: Double) -> Double { let c = min(max(x, 0), 1); return 1 - (1 - c) * (1 - c) }
            var n = 0
            func shot(open: Bool, t: Double) {
                let x = min(t / LipSpot.motionDuration, 1), io = x < 0.5 ? 2 * x * x : 1 - pow(-2 * x + 2, 2) / 2   // easeInOut
                let p = open ? io : 1 - io
                let menu = open ? ease((t - 0.16) / 0.22) : 1 - min(t / 0.09, 1)
                let glyph = open ? 1 - min(t / 0.06, 1) : ease((t - 0.2) / 0.15)
                let v = ZStack(alignment: .trailing) {
                    LinearGradient(colors: [Color(red: 0.36, green: 0.42, blue: 0.58), Color(red: 0.62, green: 0.48, blue: 0.46)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    MusicLipShape(model: m, progress: p, menuOpacity: menu, glyphOpacity: glyph)
                }.frame(width: 380, height: 240).clipped()
                let r = ImageRenderer(content: v.environment(\.colorScheme, .dark)); r.scale = 1
                if let img = r.nsImage, let tiff = img.tiffRepresentation,
                   let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                    try? png.write(to: URL(fileURLWithPath: path).appendingPathComponent(String(format: "%03d.png", n)))
                }
                n += 1
            }
            for _ in 0..<9 { shot(open: false, t: 1) }
            for i in 0..<21 { shot(open: true, t: Double(i) / 30) }
            for _ in 0..<15 { shot(open: true, t: 1) }
            for i in 0..<18 { shot(open: false, t: Double(i) / 30) }
            for _ in 0..<9 { shot(open: false, t: 1) }
            return
        }
        // Musik-Lippe am rechten Rand: Ausschnitt eines Schreibtischs, rechts der Bildschirmrand.
        // dock-music-lippe-zu (Musik läuft), -leer (keine Musik), -auf (Menü offen), -auf-leer; dock-music = nur das Menü.
        if base == "dock-music" || base.hasPrefix("dock-music-lippe") {
            let state = base.hasPrefix("dock-music-lippe-") ? String(base.dropFirst("dock-music-lippe-".count)) : "auf"
            Self.music(m)
            if state.hasSuffix("leer") { m.track = nil } else {
                let env = ProcessInfo.processInfo.environment     // AURORA_PROGRESS=0…100, AURORA_PAUSED=1
                m.track?.isPlaying = env["AURORA_PAUSED"] != "1"; m.track?.duration = 250; m.track?.positionAt = Date()
                m.track?.position = env["AURORA_PROGRESS"].flatMap { Double($0) }.map { $0 * 2.5 } ?? 92
            }
            // Regler: AURORA_VOLUME=35 (Vorgabe), 0…100, „–“ = kein Wert.
            let vol = ProcessInfo.processInfo.environment["AURORA_VOLUME"] ?? "35"
            m.room.demo(Double(vol).map { .init(level: $0 / 100, muted: false) })
            let opened = state.hasPrefix("auf")
            let piece = MusicLipShape(model: m, progress: opened ? 1 : 0, menuOpacity: opened ? 1 : 0, glyphOpacity: opened ? 0 : 1)
            let scene = base == "dock-music" ? AnyView(piece.padding(24).background(Color(red: 0.36, green: 0.42, blue: 0.58)))
                : AnyView(ZStack(alignment: .trailing) {
                    LinearGradient(colors: [Color(red: 0.36, green: 0.42, blue: 0.58), Color(red: 0.62, green: 0.48, blue: 0.46)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.10))
                        .frame(width: 200, height: 170).offset(x: -110, y: 10)
                    piece
                }.frame(width: 380, height: 240).clipped())
            // Zum Ausmessen: AURORA_BG=key → nur das Menü-Fenster auf Magenta, AURORA_SCALE=1 → 1 Pixel = 1 pt.
            let env = ProcessInfo.processInfo.environment
            let measured = env["AURORA_BG"] == "key" ? AnyView(piece.background(Color(red: 1, green: 0, blue: 1))) : scene
            let r = ImageRenderer(content: measured.environment(\.colorScheme, env["AURORA_LIGHT"] == "1" ? .light : .dark))
            r.scale = env["AURORA_SCALE"].flatMap { Double($0) }.map { CGFloat($0) } ?? 2
            if let img = r.nsImage, let tiff = img.tiffRepresentation,
               let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: path))
            }
            return
        }
        render(m, tall: tall, to: path)
    }

    /// Beispielmusik für Lippe und Musik-Kachel: Cover, Stelle im Titel, Raum und Lautstärke (Probebilder, Testbühne).
    @MainActor static func music(_ m: IslandModel) {
        m.track?.artwork = NSWorkspace.shared.icon(forFile: "/Applications/Spotify.app")
        m.track?.duration = 250; m.track?.position = 92; m.track?.positionAt = Date()
        m.spotifyDevices = [SpotifyDevice(id: "probe", name: Lang.sample("Wohnzimmer + Küche", "Living room + kitchen"), type: "Speaker", active: true)]
        m.room.target = { [weak m] in m?.spotifyDevices.first.map { .spotify($0) } ?? .lost }
        m.room.demo(.init(level: 0.35, muted: false))
    }

    /// Ein Modell mit Beispieldaten für den genannten Zustand (Probebilder, Vorführung).
    @MainActor static func build(mode: String, notch: Bool) -> (IslandModel, Bool) {
        let m = IslandModel(persist: false)
        StagedMascot.instant = true
        m.glass = .liquid
        let now = Date()
        if CommandLine.arguments.contains("--amber") { Theme.palette = .amber }
        if let i = CommandLine.arguments.firstIndex(of: "--palette"), i + 1 < CommandLine.arguments.count,
           let p = Palette(rawValue: CommandLine.arguments[i + 1]) { Theme.palette = p }
        m.hasNotch = notch; m.notchWidth = notch ? 185 : 0; m.notchHeight = notch ? 32 : 0; m.notchRoom = notch ? 663 : 0; m.topInset = notch ? 32 : 28
        let env = ProcessInfo.processInfo.environment
        m.musicFrom = ProcessInfo.processInfo.environment["AURORA_MUSIC"] == "system" ? .system : .spotify
        // AURORA_TOP=30: Höhe der Kopfzeile wie die Menüleiste des echten Bildschirms.
        if let t = ProcessInfo.processInfo.environment["AURORA_TOP"].flatMap({ Double($0) }) { m.topInset = CGFloat(t) }
        func ev(_ id: String, _ title: String, _ from: Double, _ mins: Double, join: Bool = false) -> CalEvent {
            CalEvent(id: id, title: title, start: now.addingTimeInterval(from * 60), end: now.addingTimeInterval((from + mins) * 60),
                     color: .blue, joinURL: join ? URL(string: "https://zoom.us/j/1") : nil,
                     role: ["3", "p"].contains(id) ? .personal : .work)
        }
        m.events = [ev("0", Lang.sample("Wochenstart Team", "Team weekly kickoff"), -190, 30), ev("p", Lang.sample("Angebot durchgehen", "Go through proposal"), -95, 45),
                    ev("1", Lang.sample("Jour fixe", "Catch-up"), 12, 60, join: true), ev("2", Lang.sample("Abstimmung Kampagnenplanung", "Campaign planning sync"), 95, 30),
                    ev("3", Lang.sample("Call Agentur", "Agency call"), 150, 30), ev("4", Lang.sample("Review Entwurf", "Draft review"), 200, 45)]
        m.track = Track(title: "Weightless", artist: "Marconi Union", isPlaying: true)
        var a = ClaudeSession(id: "a", project: "Notchrora", status: .working, message: "", updated: now.addingTimeInterval(-20))
        a.detail = Lang.sample("Baut Notchrora und installiert die neue Version", "Building Notchrora and installing the new version"); a.model = "Fable 5.2"; a.planDone = 2; a.planTotal = 5
        a.planStep = Lang.sample("Arbeitsplatz bauen", "Build workspace"); a.contextPercent = 41; a.startedAt = now.addingTimeInterval(-247)
        var b = ClaudeSession(id: "b", project: "Video", status: .done, message: "", updated: now.addingTimeInterval(-600))
        b.model = "Opus 5.5"
        b.summary = Lang.sample("Der Schnitt steht: Intro gekürzt, Untertitel eingebrannt, Export als 9:16 liegt im Ordner.", "The cut is done: intro shortened, subtitles burned in, 9:16 export is in the folder.")
        b.tookSeconds = 20; b.doneAt = now.addingTimeInterval(-30)
        m.sessions = [a, b]
        // AURORA_USAGE="40,97" setzt die Werte für Probebilder der Farbstufen.
        let usage = (ProcessInfo.processInfo.environment["AURORA_USAGE"] ?? "83,18").split(separator: ",").compactMap { Double($0) }
        m.limits = [
            UsageLimit(label: "5 Stunden", percent: usage.first ?? 83, resets: now.addingTimeInterval((Double(ProcessInfo.processInfo.environment["AURORA_USAGE_RESET_H"] ?? "") ?? 2.4) * 3600)),
            UsageLimit(label: "Woche", percent: usage.count > 1 ? usage[1] : 18, resets: now.addingTimeInterval(4.2 * 86400)),
            UsageLimit(label: "Woche (nur Fable)", percent: usage.count > 2 ? usage[2] : 14, resets: now.addingTimeInterval(4.2 * 86400)),
        ]
        // AURORA_USAGE_RESET_AT=3:00,11:00,11:00: alle drei Fenster werden morgen zu diesen Zeiten frei (die breitesten Zeilen).
        if let at = ProcessInfo.processInfo.environment["AURORA_USAGE_RESET_AT"] {
            let morgen = Calendar.current.date(byAdding: .day, value: 1, to: now)!
            for (i, t) in at.split(separator: ",").enumerated() where i < m.limits.count {
                let hm = t.split(separator: ":").compactMap { Int($0) }
                guard hm.count == 2 else { continue }
                m.limits[i].resets = Calendar.current.date(bySettingHour: hm[0], minute: hm[1], second: 0, of: morgen)
            }
        }
        // AURORA_USAGE_MISSING=5 Stunden: dieses Fenster fehlt (gerade abgelaufen).
        if let gone = ProcessInfo.processInfo.environment["AURORA_USAGE_MISSING"] { m.limits.removeAll { $0.label == gone } }
        m.notices = [
            Notice(kind: .system, appID: "com.tdesktop.Telegram", appName: "Telegram", title: "Anna", body: Lang.sample("Kannst du heute Abend noch Brot mitbringen?", "Could you pick up some bread tonight?"), date: now.addingTimeInterval(-120)),
            Notice(kind: .system, appID: "com.apple.mail", appName: "Mail", title: Lang.sample("Angebot Q1", "Proposal Q1"), body: Lang.sample("Anbei die überarbeitete Fassung – bitte bis Mittwoch freigeben.", "Here is the revised version. Please approve it by Wednesday."), date: now.addingTimeInterval(-2400), card: "mail"),
        ]
        m.weather = Weather(city: "Hamburg", temperature: 8, high: 10, low: 4, symbol: "cloud.sun.fill")
        m.today = ClaudeDay(tokens: 4_260_000, sessions: 6, tools: 812, top: "Notchrora")
        m.forecast = (0..<8).map { i in
            HourWeather(time: now.addingTimeInterval(Double(i) * 3600), temperature: 8 - i / 2,
                        symbol: ["cloud.sun.fill", "cloud.fill", "cloud.rain.fill", "cloud.rain.fill", "cloud.fill", "cloud.moon.fill", "moon.stars.fill", "moon.stars.fill"][i],
                        rain: [10, 20, 70, 85, 40, 15, 5, 0][i])
        }
        if mode == "forecast" { m.showForecast = true }
        m.note = Lang.sample("Plakat-Idee: eine große Zahl, viel Luft, Grau auf Grau.", "Poster idea: one big number, lots of space, grey on grey.")
        m.clips = [Clip(text: "https://meet.google.com/abc-defg-hij", date: now.addingTimeInterval(-40), app: "Google Chrome"),
                   Clip(text: Lang.sample("Hallo Anna,\nanbei die überarbeitete Fassung des Angebots.", "Hi Anna,\nhere is the revised version of the proposal."), date: now.addingTimeInterval(-300), app: "Mail"),
                   Clip(text: Lang.sample("Angebot Q1.pdf", "Proposal Q1.pdf"), date: now.addingTimeInterval(-900), app: "Finder",
                        kind: .files([URL(fileURLWithPath: Lang.sample("/tmp/Angebot Q1.pdf", "/tmp/Proposal Q1.pdf"))])),
                   Clip(text: "swift build -c release", date: now.addingTimeInterval(-2400), app: "Terminal"),
                   Clip(text: Lang.sample("Freitags-Clip – 16:9 und 9:16", "Friday clip, 16:9 and 9:16"), date: now.addingTimeInterval(-5400), app: "Slack")]
        m.peekNotice = Notice(kind: .claude, appID: Apps.claude, appName: "Claude · Notchrora", title: Lang.sample("Claude ist fertig", "Claude is done"), body: Lang.sample("Die Aufgabe in „Notchrora“ ist abgeschlossen.", "The task in “Notchrora” is finished."))

        // AURORA_EMPTY=events,usage,cover: Daten fehlen noch (Zustand vor dem Nachladen) – zum Nachmessen von Layout-Sprüngen.
        // AURORA_COVER=1: Cover ist geladen.
        let empty = Set((ProcessInfo.processInfo.environment["AURORA_EMPTY"] ?? "").split(separator: ",").map(String.init))
        if empty.contains("events") { m.events = [] }
        if empty.contains("usage") { m.limits = [] }
        if empty.contains("cover") { m.track?.artwork = nil }
        // AURORA_LANDED=peek|shelf|lip: „gelandet“ zeigen (Kurz-Hinweis, Ablage am Dock, Musik-Menü).
        switch ProcessInfo.processInfo.environment["AURORA_LANDED"] {
        case "peek": m.peekNotice = Notice(kind: .info, appID: nil, appName: "Notchrora", title: Lang.sample("an Claude gesendet", "sent to Claude"), body: "Notchrora", card: Landed.card)
        case "shelf": m.landed = Landed(title: Lang.sample("Datei abgelegt", "File parked"), target: Lang.sample("in der Ablage", "on the shelf"), place: .shelf)
        case "lip": m.landed = Landed(title: Lang.sample("Wiedergabe gewechselt", "Playback switched"), target: "Wohnzimmer", place: .lip)
        default: break
        }
        if ProcessInfo.processInfo.environment["AURORA_COVER"] == "1" { m.track?.artwork = NSWorkspace.shared.icon(forFile: "/System/Applications/Music.app") }

        var tall = false
        if mode.hasSuffix("multi") {
            // Drei Sessions arbeiten zugleich, eine wartet, eine ist fertig.
            var c = ClaudeSession(id: "c", project: "Video", status: .working, message: "", updated: now.addingTimeInterval(-8))
            c.detail = Lang.sample("Rendert die Untertitel neu", "Rendering the subtitles again"); c.model = "Opus 5.5"; c.planDone = 3; c.planTotal = 4; c.startedAt = now.addingTimeInterval(-912)
            var d = ClaudeSession(id: "d", project: "Website", status: .working, message: "", updated: now.addingTimeInterval(-3))
            d.detail = Lang.sample("Prüft die Startseite im Browser", "Checking the home page in the browser"); d.model = "Sonnet 5.5"; d.startedAt = now.addingTimeInterval(-64)
            var e = ClaudeSession(id: "e", project: Lang.sample("Auswertung", "Report"), status: .waiting, message: "", updated: now.addingTimeInterval(-95))
            e.model = "Fable 5.2"
            m.sessions = [m.sessions[0], c, d, e, m.sessions[1]]
            m.unread = 0
        }
        switch mode {
        case "compact-multi": m.events = []; m.sessions.removeAll { $0.status == .waiting }
        case "multi": m.mode = .expanded; tall = true
        case "compact": m.unread = 2
        case "compact-music", "compact-dock":
            m.unread = 0; m.events = []; m.sessions = []; m.asks = []; m.notices = []
            m.dockMusicHint = mode == "compact-dock"
        case "compact-work": m.unread = 0; m.events = []
            if let d = ProcessInfo.processInfo.environment["AURORA_DONE"].flatMap({ Int($0) }) { m.sessions[0].planDone = d }
        case "transcript":
            m.mode = .expanded; m.tab = .work; tall = true
            m.autoTranscribe = false
            m.recState = .done(URL(fileURLWithPath: "/tmp/Mitschnitt.m4a"))
            m.transcript = .ready(URL(fileURLWithPath: "/tmp/Mitschnitt.txt"))
        case "rec":
            m.mode = .expanded; m.tab = .work; tall = true
            m.recState = .recording(since: now.addingTimeInterval(-754))
        case "forecast": m.mode = .expanded; tall = true
        case "week":
            m.mode = .expanded; tall = true; m.showWeek = true
            let day0 = Calendar.current.startOfDay(for: now)
            func w(_ d: Int, _ h: Double, _ title: String, allDay: Bool = false, role: CalRole = .work) -> CalEvent {
                let s = day0.addingTimeInterval(Double(d) * 86400 + h * 3600)
                return CalEvent(id: "w\(d)\(h)\(title)", title: title, start: s, end: s.addingTimeInterval(allDay ? 86400 : 3600),
                                color: Theme.accent, joinURL: nil, allDay: allDay, role: role)
            }
            let hourNow = now.timeIntervalSince(day0) / 3600
            m.week = [w(0, max(0, hourNow - 3), Lang.sample("Wochenstart Team", "Team weekly kickoff")), w(0, max(0, hourNow - 0.4), Lang.sample("Angebot durchgehen", "Go through proposal")), w(0, min(23, hourNow + 2), Lang.sample("Jour fixe", "Weekly catch-up")),
                      w(1, 10, Lang.sample("Zahnarzt", "Dentist"), role: .personal), w(1, 13, Lang.sample("Mittagessen Kundin", "Client lunch")), w(1, 16, Lang.sample("Abstimmung Kampagnenplanung", "Campaign planning sync")),
                      w(2, 0, Lang.sample("Feiertag", "Holiday"), allDay: true, role: .none), w(2, 11, Lang.sample("Review Entwurf", "Draft review")),
                      w(3, 9.5, Lang.sample("Teamrunde", "Team round")), w(3, 15, Lang.sample("Call Agentur", "Agency call")),
                      w(4, 12, Lang.sample("Wochenabschluss", "Weekly wrap-up")), w(4, 19, "Sport", role: .personal), w(6, 18, Lang.sample("Familie", "Family"), role: .personal)]
        case "storm":
            m.mode = .expanded; tall = true
            m.sessions[0].planTotal = 0
            m.limits[0] = UsageLimit(label: "5 Stunden", percent: 97, resets: now.addingTimeInterval(1800))
        // Light at the notch: light-rest, -work, -plan (AURORA_PLAN=3/5, AURORA_STEP_T=60), -wait, -ask, -question, -done, -rec; colour with AURORA_ACT=read|write|run|web, AURORA_SESSIONS=3 working side by side.
        case let l where l.hasPrefix("light-"):
            m.unread = 0; m.events = []; m.asks = []; m.sessions = [m.sessions[0]]
            let p = (env["AURORA_PLAN"] ?? "3/5").split(separator: "/").compactMap { Int($0) }
            m.sessions[0].planTotal = ["light-plan", "light-rec", "light-wait"].contains(l) ? p.last ?? 5 : 0; m.sessions[0].planDone = p.first ?? 3
            m.sessions[0].activity = env["AURORA_ACT"].flatMap(Activity.init)
            if l == "light-rest" { m.sessions = [] }
            if l == "light-wait" { m.sessions[0].status = .waiting }
            if l == "light-ask" || l == "light-question" {
                m.sessions[0].status = .waiting
                var a = PermissionAsk(id: "p", sessionID: m.sessions[0].id, project: "notchrora", tool: "Bash", detail: "./build.sh", summary: Lang.sample("App bauen und installieren", "Build and install the app"))
                if l == "light-question" { a.questions = [.init(header: "", text: Lang.sample("Welche Farbe sollen die Marken am Rand bekommen?", "Which colour should the marks at the edge have?"), options: [Lang.sample("Limette", "Lime"), Lang.sample("Weiß", "White")], multi: false)] }
                m.asks = [a]
            }
            if env["AURORA_FLARE"] != nil { m.flare = Flare(look: l == "light-done" ? .finished : .waiting) }
            if l == "light-done" { m.sessions[0].status = .done; m.sessions[0].doneAt = now }
            if l == "light-rec" { m.recState = .recording(since: now.addingTimeInterval(-754)) }
            if let n = env["AURORA_SESSIONS"].flatMap({ Int($0) }), n > 1 {
                m.sessions += (1..<n).map { ClaudeSession(id: "neben-\($0)", project: "Probe", status: .working, message: "", updated: now) }
            }
        case "compact-calm": m.sessions = []; m.track?.isPlaying = false; m.events = []
        case "peek": m.mode = .peek
        case "away":
            m.notices += [Notice(kind: .system, appID: "com.apple.mail", appName: "Mail", title: Lang.sample("Stadtwerke", "City Utilities"), body: Lang.sample("Ihre Abschlagsrechnung", "Your instalment invoice"), date: now.addingTimeInterval(-3000)),
                          Notice(kind: .system, appID: "com.apple.mail", appName: "Mail", title: "Newsletter", body: "", date: now.addingTimeInterval(-6000))]
            m.sessions[1].doneAt = now.addingTimeInterval(-1200)
            var w = ClaudeSession(id: "w", project: "Website", status: .waiting, message: "", updated: now.addingTimeInterval(-900)); w.model = "Opus 5.5"
            m.sessions.append(w)
            m.away = AwaySummary.collect(m, since: now.addingTimeInterval(-8.5 * 3600))
            m.peekNotice = Notice(kind: .info, appName: Lang.sample("Willkommen zurück", "Welcome back"), title: Lang.sample("Willkommen zurück", "Welcome back"), body: "", card: "away", hold: 45)
            m.mode = .peek; tall = true
        case "leave", "leave-late":
            m.leave = LeaveCard.demo(now: now, minutesToLeave: mode == "leave" ? 5 : -7)
            m.peekNotice = Notice(kind: .info, appName: Lang.sample("Losgehen", "Time to leave"), title: Lang.sample("Kundentermin", "Client meeting"), body: "", card: "leave", hold: 120, event: m.leave?.event)
            m.mode = .peek; tall = true
        case "leave-ask":
            m.peekNotice = Notice(kind: .info, appName: Lang.sample("Losgehen", "Time to leave"), title: Lang.sample("Standort für „Losgehen“", "Location for “Time to leave”"), body: "", card: "leave-ask", hold: 60)
            m.mode = .peek; tall = true
        case "pay", "pay-many":
            m.payments = mode == "pay" ? [.demo()] : [.demo(1), .demo(2), .demo(3)]
            m.peekNotice = IslandModel.payNotice()
            m.mode = .peek; tall = true
        case "setup", "setup-one", "setup-done":
            m.gaps = mode == "setup-one" ? [.calendar] : [.accessibility, .calendar, .notices]
            if mode == "setup-done" { m.gapsDone = [.calendar] }
            m.peekNotice = IslandModel.setupNotice()
            m.mode = .peek; tall = true
        case let h where h.hasPrefix("hint-"):
            // hint-<punkt>: Sprechblase im Überblick, z. B. hint-calendar; hint-done mit Haken, hint-relearn nach geänderter Signatur.
            let g = SetupGap(rawValue: String(h.dropFirst(5))) ?? (h == "hint-relearn" ? .calendarDenied : .calendar)
            m.gaps = h.contains("+") ? h.dropFirst(5).split(separator: "+").compactMap { SetupGap(rawValue: String($0)) } : [g]   // mehrere: hint-accessibility+calendar
            m.setupRelearn = h == "hint-relearn"
            if h == "hint-done" { m.gapsDone = [g] }
            if g.isCalendar { m.events = [] }
            m.mode = .expanded; tall = true
        case "peek-system": m.peekNotice = m.notices[0]; m.mode = .peek
        case "peek-cal", "peek-cal-long":
            let long = mode == "peek-cal-long"
            let e = CalEvent(id: "p", title: long ? Lang.sample("Abstimmung Kampagnenplanung Q1 mit Agentur und Einkauf", "Q1 campaign planning sync with agency and purchasing") : Lang.sample("Jour fixe Vertrieb", "Weekly sales catch-up"),
                             start: now.addingTimeInterval(60), end: now.addingTimeInterval(3660), color: Color(red: 0.36, green: 0.62, blue: 0.95),
                             joinURL: long ? nil : URL(string: "https://meet.google.com/abc"), role: .work, place: long ? Lang.sample("Raum Elbe, 3. OG", "Elbe room, 3rd floor") : "", calendar: Lang.sample("Arbeit", "Work"))
            m.now = now
            m.peekNotice = Notice(kind: .calendar, appID: "com.apple.iCal", appName: Lang.sample("Kalender · Arbeit", "Calendar · Work"), title: e.title,
                                  body: Lang.sample("Beginnt in 1 Min", "Starts in 1 min") + (long ? "" : Lang.sample(" · klicken zum Beitreten", " · click to join")), url: e.joinURL, sound: true, event: e)
            m.mode = .peek
        case "ask", "home-ask", "ask-risk", "question":
            m.sessions[0].status = .waiting
            var ask = PermissionAsk(id: "x", sessionID: "a", project: "Notchrora", tool: "Bash", detail: "npm test")
            ask.summary = Lang.sample("Führt die Tests des Projekts aus", "Runs the project’s tests")
            if mode == "question" {
                ask.tool = "AskUserQuestion"
                ask.questions = [
                    .init(header: Lang.sample("Bedienung", "Behaviour"), text: Lang.sample("Wie ordnest du Fenster mit Magnet heute an – was soll Notchrora davon können?", "How do you arrange windows with Magnet today, and which of that should Notchrora do?"),
                          options: [Lang.sample("Tastenkürzel", "Keyboard shortcuts"), Lang.sample("An den Rand ziehen", "Drag to the edge"), Lang.sample("Knöpfe in der Insel", "Buttons in the island")], multi: true),
                    .init(header: "Kürzel", text: Lang.sample("⌃⌥I und ⌃⌥J sind in Notchrora schon belegt. Wie lösen wir das?", "⌃⌥I and ⌃⌥J are already taken in Notchrora. How do we solve that?"),
                          options: [Lang.sample("Magnets Kürzel gewinnen", "Magnet’s shortcuts win"), Lang.sample("Notchroras Kürzel bleiben", "Notchrora’s shortcuts stay"), Lang.sample("Ich nutze eigene Kürzel", "I use my own shortcuts")], multi: false)]
            }
            if mode == "ask-risk" {
                ask.detail = "rm -rf ~/Claude/Projects/Notchrora/build && sudo cp -R /tmp/notchrora-build/Notchrora.app /Applications/"
                ask.summary = Lang.sample("Räumt den Build-Ordner auf und installiert die App", "Cleans up the build folder and installs the app")
                ask.risk = Risk.bash(ask.detail)
            }
            m.asks = [ask]
            m.peekNotice = Notice(kind: .claude, appID: Apps.claude, appName: "Claude · Notchrora", title: Lang.sample("Claude wartet auf dein OK", "Claude needs your OK"), body: "npm test", sessionID: "a")
            if mode != "home-ask" { m.mode = .peek } else { m.mode = .expanded; tall = true }
        case "question-one", "question-one-long", "question-released", "question-later", "home-question":     // eine Frage, in der Insel zu beantworten
            m.sessions[0].status = .waiting
            var ask = PermissionAsk(id: "x", sessionID: "a", project: "Notchrora", tool: "AskUserQuestion", detail: "")
            ask.early = true; ask.live = mode != "question-released"; ask.later = mode == "question-later"
            ask.questions = [mode == "question-one-long"
                ? .init(header: Lang.sample("Fassung", "Version"), text: Lang.sample("Die Übersicht passt auf kleinen Bildschirmen nicht mehr in eine Spalte. Wie soll sie sich dort verhalten?", "On small screens the overview no longer fits into one column. How should it behave there?"),
                        options: [Lang.sample("Zwei Reiter, zuletzt benutzter zuerst", "Two tabs, last used first"), Lang.sample("Alles untereinander, scrollbar", "Everything stacked, scrollable"), Lang.sample("Nur das Wichtigste zeigen", "Show only what matters most"), Lang.sample("Schrift und Abstände verkleinern", "Smaller type and spacing")],
                        multi: false)
                : .init(header: Lang.sample("Farbe", "Colour"), text: Lang.sample("Welche Farbe soll der Ring bekommen?", "What colour should the ring be?"), options: ["Aqua", Lang.sample("Limette", "Lime"), Lang.sample("Bernstein", "Amber")], multi: false)]
            OptionStyle.probe = ProcessInfo.processInfo.environment["AURORA_OPTION"]
            m.asks = [ask]
            m.peekNotice = Notice(kind: .claude, appID: Apps.claude, appName: "Claude · Notchrora", title: Lang.sample("Claude hat eine Frage", "Claude has a question"), body: "", sessionID: "a")
            m.mode = mode == "question-later" ? .compact : mode == "home-question" ? .expanded : .peek
            tall = mode == "home-question"
        case "e2e-ask", "e2e-need", "e2e-done":     // dieselben Testinhalte wie „hook ask/notification/stop“ im Testtreiber, für den Vergleich mit scripts/live.sh
            var t = ClaudeSession(id: "t", project: "notchrora-e2e", status: mode == "e2e-done" ? .done : .waiting, message: "", updated: now)
            if mode == "e2e-done" { t.tookSeconds = 6; t.doneAt = now }
            m.sessions = [t]; m.unread = 0
            if mode == "e2e-ask" {
                var ask = PermissionAsk(id: "x", sessionID: "t", project: "notchrora-e2e", tool: "Bash", detail: "ls e2e")
                ask.summary = "Testbefehl"; m.asks = [ask]
            }
            m.peekNotice = Notice(kind: .claude, appID: Apps.claude, appName: "Claude · notchrora-e2e",
                                  title: mode == "e2e-ask" ? Lang.sample("Claude wartet auf dein OK", "Claude needs your OK") : mode == "e2e-need" ? Lang.sample("Claude braucht dich", "Claude needs you") : Lang.sample("Claude ist fertig", "Claude is done"),
                                  body: mode == "e2e-need" ? "Testmeldung" : "", sessionID: "t")
            m.mode = .peek
        case "done":
            m.sessions = [m.sessions[1]]
            m.peekNotice = Notice(kind: .claude, appID: Apps.claude, appName: "Claude", title: Lang.sample("Claude ist fertig", "Claude is done"), body: m.sessions[0].summary, sessionID: "b")
            m.mode = .peek
        case "done-plain":     // fertig ohne Ergebnissatz
            m.sessions = [m.sessions[1]]; m.sessions[0].summary = ""
            m.peekNotice = Notice(kind: .claude, appID: Apps.claude, appName: "Claude", title: Lang.sample("Claude ist fertig", "Claude is done"), body: Lang.sample("„\(m.sessions[0].project)“ ist abgeschlossen.", "“\(m.sessions[0].project)” is finished."), sessionID: "b")
            m.mode = .peek
        case "done-app":       // Fertig-Mitteilung der Claude-App
            m.peekNotice = Notice(kind: .system, appID: Apps.claude, appName: "Claude", title: "Claude", body: Lang.sample("Claude hat die Antwort abgeschlossen", "Claude has finished its reply"))
            m.mode = .peek
        case "home-done": m.sessions = [m.sessions[1]]; m.mode = .expanded; tall = true
        case "home-rest": m.sessions = []; m.mode = .expanded; tall = true      // no session at all
        case "home-idle": m.sessions = [m.sessions[1]]; m.sessions[0].summary = ""; m.mode = .expanded; tall = true
        case "home-wait", "need":     // Claude wartet auf eine Eingabe, ohne Freigabe zum Beantworten
            m.sessions = [m.sessions[0]]; m.sessions[0].status = .waiting; m.sessions[0].message = Lang.sample("Wartet auf deine Eingabe.", "Waiting for your input.")
            m.peekNotice = Notice(kind: .claude, appID: Apps.claude, appName: "Claude · Notchrora", title: Lang.sample("Claude braucht dich", "Claude needs you"), body: Lang.sample("Wartet auf deine Eingabe.", "Waiting for your input."), sessionID: "a")
            m.mode = mode == "need" ? .peek : .expanded; tall = mode != "need"
        case "home-long", "ask-long":     // längste Texte
            m.sessions = [m.sessions[0]]
            m.sessions[0].project = Lang.sample("Kampagnenplanung Frühjahr und Sommer 2027", "Campaign planning spring and summer 2027")
            m.sessions[0].planStep = Lang.sample("Rechnungen aus dem Archiv einlesen, prüfen und nach Kunden getrennt in die neue Übersicht übertragen", "Read in invoices from the archive, check them and move them into the new overview by client")
            m.sessions[0].detail = Lang.sample("Sucht in allen Unterordnern nach doppelten Einträgen, vergleicht Beträge und schreibt das Ergebnis in die gemeinsame Tabelle der Abteilung", "Searching all subfolders for duplicate entries, comparing amounts and writing the result to the department’s shared table")
            if mode == "ask-long" {
                m.sessions[0].status = .waiting
                var ask = PermissionAsk(id: "x", sessionID: "a", project: m.sessions[0].project, tool: "mcp__tabellenverwaltung__zeilen_einfuegen_und_formatieren",
                                        detail: "swift build -c release && .build/release/Notchrora --selftest && .build/release/Notchrora --snapshot preview/ask.png ask --notch --palette aqua && open preview/ask.png && git status --short")
                ask.summary = Lang.sample("Baut Notchrora neu, prüft alle Abläufe und Abstände im Selbsttest, zeichnet danach ein Probebild der Rückfrage und zeigt zum Schluss, welche Dateien sich geändert haben", "Rebuilds Notchrora, checks every flow and spacing in the self-test, then draws a sample image of the request and finally shows which files have changed")
                m.asks = [ask]
                m.peekNotice = Notice(kind: .claude, appID: Apps.claude, appName: "Claude · Notchrora", title: Lang.sample("Claude wartet auf dein OK", "Claude needs your OK"), body: "", sessionID: "a")
                m.mode = .peek
            } else { m.mode = .expanded; tall = true }
        case "home-work": m.sessions = [m.sessions[0]]; m.mode = .expanded; tall = true
        case "voyage":
            m.mode = .expanded; tall = true
            if let d = ProcessInfo.processInfo.environment["AURORA_DONE"].flatMap({ Int($0) }) { m.sessions[0].planDone = d }
        case "brief":
            m.peekNotice = Notice(kind: .info, appID: nil, appName: "", title: Lang.sample("Erlaubt", "Allowed"), body: "npm test", brief: true)
            m.mode = .peek
        case "mail":
            m.peekNotice = Notice(kind: .system, appID: "com.apple.mail", appName: "Mail", title: "Anna Berger", body: Lang.sample("Angebot Q1 – überarbeitete Fassung", "Proposal Q1, revised version"), card: "mail")
            m.mode = .peek
        case "drop": m.mode = .drop
        case "drop-session", "drop-session-three":
            for i in m.sessions.indices { m.sessions[i].host = "local_x" }
            if mode == "drop-session-three" { m.sessions[1].status = .waiting }     // sonst fertig: so stehen drei Zeilen da
            var e = ClaudeSession(id: "e", project: Lang.sample("Angebot", "Proposal"), status: .waiting, message: "", updated: now.addingTimeInterval(-95))
            e.host = "local_y"
            m.sessions.insert(e, at: 1)
            m.dropTarget = "a"
            m.mode = .drop
        case "todo-hint":
            m.peekNotice = Notice(kind: .info, appName: L("Deadline"), title: Todo.samples(now)[3].title, body: L("has to be finished today"), card: IslandModel.todoCard)
            m.mode = .peek
        case "todo", "todo-edit", "todo-day", "todo-later", "todo-empty":
            m.mode = .expanded; m.tab = .todo; tall = true; m.todos = Todo.samples(now)
            if mode == "todo-edit" { m.todoDraft = m.todos[3] }
            if mode == "todo-later" { m.todoShowLater = true }
            if mode == "todo-empty" { m.todos = [] }
        case "work": m.mode = .expanded; m.tab = .work; tall = true
        case "stow": m.mode = .expanded; m.tab = .stow; tall = true; m.shelf = []
        case "to-claude", "to-claude-multi":
            m.mode = .expanded; m.tab = .stow; tall = true
            m.claudeFiles = (mode == "to-claude" ? ["/System/Library/QuickLook/iWork.qlgenerator/Contents/Resources/fallback-image-bullet.pdf"]
                : ["/etc/hosts", "/System/Library/Desktop Pictures/Solid Colors/Teal.png", "/Library/Fonts/Arial Unicode.ttf"])
                .map { URL(fileURLWithPath: $0) }
        case "shelf":
            m.mode = .expanded; m.tab = .stow; tall = true
            m.shelf = ["/Applications/Safari.app", "/System/Library/Desktop Pictures/Solid Colors/Teal.png", "/etc/hosts",
                       "/Library/Fonts/Arial Unicode.ttf", "/System/Applications/Calendar.app"]
                .map { ShelfItem(url: URL(fileURLWithPath: $0), added: now) }
        default: m.mode = .expanded; tall = true
        }
        // AURORA_AGENT=codex|copilot|grok|antigravity: die erste Session (mit Rückfrage und Hinweis) gehört dieser KI.
        if let a = Agent(rawValue: ProcessInfo.processInfo.environment["AURORA_AGENT"] ?? ""), !m.sessions.isEmpty {
            m.sessions[0].agent = a
            for i in m.asks.indices { m.asks[i].agent = a }
            m.peekNotice?.agent = a
            if let n = m.peekNotice?.appName { m.peekNotice?.appName = n.replacingOccurrences(of: "Claude", with: a.name) }
            if let t = m.peekNotice?.title { m.peekNotice?.title = t.replacingOccurrences(of: "Claude", with: a.name) }
        }

        return (m, tall)
    }

    @MainActor private static func render(_ m: IslandModel, tall: Bool, to path: String) {
        // Für Filmmaterial: AURORA_W / AURORA_H (Breite und Höhe in Punkt), AURORA_SCALE (Auflösung), AURORA_BG=dark|flat|key (Hintergrund).
        let env = ProcessInfo.processInfo.environment
        let height = env["AURORA_H"].flatMap { Double($0) }.map { CGFloat($0) } ?? (tall ? 560 : 280)
        let wall: [Color]
        switch env["AURORA_BG"] ?? "" {
        case "dark": wall = [Color(red: 0.17, green: 0.16, blue: 0.155), Color(red: 0.115, green: 0.11, blue: 0.105), Color(red: 0.075, green: 0.07, blue: 0.07)]
        case "flat": wall = [Color(red: 0.082, green: 0.078, blue: 0.075), Color(red: 0.082, green: 0.078, blue: 0.075)]
        case "key": wall = [Color(red: 1, green: 0, blue: 1), Color(red: 1, green: 0, blue: 1)]
        case "white": wall = [.white, .white]
        default: wall = [Color(red: 0.55, green: 0.62, blue: 0.78), Color(red: 0.80, green: 0.62, blue: 0.55), Color(red: 0.30, green: 0.36, blue: 0.50)]
        }
        let snapScale = env["AURORA_SCALE"].flatMap { Double($0) }.map { CGFloat($0) } ?? 2
        let view = IslandView(model: m)
            .environment(\.displayScale, snapScale)
            .frame(width: env["AURORA_W"].flatMap { Double($0) }.map { CGFloat($0) } ?? 900, height: height)
            // The closed island hides behind the real notch; the picture needs one of its own.
            .overlay(alignment: .top) {
                if m.hasNotch, m.mode == .compact {
                    UnevenRoundedRectangle(bottomLeadingRadius: 10, bottomTrailingRadius: 10).fill(.black).frame(width: m.notchWidth, height: m.notchHeight)
                }
            }
            .background(LinearGradient(colors: wall, startPoint: .topLeading, endPoint: .bottomTrailing))
        let r = ImageRenderer(content: view)
        r.scale = snapScale
        if let img = r.nsImage, let tiff = img.tiffRepresentation,
           let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: path))
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
