// Battery Island: a small floating pill that shows battery charge, per-cell
// voltages, temperature and machine details.
// Hover to expand, click to keep it open, drag to move it, right-click for
// options. Docked at the top or a side, it tucks away into a thin tab.

import AppKit
import SwiftUI
import IOKit
import IOKit.ps

// MARK: - Colour coding

enum Tone {
    case good, warn, bad, neutral
    var color: Color {
        switch self {
        case .good: return Color(red: 0.25, green: 0.86, blue: 0.47)
        case .warn: return Color(red: 1.00, green: 0.73, blue: 0.22)
        case .bad: return Color(red: 1.00, green: 0.36, blue: 0.36)
        case .neutral: return Color.white.opacity(0.75)
        }
    }
}

// MARK: - Battery data

struct Snapshot {
    var available = false
    var percent = 0
    var external = false
    var fullyCharged = false
    var chargingCurrent = 0          // mA the charger is pushing in
    var cells: [Int] = []            // mV per cell
    var tempC = 0.0
    var amps = 0.0                   // negative while discharging
    var volts = 0.0
    var cycles = 0
    var maxCap = 0
    var designCap = 0
    var minutesRemaining: Int?
    var adapterWatts: Int?
    var thermal: ProcessInfo.ThermalState = .nominal

    var charging: Bool { external && !fullyCharged && (chargingCurrent > 0 || amps > 0.05) }
    var healthPct: Int { designCap > 0 ? Int((Double(maxCap) / Double(designCap) * 100).rounded()) : 0 }
    var spread: Int { (cells.max() ?? 0) - (cells.min() ?? 0) }
    var median: Int { cells.isEmpty ? 0 : cells.sorted()[cells.count / 2] }
    var watts: Double { abs(amps * volts) }

    var percentTone: Tone {
        if charging { return .good }
        return percent <= 20 ? .bad : percent <= 40 ? .warn : .good
    }
    var tempTone: Tone { tempC < 35 ? .good : tempC < 45 ? .warn : .bad }
    var healthTone: Tone { healthPct >= 80 ? .good : healthPct >= 70 ? .warn : .bad }
    var spreadTone: Tone { spread < 30 ? .good : spread < 100 ? .warn : .bad }
    var spreadNote: String { spread < 30 ? "Balanced" : spread < 100 ? "Slightly uneven" : "Out of balance" }
    func cellTone(_ mv: Int) -> Tone {
        let d = abs(mv - median)
        return d < 30 ? .good : d < 100 ? .warn : .bad
    }

    var thermalLabel: (String, Tone) {
        switch thermal {
        case .nominal: return ("Normal", .good)
        case .fair: return ("Warm", .warn)
        case .serious: return ("Hot", .bad)
        case .critical: return ("Critical", .bad)
        @unknown default: return ("Unknown", .neutral)
        }
    }

    /// Headline state, its colour, and an optional explanation.
    var state: (String, Tone, String?) {
        if !external { return ("On battery", percentTone, nil) }
        if fullyCharged { return ("Fully charged", .good, nil) }
        if charging { return ("Charging", .good, nil) }
        let note = (cells.max() ?? 0) >= 4340
            ? "A cell has reached its voltage limit"
            : "Charging paused by macOS"
        return ("Plugged in, not charging", .warn, note)
    }

    var detailLine: String {
        var parts: [String] = []
        if let m = minutesRemaining {
            let t = m >= 60 ? "\(m / 60)h \(m % 60)m" : "\(m)m"
            parts.append(charging ? "\(t) to full" : external ? t : "\(t) left")
        }
        if watts > 0.5 {
            parts.append(String(format: charging ? "taking %.0f W" : "drawing %.0f W", watts))
        }
        return parts.joined(separator: " · ")
    }
}

