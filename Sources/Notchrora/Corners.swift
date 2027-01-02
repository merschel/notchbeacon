import AppKit
import Combine
import SwiftUI

// MARK: - Displays in the lower corners of the screen

/// Where the next event and the usage of Claude stand (Settings → Dock).
enum DockPlace: String, CaseIterable {
    /// Small and black like the notch, sticking to the corners of the screen. They never move.
    case corners
    /// Glass pills beside the Dock, moving with it.
    case dock

    var title: String { self == .corners ? L("In the corners of the screen") : L("Next to the Dock") }
    static func stored(_ d: UserDefaults = .standard) -> DockPlace { d.string(forKey: "dockPlace").flatMap(DockPlace.init) ?? .corners }
}

/// Measures and texts. Pure arithmetic, so that it can be checked.
enum Corner {
    static let height: CGFloat = 38, radius: CGFloat = 13
    /// Like the notch and the music lip it grows out of the edges of the screen with small hollow curves.
    static let ear: CGFloat = 8
    /// Usage: three rings close together with a line between them.
    static let ring: CGFloat = 26, line: CGFloat = 3, gap: CGFloat = 7, outer: CGFloat = 10, inner: CGFloat = 12
    static let usageWidth = outer + 3 * ring + 2 * (2 * gap + 1) + inner
    static let loginText = L("Sign in again"), loginWidth: CGFloat = 122
    /// Event: never wider than this, longer titles are cut.
    static let most: CGFloat = 240, least: CGFloat = 84, dot: CGFloat = 7, space: CGFloat = 7, button: CGFloat = 24

    /// Only what is not clear anyway: no date and, shortly before, no time of day.
    static func time(_ e: CalEvent, now: Date) -> String {
        if e.spansDays { return DockEvent.until(e) }
        if e.start <= now { return L("until \(Fmt.time.string(from: e.end))") }
        let mins = Int(ceil(e.start.timeIntervalSince(now) / 60))
        if mins < 60 { return L("\(mins) min") }
        let start = Fmt.time.string(from: e.start)
        return Calendar.current.isDate(e.start, inSameDayAs: now) ? start : L("tomorrow \(start)")
    }

    /// What can be done right now, as a small button at the end.
    enum Action: Equatable { case leave(URL, String), join(URL) }
    static func action(_ m: IslandModel, _ e: CalEvent) -> Action? {
        if let c = m.leave, c.event.id == e.id, e.start.timeIntervalSince(m.now) > -60, let u = Leave.mapsURL(address: c.place.address, mode: c.plan.mode) { return .leave(u, c.plan.mode.symbol) }
        if let u = e.joinURL, e.start.timeIntervalSince(m.now) < 15 * 60, e.end > m.now { return .join(u) }
        return nil
    }

    static func eventWidth(_ m: IslandModel, _ e: CalEvent) -> CGFloat {
        let title = Theme.textWidth(e.label(discreet: m.discreet), TypeScale.body, 500) + (e.role.symbol == nil ? 0 : 16)
        let text = title + Theme.textWidth(" · " + time(e, now: m.now), TypeScale.body, mono: true)
        return min(most, (outer + dot + space + text + 3 + (action(m, e) == nil ? 0 : space + button) + inner).rounded(.up))
    }

    /// Nothing within eight hours: the corner stays empty.
    static func event(_ events: [CalEvent], now: Date) -> CalEvent? {
        DockEvent.pick(events, now: now).flatMap { DockEvent.wanted($0, now: now, musicShown: false) ? $0 : nil }
    }

    /// Frame of the window (with the curves) for `width`, or nil if the Dock leaves less than `least` beside it. `dock` nil: hidden, sideways or unknown.
    static func frame(left: Bool, width: CGFloat, least: CGFloat, screen: CGRect, dock: CGRect?) -> CGRect? {
        var w = width
        if let d = dock, d.minY < screen.minY + height, d.maxY > screen.minY {
            let room = (left ? d.minX - screen.minX : screen.maxX - d.maxX) - DockSpot.gap - ear
            if room < w { w = room.rounded(.down) }
        }
        guard w >= least else { return nil }
        return CGRect(x: left ? screen.minX : screen.maxX - w - ear, y: screen.minY, width: w + ear, height: height + ear)
    }

