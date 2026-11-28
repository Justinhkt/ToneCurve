import SwiftUI
import Combine
import UniformTypeIdentifiers

let accent = Color(red: 0.43, green: 0.91, blue: 0.79)
let canvas = Color(red: 0.065, green: 0.082, blue: 0.10)
let panel = Color(red: 0.105, green: 0.13, blue: 0.155)
let muted = Color(red: 0.68, green: 0.74, blue: 0.79)

private enum Section: String, CaseIterable {
    case equalizer = "Equalizer", mixer = "App Mixer", effects = "Effects"
    var icon: String {
        switch self {
        case .equalizer: "waveform.path"
        case .mixer: "slider.vertical.3"
        case .effects: "sparkles"
        }
    }
}

private final class WindowState: ObservableObject {
    @Published var section: Section = .equalizer
    @Published var selected: UUID?
    @Published var presetPrompt = false
    @Published var presetName = ""
    @Published var importing = false
    @Published var importError: String?
    @Published var showSpectrum = true
}

struct EqualizerView: View {
    @ObservedObject var eq: Equalizer
    @StateObject private var ui = WindowState()

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            VStack(spacing: 0) {
                header
                Divider()
                ScrollView { content.padding(26).frame(maxWidth: 1040).frame(maxWidth: .infinity) }
                if let error = eq.error ?? ui.importError {
                    Label(error, systemImage: "exclamationmark.circle")
                        .font(.callout)
                        .foregroundStyle(.orange)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 26).padding(.vertical, 12)
                        .background(panel)
                }
            }
        }
        .frame(minWidth: 855, minHeight: 610)
        .background(canvas)
        .preferredColorScheme(.dark)
        .tint(accent)
        .alert("Save preset", isPresented: $ui.presetPrompt) {
            TextField("Preset name", text: $ui.presetName)
            Button("Cancel", role: .cancel) {}
            Button("Save") { eq.savePreset(ui.presetName) }
        } message: { Text("Save the current equalizer, preamp, balance, and room settings.") }
        .fileImporter(isPresented: $ui.importing, allowedContentTypes: [.plainText]) { result in
            do {
                let url = try result.get()
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                try eq.importPreset(String(contentsOf: url, encoding: .utf8))
                ui.importError = nil
            } catch { ui.importError = error.localizedDescription }
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "waveform").font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(accent).accessibilityHidden(true)
                Text("ToneCurve").font(.system(size: 19, weight: .semibold))
            }
            .padding(.bottom, 25)
            ForEach(Section.allCases, id: \.self) { item in
                Button {
                    ui.section = item
                    if item == .mixer { eq.refreshSources() }
                    if item == .effects { eq.refreshEffects() }
                } label: {
                    Label(item.rawValue, systemImage: item.icon)
                        .font(.system(size: 13, weight: ui.section == item ? .semibold : .medium))
                        .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                        .padding(.horizontal, 10)
                        .background(ui.section == item ? accent.opacity(0.12) : .clear,
                                    in: RoundedRectangle(cornerRadius: 8))
                        .foregroundStyle(ui.section == item ? accent : muted)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(ui.section == item ? .isSelected : [])
            }
            Spacer()
            Text("OUTPUT").font(.system(size: 10, weight: .semibold, design: .monospaced)).foregroundStyle(muted)
            Label(eq.status, systemImage: eq.active ? "speaker.wave.2" : "speaker.slash")
                .font(.callout).lineLimit(2).foregroundStyle(eq.active ? accent : muted)
            if eq.active { Text("\(Int(eq.rate)) Hz").font(.caption.monospacedDigit()).foregroundStyle(muted) }
        }
        .padding(17)
        .frame(width: 182)
        .frame(maxHeight: .infinity)
        .background(panel)
    }

    private var header: some View {
        HStack(spacing: 16) {
            Text(ui.section.rawValue).font(.system(size: 27, weight: .semibold))
            Spacer()
            Toggle("Enable processing", isOn: Binding(get: { eq.active }, set: eq.enable))
                .toggleStyle(.switch).disabled(eq.starting)
        }
        .padding(.horizontal, 26)
        .padding(.vertical, 19)
    }

    @ViewBuilder private var content: some View {
        switch ui.section {
        case .equalizer: equalizer
        case .mixer: mixer.disabled(eq.starting)
        case .effects: effects.disabled(eq.starting)
        }
    }

    private var equalizer: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Picker("Equalizer mode", selection: $eq.settings.mode) {
                    ForEach(EQMode.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 285)
                Spacer()
                Menu("Presets") {
                    ForEach(Equalizer.builtIns.indices, id: \.self) { index in
                        Button(Equalizer.builtIns[index].0) { eq.apply(Equalizer.builtIns[index]) }
                    }
                    if !eq.presets.isEmpty {
                        Divider()
                        ForEach(eq.presets) { preset in Button(preset.name) { eq.settings = preset.settings } }
                        Menu("Switch automatically") {
                            if eq.active {
                                Menu("Output: \(eq.status)") {
                                    Button("Clear rule") { eq.setOutputRule(nil) }
                                    ForEach(eq.presets) { preset in
                                        Button(preset.name) { eq.setOutputRule(preset.id) }
                                    }
                                }
                            }
                            ForEach(Array(Set(eq.apps.map(\.name)).sorted()), id: \.self) { name in
                                Menu(name) {
                                    Button("Clear rule") { eq.setAppRule(name, nil) }
                                    ForEach(eq.presets) { preset in
                                        Button(preset.name) { eq.setAppRule(name, preset.id) }
                                    }
                                }
                            }
                        }.disabled(!eq.active && eq.apps.isEmpty)
                        Menu("Delete saved preset") {
                            ForEach(eq.presets) { preset in Button(preset.name) { eq.deletePreset(preset.id) } }
                        }
                    }
                    Divider()
                    Button("Save current preset…") { ui.presetName = ""; ui.presetPrompt = true }
                    Button("Import AutoEQ / Equalizer APO…") { ui.importing = true }
                }
                .fixedSize()
                Button("Reset") { eq.reset(); ui.selected = nil }
            }

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Frequency response").font(.headline)
                    Spacer()
                    Label("Left / stereo", systemImage: "minus")
                        .foregroundStyle(accent)
                    Label("Right", systemImage: "minus").foregroundStyle(.orange)
                    Toggle("Spectrum", isOn: $ui.showSpectrum).toggleStyle(.checkbox)
                }
                .font(.caption)
                TimelineView(.periodic(from: .now, by: eq.active && ui.showSpectrum ? 0.085 : 10)) { _ in
                    FrequencyGraph(bands: eq.settings.activeFilters, rate: eq.rate,
                                   spectrum: ui.showSpectrum ? eq.spectrum() : [],
                                   editable: eq.settings.mode == .expert, selected: ui.selected) { id, hz, gain in
                        eq.moveFilter(id, to: hz, gain: gain)
                        ui.selected = id
                    }
                    .frame(height: 228)
                }
            }
            .modifier(Card())

            switch eq.settings.mode {
            case .basic:
                VStack(spacing: 8) {
                    ForEach(Array(["Bass", "Midrange", "Treble"].enumerated()), id: \.offset) { i, name in
                        level(name, value: $eq.settings.basic[i].gain, range: -12...12, suffix: "dB")
                    }
                }.modifier(Card())
            case .graphic:
                VStack(spacing: 1) {
                    ForEach(eq.settings.graphic.indices, id: \.self) { i in
                        level(frequencyLabel(EQSettings.frequencies[i]), value: $eq.settings.graphic[i].gain,
                              range: -12...12, suffix: "dB")
                    }
                }.modifier(Card())
            case .expert:
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("Filters").font(.headline)
                        Spacer()
                        Button {
                            let band = EQBand()
                            eq.settings.expert.append(band)
                            ui.selected = band.id
                        } label: { Label("Add filter", systemImage: "plus") }
                        .disabled(eq.settings.expert.count >= Int(ToneMaxBands))
                    }
                    ForEach($eq.settings.expert) { $band in
                        HStack(spacing: 10) {
                            Toggle("Enable filter", isOn: $band.enabled).labelsHidden().toggleStyle(.checkbox)
                                .accessibilityLabel("Enable \(band.kind.name) filter at \(Int(band.hz)) hertz")
                            Picker("Filter type", selection: $band.kind) {
                                ForEach(FilterKind.allCases) { Text($0.name).tag($0) }
                            }.labelsHidden().frame(width: 102)
                            Picker("Channel", selection: $band.channel) {
                                ForEach(EQChannel.allCases) { Text($0.name).tag($0) }
                            }.labelsHidden().frame(width: 76)
                            NumberControl(label: "Hz", value: $band.hz, limits: 20...20000)
                            NumberControl(label: "dB", value: $band.gain, limits: -24...24)
                                .disabled(!band.kind.usesGain)
                            NumberControl(label: "Q", value: $band.q, limits: 0.1...20)
                            Spacer(minLength: 0)
                            Button {
                                eq.settings.expert.removeAll { $0.id == band.id }
                            } label: { Image(systemName: "trash") }
                            .accessibilityLabel("Remove filter")
                        }
                        .padding(7)
                        .background(ui.selected == band.id ? accent.opacity(0.10) : .clear,
                                    in: RoundedRectangle(cornerRadius: 6))
                    }
                }.modifier(Card())
            }
            VStack(spacing: 6) {
                level("Preamp", value: $eq.settings.trim, range: -24...12, suffix: "dB")
                level("Balance", value: $eq.settings.balance, range: -1...1, suffix: "")
            }.modifier(Card())
        }
    }

    private var mixer: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Playing audio").font(.headline)
                Spacer()
                Button("Refresh") { eq.refreshSources() }
                Button("Reset levels") { eq.resetMixer() }
            }
            if eq.apps.isEmpty {
                Text("Play audio in an app to see it here.").foregroundStyle(muted).padding(.vertical, 24)
            }
            ForEach(eq.apps) { app in
                HStack {
                    Label(app.name, systemImage: "app").frame(width: 210, alignment: .leading).lineLimit(1)
                    Slider(value: Binding(
                        get: { (eq.apps.first { $0.id == app.id }?.level ?? 1) * 100 },
                        set: { eq.changeLevel(app.id, $0 / 100) }), in: 0...150, step: 1) {
                            Text("\(app.name) volume")
                        }.labelsHidden()
                    Text("\(Int((app.level * 100).rounded()))%").monospacedDigit()
                        .frame(width: 48, alignment: .trailing)
                }.frame(minHeight: 35)
            }
            if !eq.active { Text("Enable processing to apply these levels.").font(.callout).foregroundStyle(muted) }
        }.modifier(Card())
    }

    private var effects: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Room simulation").font(.headline)
                Picker("Environment", selection: $eq.settings.room) {
                    Text("Off").tag(0); Text("Studio").tag(1); Text("Room").tag(2); Text("Hall").tag(3)
                }
                .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 380)
                level("Wet mix", value: $eq.settings.wet, range: 0...1, suffix: "%")
                    .disabled(eq.settings.room == 0)
            }.modifier(Card())

            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Audio Unit chain").font(.headline)
                    Spacer()
                    Menu("Add Audio Unit") {
                        if eq.availableEffects.isEmpty { Text("No compatible effects found") }
                        ForEach(eq.availableEffects) { effect in
                            Button(effect.name) { eq.addEffect(effect) }
                        }
                    }.disabled(eq.effects.count >= 4)
                }
                if eq.effects.isEmpty { Text("Add an installed Audio Unit effect.").foregroundStyle(muted) }
                ForEach(eq.effects) { effect in
                    HStack {
                        Text(effect.name)
                        Spacer()
                        Button { eq.moveEffect(effect.id, -1) } label: { Image(systemName: "chevron.up") }
                            .disabled(eq.effects.first?.id == effect.id).accessibilityLabel("Move effect up")
                        Button { eq.moveEffect(effect.id, 1) } label: { Image(systemName: "chevron.down") }
                            .disabled(eq.effects.last?.id == effect.id).accessibilityLabel("Move effect down")
                        Button { eq.removeEffect(effect.id) } label: { Image(systemName: "trash") }
                            .accessibilityLabel("Remove \(effect.name)")
                    }
                }
            }.modifier(Card())
        }
    }

    private func level(_ name: String, value: Binding<Double>, range: ClosedRange<Double>, suffix: String) -> some View {
        let amount = value.wrappedValue
        let readout: String
        if suffix == "%" { readout = "\(Int((amount * 100).rounded()))%" }
        else if suffix.isEmpty {
            readout = abs(amount) < 0.005 ? "Center" : "\(amount < 0 ? "L" : "R") \(Int(abs(amount) * 100))"
        } else {
            readout = amount.formatted(.number.precision(.fractionLength(1)).sign(strategy: .always(includingZero: false))) + " " + suffix
        }
        return HStack(spacing: 12) {
            Text(name).foregroundStyle(muted).frame(width: 69, alignment: .leading)
            Slider(value: value, in: range, step: suffix == "dB" ? 0.5 : 0.01) { Text(name) }
                .labelsHidden().accessibilityValue(readout)
            Text(readout).monospacedDigit().frame(width: 70, alignment: .trailing)
        }.frame(minHeight: 24)
    }
}