enum Battery {
    static func read() -> Snapshot {
        var s = Snapshot()
        s.thermal = ProcessInfo.processInfo.thermalState

        // Percentage and time estimate, as the menu bar shows them.
        if let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] {
            for ps in list {
                guard let d = IOPSGetPowerSourceDescription(blob, ps)?.takeUnretainedValue() as? [String: Any],
                      (d[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType else { continue }
                let cur = d[kIOPSCurrentCapacityKey] as? Int ?? 0
                let mx = d[kIOPSMaxCapacityKey] as? Int ?? 100
                s.percent = mx > 0 ? Int((Double(cur) / Double(mx) * 100).rounded()) : 0
                let isCharging = d[kIOPSIsChargingKey] as? Bool ?? false
                let t = isCharging ? d[kIOPSTimeToFullChargeKey] as? Int : d[kIOPSTimeToEmptyKey] as? Int
                if let t, t > 0 { s.minutesRemaining = t }
            }
        }

        // Detail from the battery controller itself.
        let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard svc != 0 else { return s }
        defer { IOObjectRelease(svc) }
        var props: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(svc, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let d = props?.takeRetainedValue() as? [String: Any] else { return s }

        func int(_ v: Any?) -> Int { (v as? NSNumber)?.intValue ?? 0 }
        s.available = true
        s.external = d["ExternalConnected"] as? Bool ?? false
        s.fullyCharged = d["FullyCharged"] as? Bool ?? false
        s.tempC = Double(int(d["Temperature"])) / 100
        s.amps = Double(int(d["InstantAmperage"] ?? d["Amperage"])) / 1000
        s.volts = Double(int(d["Voltage"])) / 1000
        s.cycles = int(d["CycleCount"])
        s.maxCap = int(d["AppleRawMaxCapacity"] ?? d["NominalChargeCapacity"])
        s.designCap = int(d["DesignCapacity"])
        if let bd = d["BatteryData"] as? [String: Any],
           let cv = bd["CellVoltage"] as? [NSNumber] {
            s.cells = cv.map { $0.intValue }.filter { $0 > 0 }
        }
        if let cd = d["ChargerData"] as? [String: Any] {
            s.chargingCurrent = int(cd["ChargingCurrent"])
        }
        if s.external, let ad = d["AdapterDetails"] as? [String: Any] {
            let w = int(ad["Watts"])
            if w > 0 { s.adapterWatts = w }
        }
        return s
    }
}

enum Machine {
    static func sysctl(_ name: String) -> String {
        var size = 0
        sysctlbyname(name, nil, &size, nil, 0)
        guard size > 0 else { return "" }
        var buf = [CChar](repeating: 0, count: size)
        sysctlbyname(name, &buf, &size, nil, 0)
        return String(cString: buf)
    }

    static let line: String = {
        let model = sysctl("hw.model")
        var cpu = sysctl("machdep.cpu.brand_string")
        for junk in ["(R)", "(TM)", " CPU"] { cpu = cpu.replacingOccurrences(of: junk, with: "") }
        let os = ProcessInfo.processInfo.operatingSystemVersion
        return [model, cpu, "macOS \(os.majorVersion).\(os.minorVersion)"]
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }()
}

// MARK: - State

/// How much of the island is showing.
enum Mode { case tab, pill, card }

/// Where the island lives. Docked positions can auto-hide; a free one stays put.
enum Dock: String {
    case top, left, right, free
    var onSide: Bool { self == .left || self == .right }
}

@MainActor
final class Model: ObservableObject {
    @Published var snap = Battery.read()
    @Published var mode = Mode.pill
    @Published var dock = Dock.top
    @Published var pinned = false
    @Published var autoHide = true
    var onTogglePin: () -> Void = {}
    var onToggleAutoHide: () -> Void = {}
    var onResetPosition: () -> Void = {}
    private var timer: Timer?

    init() {
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func refresh() { snap = Battery.read() }
}

// MARK: - Views

let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

struct Ring: View {
    var fraction: Double
    var tone: Tone
    var charging: Bool
    var lineWidth: CGFloat
    @State private var spin = false

    var body: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.14), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: max(0.01, min(1, fraction)))
                .stroke(tone.color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
            if charging && !reduceMotion {
                Circle()
                    .trim(from: 0, to: 0.1)
                    .stroke(Color.white.opacity(0.9), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .rotationEffect(.degrees(spin ? 270 : -90))
                    .animation(.linear(duration: 1.6).repeatForever(autoreverses: false), value: spin)
                    .onAppear { spin = true }
            }
        }
    }
}

struct CellBar: View {
    var mv: Int
    var tone: Tone
    var width: CGFloat
    var height: CGFloat
    // 3.00 V reads as empty, 4.35 V (the charge limit) as full.
    var level: Double { min(1, max(0.05, Double(mv - 3000) / 1350)) }