    static func selfTest() -> [String] {
        var out: [String] = []
        func check(_ ok: Bool, _ what: String) { if !ok { out.append("Ecken: \(what)") } }
        let d = TestDefaults()
        check(DockPlace.stored(d) == .corners, "Vorgabe sind nicht die Ecken")
        d.set("dock", forKey: "dockPlace"); check(DockPlace.stored(d) == .dock, "Einstellung gilt nicht")

        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982), dock = CGRect(x: 273, y: 10, width: 966, height: 32)
        let l = frame(left: true, width: 150, least: least, screen: screen, dock: dock), r = frame(left: false, width: usageWidth, least: usageWidth, screen: screen, dock: dock)
        check(l == CGRect(x: 0, y: 0, width: 150 + ear, height: height + ear), "links nicht in der Ecke: \(l.map { "\($0)" } ?? "nichts")")
        check(r.map { $0.maxX == 1512 && $0.minY == 0 && $0.minX > dock.maxX } == true, "rechts nicht in der Ecke: \(r.map { "\($0)" } ?? "nichts")")
        let wide = CGRect(x: 130, y: 10, width: 1252, height: 60)
        check(frame(left: true, width: 230, least: least, screen: screen, dock: wide).map { $0.maxX <= wide.minX } == true, "langer Termin liegt über dem Dock")
        check(frame(left: false, width: usageWidth, least: usageWidth, screen: screen, dock: CGRect(x: 60, y: 10, width: 1392, height: 70)) == nil, "Nutzung liegt über einem sehr breiten Dock")
        check(frame(left: true, width: 230, least: least, screen: screen, dock: wide.offsetBy(dx: 0, dy: -80))?.width == 230 + ear, "ausgeblendetes Dock nimmt Platz weg")
        check(usageWidth < 140, "Nutzung ist breiter als gedacht: \(usageWidth)")

        let now = Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 26, hour: 13, minute: 35))!
        func ev(_ from: Double, _ len: Double = 60) -> CalEvent {
            CalEvent(id: "x", title: "Jour fixe", start: now.addingTimeInterval(from * 60), end: now.addingTimeInterval((from + len) * 60), color: .blue, joinURL: nil)
        }
        for (e, want) in [(ev(13), L("\(13) min")), (ev(-10, 40), L("until \("14:05")")), (ev(145), "16:00"), (ev(19 * 60), L("tomorrow \("08:35")"))] {
            check(time(e, now: now) == want, "Zeit „\(time(e, now: now))“ statt „\(want)“")
        }
        check(event([], now: now) == nil && event([ev(10 * 60)], now: now) == nil && event([ev(60)], now: now) != nil, "Ecke steht zur falschen Zeit")
        return out
    }
}

/// Sticks to the lower left (or right) corner: straight along the edges of the screen, round towards the middle.
struct CornerShape: Shape {
    var left: Bool
    func path(in r: CGRect) -> Path {
        let e = Corner.ear, c = Corner.radius, x = r.width - e, top = r.minY + e
        var p = Path()
        p.move(to: CGPoint(x: 0, y: r.minY))
        p.addArc(center: CGPoint(x: e, y: r.minY), radius: e, startAngle: .degrees(180), endAngle: .degrees(90), clockwise: true)
        p.addLine(to: CGPoint(x: x - c, y: top))
        p.addArc(center: CGPoint(x: x - c, y: top + c), radius: c, startAngle: .degrees(270), endAngle: .degrees(0), clockwise: false)
        p.addLine(to: CGPoint(x: x, y: r.maxY - e))
        p.addArc(center: CGPoint(x: x + e, y: r.maxY - e), radius: e, startAngle: .degrees(180), endAngle: .degrees(90), clockwise: true)
        p.addLine(to: CGPoint(x: 0, y: r.maxY)); p.closeSubpath()
        return left ? p : p.applying(CGAffineTransform(scaleX: -1, y: 1).translatedBy(x: -r.width, y: 0))
    }
}