private struct Card: ViewModifier {
    func body(content: Content) -> some View {
        content.padding(15).frame(maxWidth: .infinity, alignment: .leading)
            .background(panel, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(0.07)))
    }
}

private struct NumberControl: View {
    let label: String
    @Binding var value: Double
    let limits: ClosedRange<Double>

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption2).foregroundStyle(muted)
            TextField(label, value: Binding(get: { value }, set: {
                if $0.isFinite { value = min(limits.upperBound, max(limits.lowerBound, $0)) }
            }), format: .number.grouping(.never).precision(.fractionLength(0...2)))
            .labelsHidden().monospacedDigit()
        }.frame(width: 64)
    }
}

func frequencyLabel(_ hz: Double) -> String {
    if hz >= 1000 { return (hz / 1000).formatted(.number.precision(.fractionLength(0...1))) + "k" }
    return String(Int(hz.rounded()))
}

struct FrequencyGraph: View {
    let bands: [EQBand]
    let rate: Double
    let spectrum: [Float]
    let editable: Bool
    let selected: UUID?
    let move: (UUID, Double, Double) -> Void
    @StateObject private var gesture = DragState()

    private final class DragState: ObservableObject {
        var band: UUID?
    }

    var body: some View {
        GeometryReader { geometry in
            let width = max(geometry.size.width - 52, 1)
            let height = max(geometry.size.height - 30, 1)
            Canvas { context, _ in
                func point(_ hz: Double, _ db: Double) -> CGPoint {
                    CGPoint(x: 42 + x(hz, width), y: 8 + y(db, height))
                }
                for hz: Double in [20, 50, 100, 200, 500, 1000, 2000, 5000, 10000, 20000] {
                    let px = point(hz, 0).x
                    var line = Path()
                    line.move(to: CGPoint(x: px, y: 8)); line.addLine(to: CGPoint(x: px, y: height + 8))
                    context.stroke(line, with: .color(.white.opacity(0.08)))
                    context.draw(Text(frequencyLabel(hz)).font(.system(size: 9, design: .monospaced)).foregroundStyle(muted),
                                 at: CGPoint(x: px, y: height + 20))
                }
                for db: Double in [-24, -12, 0, 12, 24] {
                    let py = point(20, db).y
                    var line = Path()
                    line.move(to: CGPoint(x: 42, y: py)); line.addLine(to: CGPoint(x: 42 + width, y: py))
                    context.stroke(line, with: .color(.white.opacity(db == 0 ? 0.25 : 0.08)))
                    context.draw(Text("\(Int(db))").font(.system(size: 9, design: .monospaced)).foregroundStyle(muted),
                                 at: CGPoint(x: 28, y: py), anchor: .trailing)
                }
                if spectrum.count > 1 {
                    var shape = Path()
                    shape.move(to: point(20, -24))
                    for (i, value) in spectrum.enumerated() {
                        let hz = 20 * pow(1000, Double(i) / Double(spectrum.count - 1))
                        shape.addLine(to: point(hz, Double(value) / 2 + 24))
                    }
                    shape.addLine(to: point(20000, -24)); shape.closeSubpath()
                    context.fill(shape, with: .color(.blue.opacity(0.23)))
                }
                for channel in [EQChannel.right, .left] {
                    if channel == .right && !bands.contains(where: { $0.enabled && $0.channel != .stereo }) { continue }
                    var line = Path()
                    let filters = bands.filter { $0.enabled && ($0.channel.rawValue & channel.rawValue) != 0 }
                    for i in 0...200 {
                        let hz = 20 * pow(1000, Double(i) / 200)
                        let db = filters.reduce(0.0) {
                            $0 + tone_response($1.kind.rawValue, $1.hz, $1.gain, $1.q, hz, rate)
                        }
                        if i == 0 { line.move(to: point(hz, db)) } else { line.addLine(to: point(hz, db)) }
                    }
                    context.stroke(line, with: .color(channel == .left ? accent : .orange), lineWidth: 2)
                }
                if editable {
                    for band in bands where band.enabled {
                        let p = point(band.hz, band.kind.usesGain ? band.gain : 0)
                        let size: CGFloat = selected == band.id ? 11 : 8
                        let dot = Path(ellipseIn: CGRect(x: p.x-size/2, y: p.y-size/2, width: size, height: size))
                        context.fill(dot, with: .color(band.channel == .right ? .orange : accent))
                        context.stroke(dot, with: .color(canvas), lineWidth: 1)
                    }
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { event in
                    guard editable else { return }
                    if gesture.band == nil {
                        gesture.band = bands.first {
                            $0.enabled && hypot(x($0.hz, width) + 42 - event.startLocation.x,
                                               y($0.kind.usesGain ? $0.gain : 0, height) + 8 - event.startLocation.y) < 13
                        }?.id
                    }
                    if let dragging = gesture.band {
                        let fraction = max(0, min(1, (event.location.x - 42) / width))
                        let gain = max(-24, min(24, 24 - 48 * (event.location.y - 8) / height))
                        move(dragging, 20 * pow(1000, fraction), gain)
                    }
                }
                .onEnded { _ in gesture.band = nil })
            .accessibilityLabel("Frequency response graph, 20 hertz to 20 kilohertz")
            .accessibilityHint(editable ? "Use the filter fields below to edit individual bands." : "")
        }
    }

    private func x(_ hz: Double, _ width: Double) -> Double { log(hz / 20) / log(1000) * width }
    private func y(_ db: Double, _ height: Double) -> Double { (24 - min(24, max(-24, db))) / 48 * height }
}

@MainActor
final class StudioController: NSObject, NSApplicationDelegate {
    let equalizer = Equalizer()
    private var studio: NSWindow?
    private var statusItem: NSStatusItem?
    private let popover = NSPopover()
    private let compact = CompactState()
    private var statusObservation: AnyCancellable?

