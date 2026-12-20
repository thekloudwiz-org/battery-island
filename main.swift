// Battery Island: a small floating pill at the top of the screen that shows
// battery charge, per-cell voltages, temperature and machine details.
// Hover to expand, click to keep it open, right-click to quit.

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

@MainActor
final class Model: ObservableObject {
    @Published var snap = Battery.read()
    @Published var expanded = false
    @Published var pinned = false
    var onResize: ((Bool) -> Void)?
    private var hovering = false
    private var timer: Timer?

    init() {
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func refresh() { snap = Battery.read() }

    func hover(_ inside: Bool) {
        hovering = inside
        if inside {
            setExpanded(true)
        } else if !pinned {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                guard let self, !self.hovering, !self.pinned else { return }
                self.setExpanded(false)
            }
        }
    }

    func togglePin() {
        pinned.toggle()
        setExpanded(pinned || hovering)
    }

    private func setExpanded(_ e: Bool) {
        guard e != expanded else { return }
        if e { refresh() }
        expanded = e
        onResize?(e)
    }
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

struct IslandView: View {
    @ObservedObject var model: Model

    var body: some View {
        let s = model.snap
        ZStack {
            RoundedRectangle(cornerRadius: model.expanded ? 26 : 16, style: .continuous).fill(Color.black)
            if !s.available {
                Text("No battery found").font(.system(size: 12))
            } else if model.expanded {
                Expanded(s: s, pinned: model.pinned).transition(.opacity)
            } else {
                Collapsed(s: s).transition(.opacity)
            }
        }
        .foregroundColor(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture { model.togglePin() }
        .contextMenu {
            Button(model.pinned ? "Unpin" : "Keep open") { model.togglePin() }
            Divider()
            Button("Quit Battery Island") { NSApp.terminate(nil) }
        }
        .animation(.easeInOut(duration: 0.2), value: model.expanded)
    }
}

// MARK: - Window

final class IslandPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Hosting view that reports hover even though this app is never active.
final class HoverHost<V: View>: NSHostingView<V> {
    var onHover: ((Bool) -> Void)?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for a in trackingAreas where a.userInfo?["island"] != nil { removeTrackingArea(a) }
        addTrackingArea(NSTrackingArea(rect: .zero,
                                       options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self,
                                       userInfo: ["island": true]))
    }
    override func mouseEntered(with event: NSEvent) { super.mouseEntered(with: event); onHover?(true) }
    override func mouseExited(with event: NSEvent) { super.mouseExited(with: event); onHover?(false) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = Model()
    var panel: IslandPanel!
    let collapsedSize = NSSize(width: 220, height: 32)
    let expandedSize = NSSize(width: 400, height: 276)

    func applicationDidFinishLaunching(_ notification: Notification) {
        panel = IslandPanel(contentRect: frame(for: collapsedSize),
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.hidesOnDeactivate = false

        let host = HoverHost(rootView: IslandView(model: model))
        host.onHover = { [weak self] inside in self?.model.hover(inside) }
        panel.contentView = host
        panel.orderFrontRegardless()

        model.onResize = { [weak self] e in self?.resize(expanded: e) }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.panel.setFrame(self.frame(for: self.model.expanded ? self.expandedSize : self.collapsedSize),
                                    display: true)
            }
        }
    }

    /// Top centre of the screen that holds the menu bar, just below the menu bar.
    /// visibleFrame excludes the menu bar (and the Dock), so its top edge is the
    /// bottom of the menu bar.
    func frame(for size: NSSize) -> NSRect {
        let screen = NSScreen.screens.first ?? NSScreen.main
        let f = screen?.frame ?? .zero
        let top = screen?.visibleFrame.maxY ?? f.maxY
        return NSRect(x: f.midX - size.width / 2, y: top - size.height - 6,
                      width: size.width, height: size.height)
    }

    func resize(expanded: Bool) {
        let target = frame(for: expanded ? expandedSize : collapsedSize)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = reduceMotion ? 0 : 0.25
            ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            panel.animator().setFrame(target, display: true)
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