    var body: some View {
        ZStack(alignment: .bottom) {
            RoundedRectangle(cornerRadius: width / 3, style: .continuous).fill(Color.white.opacity(0.14))
            RoundedRectangle(cornerRadius: width / 3, style: .continuous)
                .fill(tone.color)
                .frame(height: height * level)
        }
        .frame(width: width, height: height)
    }
}

struct Chip: View {
    var label: String
    var value: String
    var tone: Tone

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.system(size: 9, weight: .medium)).foregroundColor(.white.opacity(0.5))
            HStack(spacing: 5) {
                Circle().fill(tone.color).frame(width: 6, height: 6)
                Text(value).font(.system(size: 12, weight: .semibold, design: .rounded)).monospacedDigit()
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.08)))
    }
}

struct Collapsed: View {
    var s: Snapshot

    var body: some View {
        HStack(spacing: 8) {
            Ring(fraction: Double(s.percent) / 100, tone: s.percentTone, charging: s.charging, lineWidth: 3)
                .frame(width: 15, height: 15)
            Text("\(s.percent)%").font(.system(size: 13, weight: .semibold, design: .rounded)).monospacedDigit()
            if s.charging {
                Image(systemName: "bolt.fill").font(.system(size: 10)).foregroundColor(Tone.good.color)
            } else if s.state.1 == .warn && s.external {
                Image(systemName: "pause.fill").font(.system(size: 9)).foregroundColor(Tone.warn.color)
            }
            Spacer(minLength: 6)
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(Array(s.cells.enumerated()), id: \.offset) { _, mv in
                    CellBar(mv: mv, tone: s.cellTone(mv), width: 4, height: 14)
                }
            }
            Text(String(format: "%.0f°", s.tempC))
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundColor(s.tempTone.color)
        }
        .padding(.horizontal, 14)
    }
}

/// The pill turned to run along a side edge.
struct CollapsedSide: View {
    var s: Snapshot

    var body: some View {
        VStack(spacing: 7) {
            Ring(fraction: Double(s.percent) / 100, tone: s.percentTone, charging: s.charging, lineWidth: 3)
                .frame(width: 18, height: 18)
            Text("\(s.percent)%").font(.system(size: 12, weight: .semibold, design: .rounded)).monospacedDigit()
                .lineLimit(1).fixedSize()
            if s.charging {
                Image(systemName: "bolt.fill").font(.system(size: 10)).foregroundColor(Tone.good.color)
            } else if s.state.1 == .warn && s.external {
                Image(systemName: "pause.fill").font(.system(size: 9)).foregroundColor(Tone.warn.color)
            }
            Spacer(minLength: 0)
            HStack(alignment: .bottom, spacing: 3) {
                ForEach(Array(s.cells.enumerated()), id: \.offset) { _, mv in
                    CellBar(mv: mv, tone: s.cellTone(mv), width: 5, height: 22)
                }
            }
            Text(String(format: "%.0f°", s.tempC))
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundColor(s.tempTone.color)
        }
        .padding(.vertical, 13)
    }
}

struct Expanded: View {
    var s: Snapshot
    var pinned: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                ZStack {
                    Ring(fraction: Double(s.percent) / 100, tone: s.percentTone, charging: s.charging, lineWidth: 6)
                    VStack(spacing: 0) {
                        if s.charging {
                            Image(systemName: "bolt.fill").font(.system(size: 10)).foregroundColor(Tone.good.color)
                        }
                        Text("\(s.percent)%").font(.system(size: 17, weight: .bold, design: .rounded)).monospacedDigit()
                    }
                }
                .frame(width: 62, height: 62)