    func applicationDidFinishLaunching(_ notification: Notification) {
        configureCompactPanel()
        showStudio()
        if CommandLine.arguments.contains("--verify-compact") {
            Task { await verifyCompactPanel() }
        }
    }

    private func configureCompactPanel() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem = item
        item.button?.target = self
        item.button?.action = #selector(toggleCompactPanel)
        item.button?.toolTip = "ToneCurve"
        updateStatusIcon(active: equalizer.active)
        statusObservation = equalizer.$active.removeDuplicates().sink { [weak self] active in
            self?.updateStatusIcon(active: active)
        }
        popover.behavior = .transient
        popover.animates = false
    }

    private func updateStatusIcon(active: Bool) {
        statusItem?.button?.image = NSImage(systemSymbolName: active ? "waveform.circle.fill" : "waveform",
                                          accessibilityDescription: "ToneCurve")
    }

    @objc func toggleCompactPanel() {
        if popover.isShown {
            popover.close()
            return
        }
        guard let button = statusItem?.button else { return }
        let available = (button.window?.screen ?? NSScreen.main)?.visibleFrame.size
        let size = CGSize(width: min(444, (available?.width ?? 460) - 16),
                          height: min(584, (available?.height ?? 608) - 24))
        popover.contentViewController = NSHostingController(rootView: CompactPanel(
            eq: equalizer, ui: compact, showStudio: showStudio, size: size))
        popover.contentSize = size
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }

    private func verifyCompactPanel() async {
        func settle() async { try? await Task.sleep(for: .milliseconds(350)) }
        func panelWindow() -> NSWindow? { popover.contentViewController?.view.window }
        func fail(_ reason: String) -> Never {
            FileHandle.standardError.write(Data((reason + "\n").utf8))
            exit(1)
        }
        await settle()
        guard let button = statusItem?.button else { fail("Missing menu-bar button.") }
        button.performClick(nil)
        await settle()
        guard popover.isShown, let window = panelWindow(), let screen = window.screen else {
            fail("The menu-bar button didn’t open the compact panel.")
        }
        let frame = window.frame
        guard let view = popover.contentViewController?.view else { fail("Missing compact controls.") }
        let visible = screen.visibleFrame.insetBy(dx: -1, dy: -1)
        let controls = window.convertToScreen(view.convert(view.bounds, to: nil))
        guard visible.contains(controls) else { fail("Compact controls are outside the display: \(controls), \(visible).") }

        func findScrollView(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView { return scroll }
            return view.subviews.lazy.compactMap(findScrollView).first
        }
        let scrollView = findScrollView(view)
        let viewport = scrollView?.contentSize.width

        for expanded in [true, false, true, false] {
            compact.mixer = expanded
            compact.room = expanded
            compact.effects = expanded
            await settle()
            guard popover.isShown, panelWindow()?.frame == frame,
                  scrollView?.contentSize.width == viewport else {
                fail("Expanding or collapsing modules moved or resized the compact panel.")
            }
        }

        button.performClick(nil)
        await settle()
        guard !popover.isShown else { fail("The menu-bar button didn’t close the compact panel.") }
        button.performClick(nil)
        await settle()
        guard popover.isShown, panelWindow()?.frame == frame else {
            fail("Reopening changed the compact panel’s frame.")
        }
        showStudio()
        await settle()
        guard !popover.isShown, studio?.isVisible == true, studio?.isKeyWindow == true else {
            fail("Studio did not come to the front.")
        }
        print("PASS: menu-bar open/close, on-screen controls, repeated expansion/collapse, stable reopen, and Studio handoff. Frame: \(frame). Viewport width: \(viewport.map { String(describing: $0) } ?? "not exposed").")
        exit(0)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showStudio()
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func showStudio() {
        popover.close()
        DispatchQueue.main.async { [weak self] in self?.presentStudio() }
    }

    private func presentStudio() {
        let window: NSWindow
        if let studio {
            window = studio
        } else {
            let size = NSSize(width: 990, height: 740)
            window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
            window.identifier = NSUserInterfaceItemIdentifier("ToneCurveStudio")
            window.title = "ToneCurve Studio"
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: EqualizerView(eq: equalizer))
            window.contentMinSize = NSSize(width: 855, height: 610)
            window.center()
            studio = window
        }
        if window.isMiniaturized { window.deminiaturize(nil) }
        NSApplication.shared.unhide(nil)
        NSApplication.shared.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
}

@main
struct ToneCurveApp {
    @MainActor static func main() {
        if CommandLine.arguments.contains("--probe-audio") {
            alarm(25)
            func report(_ line: String) {
                FileHandle.standardError.write(Data((line + "\n").utf8))
            }
            do {
                var settings = EQSettings()
                settings.trim = -90
                report("Opening Core Audio.")
                let route = try AudioRoute(settings: settings, mute: false)
                report("Core Audio started on \(route.name), \(route.rate) Hz.")
                var peak: Float = 0
                for _ in 0..<150 {
                    Thread.sleep(forTimeInterval: 0.02)
                    peak = max(peak, route.diagnostics().1)
                }
                let (callbacks, _) = route.diagnostics()
                report("Playback callbacks: \(callbacks). Captured peak: \(peak).")
                exit(callbacks > 0 && peak > 0 ? 0 : 2)
            } catch {
                report(error.localizedDescription)
                exit(1)
            }
        }
        let app = NSApplication.shared
        let studio = StudioController()
        app.setActivationPolicy(.regular)
        let mainMenu = NSMenu()
        let application = NSMenuItem()
        mainMenu.addItem(application)
        let applicationMenu = NSMenu()
        applicationMenu.addItem(withTitle: "Quit ToneCurve", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        application.submenu = applicationMenu
        app.mainMenu = mainMenu
        app.delegate = studio
        withExtendedLifetime(studio) { app.run() }
    }
}