struct CornerView: View {
    @ObservedObject var model: IslandModel
    var left: Bool

    var body: some View {
        Group { if left { event } else { usage } }
            .frame(height: Corner.height)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: left ? .bottomLeading : .bottomTrailing)
            .background(CornerShape(left: left).fill(.black))
            .environment(\.colorScheme, .dark)
            .id(model.palette)
    }

    // MARK: Event

    @ViewBuilder private var event: some View {
        if let e = Corner.event(model.events, now: model.now) {
            HStack(spacing: Corner.space) {
                Button { model.openWeekFromDock() } label: {
                    HStack(spacing: Corner.space) {
                        Circle().fill(e.color).frame(width: Corner.dot, height: Corner.dot)
                        HStack(spacing: 0) {
                            e.marked(discreet: model.discreet).font(Theme.font(TypeScale.body, .medium)).foregroundStyle(Theme.text).truncationMode(.tail)
                            // The time is never cut, only the title.
                            Text(" · " + Corner.time(e, now: model.now)).font(Theme.font(TypeScale.body)).monospacedDigit().foregroundStyle(Theme.soft).fixedSize()
                        }
                        .lineLimit(1)
                    }
                    .frame(maxHeight: .infinity).contentShape(Rectangle())
                }
                .buttonStyle(.press).help(L("\(e.label(discreet: model.discreet)), \(DockEvent.line(e, now: model.now).text). Click to show the week."))
                switch Corner.action(model, e) {
                case .leave(let url, let symbol): button(symbol, L("Open route in Google Maps"), url)
                case .join(let url): button("video.fill", L("Join the meeting"), url)
                case nil: EmptyView()
                }
            }
            .padding(.leading, Corner.outer).padding(.trailing, Corner.inner + Corner.ear)
        }
    }

    private func button(_ symbol: String, _ help: String, _ url: URL) -> some View {
        Button { NSWorkspace.shared.open(url) } label: {
            Image(systemName: symbol).font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.onIce)
                .frame(width: Corner.button, height: Corner.button).background(Circle().fill(Theme.accent)).contentShape(Circle())
        }
        .buttonStyle(.press).help(help).accessibilityLabel(help)
    }

    // MARK: Usage

    private var usage: some View {
        let plan = UsagePlan(model)
        return Group {
            if plan.login {
                HStack(spacing: Corner.space) {
                    Image(systemName: "gauge.with.dots.needle.33percent").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.soft)
                    FitLine(Corner.loginText).font(Theme.font(TypeScale.small)).foregroundStyle(Theme.text)
                }
                .frame(maxHeight: .infinity).contentShape(Rectangle()).help(model.usageHint)
            } else {
                HStack(spacing: Corner.gap) {
                    ForEach(Array(plan.slots.enumerated()), id: \.offset) { i, s in
                        if i > 0 { Rectangle().fill(Color.white.opacity(0.22)).frame(width: 1, height: 18) }
                        ring(s)
                    }
                }
            }
        }
        .padding(.trailing, Corner.outer).padding(.leading, Corner.inner + Corner.ear)
    }

    /// Only how much is used up; name and the rest say pointer and VoiceOver.
    private func ring(_ s: UsagePlan.Slot) -> some View {
        let said = s.missing ? L("\(s.label): no value") : L("\(s.label): \(Int(s.percent.rounded()))% used") + (s.reset.map { ", \($0)" } ?? "")
        return ZStack {
            UsageRing(size: Corner.ring, percent: s.missing ? nil : s.percent, reach: 4, line: Corner.line)
            Text(s.missing ? "–" : "\(Int(s.percent.rounded()))").font(Theme.font(TypeScale.caption, .semibold)).monospacedDigit().tracking(-0.4).foregroundStyle(Theme.text).fixedSize()
        }
        .frame(width: Corner.ring, height: Corner.ring).contentShape(Rectangle())
        .help(said).accessibilityElement(children: .ignore).accessibilityLabel(said)
    }
}