                VStack(alignment: .leading, spacing: 3) {
                    Text(s.state.0).font(.system(size: 15, weight: .semibold)).foregroundColor(s.state.1.color)
                    if let note = s.state.2 {
                        Text(note).font(.system(size: 11)).foregroundColor(.white.opacity(0.65))
                    }
                    if !s.detailLine.isEmpty {
                        Text(s.detailLine).font(.system(size: 11)).foregroundColor(.white.opacity(0.65))
                    }
                    if let w = s.adapterWatts {
                        Text("Charger \(w) W").font(.system(size: 11)).foregroundColor(.white.opacity(0.65))
                    }
                }
                Spacer()
                if pinned {
                    Image(systemName: "pin.fill").font(.system(size: 10)).foregroundColor(.white.opacity(0.4))
                        .frame(maxHeight: .infinity, alignment: .top)
                }
            }
            .frame(height: 62)

            HStack(alignment: .bottom, spacing: 14) {
                ForEach(Array(s.cells.enumerated()), id: \.offset) { i, mv in
                    VStack(spacing: 4) {
                        CellBar(mv: mv, tone: s.cellTone(mv), width: 16, height: 44)
                        Text(String(format: "%.2f V", Double(mv) / 1000))
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                        Text("Cell \(i + 1)").font(.system(size: 9)).foregroundColor(.white.opacity(0.5))
                    }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Cell spread").font(.system(size: 10)).foregroundColor(.white.opacity(0.5))
                    Text("\(s.spread) mV").font(.system(size: 16, weight: .semibold, design: .rounded))
                        .foregroundColor(s.spreadTone.color)
                    Text(s.spreadNote).font(.system(size: 10)).foregroundColor(.white.opacity(0.65))
                }
                .padding(.leading, 6)
                Spacer()
            }

            HStack(spacing: 8) {
                Chip(label: "Temperature", value: String(format: "%.1f °C", s.tempC), tone: s.tempTone)
                Chip(label: "Health", value: "\(s.healthPct)%", tone: s.healthTone)
                Chip(label: "Cycles", value: "\(s.cycles)", tone: .neutral)
                Chip(label: "Machine", value: s.thermalLabel.0, tone: s.thermalLabel.1)
            }

            Text(Machine.line)
                .font(.system(size: 10))
                .foregroundColor(.white.opacity(0.45))
                .lineLimit(1)
        }
        .padding(16)
    }
}

/// What stays visible while tucked away: a thin bar filled to the charge level.
struct EdgeTab: View {
    var s: Snapshot
    var vertical: Bool

    var body: some View {
        GeometryReader { g in
            let f = max(0.05, min(1, CGFloat(s.percent) / 100))
            ZStack(alignment: vertical ? .bottom : .leading) {
                Capsule().fill(Color.white.opacity(0.2))
                Capsule().fill(s.percentTone.color)
                    .frame(width: vertical ? nil : g.size.width * f,
                           height: vertical ? g.size.height * f : nil)
            }
        }
        .padding(2)
    }
}

struct IslandView: View {
    @ObservedObject var model: Model

    var body: some View {
        let s = model.snap
        ZStack {
            RoundedRectangle(cornerRadius: model.mode == .card ? 26 : model.mode == .pill ? 16 : 4, style: .continuous).fill(Color.black)
            if model.mode == .tab {
                EdgeTab(s: s, vertical: model.dock.onSide).transition(.opacity)
            } else if !s.available {
                Text("No battery found").font(.system(size: 12))
            } else if model.mode == .card {
                Expanded(s: s, pinned: model.pinned).transition(.opacity)
            } else if model.dock.onSide {
                CollapsedSide(s: s).transition(.opacity)
            } else {
                Collapsed(s: s).transition(.opacity)
            }
        }
        .foregroundColor(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        // Clicks and drags are handled by IslandPanel.
        .accessibilityAction { model.onTogglePin() }
        .contextMenu {
            Button(model.pinned ? "Unpin" : "Keep open") { model.onTogglePin() }
            Toggle("Auto-hide at screen edges",
                   isOn: Binding(get: { model.autoHide }, set: { _ in model.onToggleAutoHide() }))
            Button("Move to top centre") { model.onResetPosition() }
            Divider()
            Button("Quit Battery Island") { NSApp.terminate(nil) }
        }
        .animation(.easeInOut(duration: 0.2), value: model.mode)
    }
}

// MARK: - Window

final class IslandPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    var onClick: () -> Void = {}
    var onDragStart: () -> Void = {}
    var onDragMove: () -> Void = {}
    var onDragEnd: () -> Void = {}
    var mouse: () -> NSPoint = { NSEvent.mouseLocation }
    private var downAt: NSPoint?
    private var dragging = false

    /// Tells a click from a drag before SwiftUI sees either. Control-click still
    /// goes through, so it opens the context menu.
    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown where !event.modifierFlags.contains(.control):
            downAt = mouse()
            dragging = false
        case .leftMouseDragged where downAt != nil:
            let from = downAt!, now = mouse()
            if !dragging && hypot(now.x - from.x, now.y - from.y) > 4 {
                dragging = true
                onDragStart()
            }
            if dragging { onDragMove() }
        case .leftMouseUp where downAt != nil:
            let wasDrag = dragging
            downAt = nil
            dragging = false
            if wasDrag { onDragEnd() } else { onClick() }
        default:
            super.sendEvent(event)
        }
    }
}