private final class CornerPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
private final class CornerHost: NSHostingView<CornerView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Both corners. They stand still; only the length of the event and whether there is one at all changes.
final class CornerWindows {
    private let model: IslandModel
    private let panels: [Bool: CornerPanel]
    private var timer: Timer?
    private var bag: [AnyCancellable] = []
    private var observer: Any?
    private var last: [Bool: String] = [:]

    init(model: IslandModel) {
        self.model = model
        panels = Dictionary(uniqueKeysWithValues: [true, false].map { left in
            let p = CornerPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
            p.level = .statusBar
            p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
            p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false; p.hidesOnDeactivate = false; p.becomesKeyOnlyIfNeeded = true
            p.allowsToolTipsWhenApplicationIsInactive = true
            p.contentView = CornerHost(rootView: CornerView(model: model, left: left))
            return (left, p)
        })
        Stage.windows.append { [panels] m in
            for (left, p) in panels { (p.contentView as? CornerHost)?.rootView = CornerView(model: m ?? model, left: left); p.ignoresMouseEvents = m != nil }
        }
    }

    func start() {
        observer = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in self?.update() }
        // Everything they show comes from the model; the clock (`now`) moves the minutes on.
        model.objectWillChange.throttle(for: .milliseconds(200), scheduler: RunLoop.main, latest: true).sink { [weak self] _ in self?.update() }.store(in: &bag)
        // The Dock is only read to leave it its room.
        DockTracker.shared.follow(while: { [weak self] in self.map { $0.model.dockPlace == .corners && ($0.model.dockUsageOn || $0.model.dockEventOn) } ?? false }) { [weak self] in self?.update() }
        model.$dockPlace.receive(on: RunLoop.main).sink { _ in DispatchQueue.main.async { DockTracker.shared.refresh() } }.store(in: &bag)
        update()
    }

    func update() {
        guard model.dockPlace == .corners else { for p in panels.values where p.isVisible { p.orderOut(nil) }; return }
        guard let screen = NSScreen.screens.first?.frame else { return }
        var dock = DockSpot.current().flatMap { $0.screen == screen ? $0.dock : nil }
        let right: CGRect? = !model.dockUsageOn ? nil : {
            let w = UsagePlan(model).login ? Corner.loginWidth : Corner.usageWidth
            return Corner.frame(left: false, width: w, least: w, screen: screen, dock: dock)
        }()
        // Parked files stand left of the Dock and need their room as well.
        if let d = dock, model.dockShelfOn, !model.shelf.isEmpty || model.filesDragging {
            let w = DockShelfLayout.width(count: model.shelf.count, height: d.height) + DockSpot.gap
            dock = CGRect(x: d.minX - w, y: d.minY, width: d.width + w, height: d.height)
        }
        let e = model.dockEventOn ? Corner.event(model.events, now: Date()) : nil
        let left = e.flatMap { Corner.frame(left: true, width: Corner.eventWidth(model, $0), least: Corner.least, screen: screen, dock: dock) }
        show(true, left, on: model.dockEventOn, empty: e == nil); show(false, right, on: model.dockUsageOn, empty: false)
        // What stands in the corner need not run through the island as well.
        if model.dockEventHint != (left != nil) { model.dockEventHint = left != nil }
        if model.dockUsageShown != (right != nil) { model.dockUsageShown = right != nil }
    }

    private func show(_ left: Bool, _ r: CGRect?, on: Bool, empty: Bool) {
        let p = panels[left]!
        if let r {
            if p.frame != r { p.setFrame(r, display: true) }
            if !p.isVisible {
                p.alphaValue = 0; p.orderFrontRegardless()
                NSAnimationContext.runAnimationGroup { $0.duration = 0.2; p.animator().alphaValue = 1 }
            }
        } else if p.isVisible { p.orderOut(nil) }
        let state = !on ? "abgeschaltet" : r != nil ? "sichtbar" : empty ? "leer, nichts anstehend" : "kein Platz neben dem Dock"
        if last[left] != state { last[left] = state; log("Ecke \(left ? "links (Termin)" : "rechts (Nutzung)"): \(state)") }
    }
}