/// Hosting view that reports hover even though this app is never active.
final class HoverHost<V: View>: NSHostingView<V> {
    var onHover: () -> Void = {}

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for a in trackingAreas where a.userInfo?["island"] != nil { removeTrackingArea(a) }
        addTrackingArea(NSTrackingArea(rect: .zero,
                                       options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self,
                                       userInfo: ["island": true]))
    }
    override func mouseEntered(with event: NSEvent) { super.mouseEntered(with: event); onHover() }
    override func mouseExited(with event: NSEvent) { super.mouseExited(with: event); onHover() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = Model()
    var panel: IslandPanel!
    var mouse: () -> NSPoint = { NSEvent.mouseLocation }
    var defaults = UserDefaults.standard

    let pillSize = NSSize(width: 220, height: 32)
    let sidePillSize = NSSize(width: 44, height: 150)
    let cardSize = NSSize(width: 400, height: 276)
    let tabLength: CGFloat = 90
    let tabThickness: CGFloat = 8
    let snapDistance: CGFloat = 40

    /// Centre of the pill in screen coordinates; nil means top centre.
    private var anchor: NSPoint?
    private var dragging = false
    /// After a drop the pointer is still over the pill. Don't open until it leaves.
    private var ignoreHover = false
    private var insideSince: Date?
    private var outsideSince: Date?
    private var ticker: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        restore()
        panel = IslandPanel(contentRect: frame(for: .pill),
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.mouse = { [weak self] in self?.mouse() ?? .zero }
        panel.onClick = { [weak self] in self?.togglePin() }
        panel.onDragStart = { [weak self] in self?.dragStart() }
        panel.onDragMove = { [weak self] in self?.dragMove() }
        panel.onDragEnd = { [weak self] in self?.dragEnd() }

        let host = HoverHost(rootView: IslandView(model: model))
        host.sizingOptions = []   // the panel sets the size, not the content
        host.onHover = { [weak self] in self?.wake() }
        panel.contentView = host
        panel.orderFrontRegardless()

        model.onTogglePin = { [weak self] in self?.togglePin() }
        model.onToggleAutoHide = { [weak self] in
            guard let self else { return }
            self.model.autoHide.toggle()
            self.save()
            self.wake()
        }
        model.onResetPosition = { [weak self] in
            guard let self else { return }
            self.model.dock = .top
            self.anchor = nil
            self.save()
            self.place()
            self.wake()
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.place(animated: false) }
        }
        wake()
    }

    // MARK: Showing and hiding

    var restingMode: Mode { model.autoHide && model.dock != .free ? .tab : .pill }

    /// Runs `tick` until the island is back at rest. The pointer position is
    /// checked directly because enter and exit events go missing while the
    /// window itself is changing size.
    func wake() {
        if ticker == nil {
            ticker = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.tick() }
            }
        }
        tick()
    }

    private func sleep() {
        ticker?.invalidate()
        ticker = nil
        insideSince = nil
        outsideSince = nil
    }

    func tick() {
        if dragging { return }
        if model.pinned {
            show(.card)
            sleep()
            return
        }
        let now = Date()
        let inside = panel.frame.insetBy(dx: -1, dy: -1).contains(mouse())
        if inside {
            outsideSince = nil
            if ignoreHover { return }
            let since = insideSince ?? now
            insideSince = since
            // A short dwell on the tab, so brushing the edge doesn't open it.
            if model.mode != .tab || now.timeIntervalSince(since) >= 0.2 { show(.card) }
        } else {
            ignoreHover = false
            insideSince = nil
            let since = outsideSince ?? now
            outsideSince = since
            let away = now.timeIntervalSince(since)
            if model.mode == .card {
                if away >= 0.4 { show(.pill) }
            } else if model.mode == restingMode {
                sleep()
            } else if model.mode == .tab {
                show(.pill)
            } else if away >= 2 {
                show(.tab)
            }
        }
    }

    private func show(_ mode: Mode) {
        guard mode != model.mode else { return }
        if mode == .card { model.refresh() }
        model.mode = mode
        place()
    }

    func togglePin() {
        model.pinned.toggle()
        ignoreHover = false
        wake()
    }

    // MARK: Dragging

    /// Shrinks to the pill, centred under the pointer, and follows it.
    private func dragStart() {
        dragging = true
        model.mode = .pill
        dragMove()
    }

    /// The pill turns upright as soon as it comes within reach of a side.
    private func dragMove() {
        model.dock = dock(at: mouse())
        let size = model.dock.onSide ? sidePillSize : pillSize
        move(to: centred(size, on: mouse()), duration: 0)
    }

    private func dragEnd() {
        let m = mouse()
        model.dock = dock(at: m)
        let r = clamp(centred(model.dock.onSide ? sidePillSize : pillSize, on: m), to: screen(at: m).visibleFrame)
        anchor = NSPoint(x: r.midX, y: r.midY)
        save()
        dragging = false
        ignoreHover = true
        place()
        wake()
    }

    /// The nearest of top, left and right if close enough, else free. Always
    /// measured with the horizontal pill, so turning it can't change the answer.
    private func dock(at p: NSPoint) -> Dock {
        let area = screen(at: p).visibleFrame
        let pill = centred(pillSize, on: p)
        let gaps: [(Dock, CGFloat)] = [(.top, area.maxY - pill.maxY),
                                       (.left, pill.minX - area.minX),
                                       (.right, area.maxX - pill.maxX)]
        let nearest = gaps.min { $0.1 < $1.1 }!
        return nearest.1 < snapDistance ? nearest.0 : .free
    }

    private func centred(_ size: NSSize, on p: NSPoint) -> NSRect {
        NSRect(x: p.x - size.width / 2, y: p.y - size.height / 2, width: size.width, height: size.height)
    }

    // MARK: Position

    private func screen(at p: NSPoint) -> NSScreen {
        NSScreen.screens.first { NSMouseInRect(p, $0.frame, false) } ?? NSScreen.screens[0]
    }

    private func clamp(_ r: NSRect, to area: NSRect) -> NSRect {
        var r = r
        r.origin.x = max(area.minX, min(r.minX, area.maxX - r.width))
        r.origin.y = max(area.minY, min(r.minY, area.maxY - r.height))
        return r
    }

    /// visibleFrame leaves out the menu bar and the Dock, so "top" is just below
    /// the menu bar. Docked frames sit flush with their edge: each size then
    /// covers the smaller ones, and the pointer stays inside as it grows.
    func frame(for mode: Mode) -> NSRect {
        guard let main = NSScreen.screens.first else { return NSRect(origin: .zero, size: pillSize) }
        let at = anchor ?? NSPoint(x: main.frame.midX, y: main.visibleFrame.maxY - pillSize.height / 2)
        let area = screen(at: at).visibleFrame
        let size: NSSize
        switch mode {
        case .card: size = cardSize
        case .pill: size = model.dock.onSide ? sidePillSize : pillSize
        case .tab: size = model.dock == .top ? NSSize(width: tabLength, height: tabThickness)
                                             : NSSize(width: tabThickness, height: tabLength)
        }
        var r = NSRect(x: at.x - size.width / 2, y: at.y - size.height / 2, width: size.width, height: size.height)
        switch model.dock {
        case .top: r.origin.y = area.maxY - size.height
        case .left: r.origin.x = area.minX
        case .right: r.origin.x = area.maxX - size.width
        case .free:
            // Grow towards the middle of the screen.
            r.origin.y = at.y > area.midY ? at.y + pillSize.height / 2 - size.height : at.y - pillSize.height / 2
        }
        return clamp(r, to: area)
    }

    private func place(animated: Bool = true) {
        move(to: frame(for: model.mode), duration: animated && !reduceMotion ? 0.25 : 0)
    }

    private func move(to target: NSRect, duration: TimeInterval) {
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = duration
            ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            panel.animator().setFrame(target, display: true)
        }
    }

    // MARK: Remembered settings

    private func save() {
        defaults.set(model.dock.rawValue, forKey: "dock")
        defaults.set(model.autoHide, forKey: "autoHide")
        if let a = anchor {
            defaults.set([Double(a.x), Double(a.y)], forKey: "anchor")
        } else {
            defaults.removeObject(forKey: "anchor")
        }
    }

    private func restore() {
        if let d = defaults.string(forKey: "dock").flatMap(Dock.init) { model.dock = d }
        if let h = defaults.object(forKey: "autoHide") as? Bool { model.autoHide = h }
        if let a = defaults.array(forKey: "anchor") as? [Double], a.count == 2 {
            anchor = NSPoint(x: a[0], y: a[1])
        }
    }
}

// MARK: - Entry point

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
