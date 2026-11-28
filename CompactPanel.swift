import CoreAudio
import SwiftUI

final class CompactState: ObservableObject {
    @Published var mixer = false
    @Published var room = false
    @Published var effects = false
    @Published var output: AudioObjectID = 0
    @Published var outputs: [AudioRoute.Output] = []
    @Published var outputError: String?
    @Published var selectedFilter: UUID?
}

struct CompactPanel: View {
    @ObservedObject var eq: Equalizer
    @ObservedObject var ui: CompactState
    let showStudio: () -> Void
    let size: CGSize

    var body: some View {
        VStack(spacing: 0) {
            header.padding(14)
            Divider()
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 10) {
                    controls
                    equalizer
                    modules
                }
                .padding(12)
                .frame(maxWidth: .infinity)
            }
            Divider()
            footer.padding(12)
        }
        .frame(width: size.width, height: size.height)
        .background(canvas)
        .preferredColorScheme(.dark)
        .tint(accent)
        .task {
            while !Task.isCancelled {
                refreshOutputs()
                if ui.mixer { eq.refreshSources() }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "waveform").font(.title3.weight(.semibold))
                .foregroundStyle(accent)
                .frame(width: 32, height: 32)
                .background(accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("ToneCurve").font(.headline)
                Text(eq.starting ? "Starting audio…" : eq.active ? "Processing system audio" : "Bypassed")
                    .font(.caption).foregroundStyle(muted)
            }
            Spacer()
            Toggle("Enable processing", isOn: Binding(get: { eq.active }, set: eq.enable))
                .labelsHidden().toggleStyle(.switch).disabled(eq.starting)
        }
    }

    private var controls: some View {
        HStack(spacing: 16) {
            Dial(label: "Preamp", value: $eq.settings.trim, range: -24...12,
                 unit: .decibels)
            Divider().frame(height: 76)
            Dial(label: "Balance", value: $eq.settings.balance, range: -1...1,
                 unit: .balance)
        }
        .modifier(CompactCard())
    }

    private var equalizer: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Equalizer").font(.headline)
                Spacer()
                Menu("Presets") {
                    ForEach(Equalizer.builtIns.indices, id: \.self) { i in
                        Button(Equalizer.builtIns[i].0) { eq.apply(Equalizer.builtIns[i]) }
                    }
                    if !eq.presets.isEmpty {
                        Divider()
                        ForEach(eq.presets) { preset in
                            Button(preset.name) { eq.settings = preset.settings }
                        }
                    }
                    Divider()
                    Button("Reset current EQ") { eq.reset() }
                }.fixedSize()
            }
            Picker("Equalizer mode", selection: $eq.settings.mode) {
                ForEach(EQMode.allCases) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden().pickerStyle(.segmented)

            switch eq.settings.mode {
            case .basic:
                HStack(spacing: 8) {
                    ForEach(Array(["Bass", "Midrange", "Treble"].enumerated()), id: \.offset) { i, name in
                        Dial(label: name, value: $eq.settings.basic[i].gain, range: -12...12, unit: .decibels)
                    }
                }
            case .graphic:
                HStack(spacing: 1) {
                    ForEach(eq.settings.graphic.indices, id: \.self) { i in
                        Fader(label: frequencyLabel(EQSettings.frequencies[i]),
                              hz: EQSettings.frequencies[i], value: $eq.settings.graphic[i].gain)
                    }
                }
            case .expert:
                FrequencyGraph(bands: eq.settings.expert, rate: eq.rate, spectrum: [],
                               editable: true, selected: ui.selectedFilter) { id, hz, gain in
                    eq.moveFilter(id, to: hz, gain: gain)
                    ui.selectedFilter = id
                }
                .frame(height: 118)
                Button("Edit parametric filters in Studio", action: showStudio)
                    .buttonStyle(.link)
            }
        }
        .modifier(CompactCard())
    }

    private var modules: some View {
        VStack(spacing: 4) {
            DisclosureGroup(isExpanded: $ui.mixer) {
                VStack(alignment: .leading, spacing: 8) {
                    if eq.apps.isEmpty {
                        Text("Play audio in an app to see it here.").foregroundStyle(muted)
                    }
                    ForEach(eq.apps) { app in
                        HStack {
                            Text(app.name).lineLimit(1).frame(width: 116, alignment: .leading)
                            Slider(value: Binding(get: {
                                eq.apps.first(where: { $0.id == app.id })?.level ?? 1
                            }, set: { eq.changeLevel(app.id, $0) }), in: 0...1.5, step: 0.01) {
                                Text("\(app.name) volume")
                            }.labelsHidden()
                            Text(app.level.formatted(.percent.precision(.fractionLength(0)))).monospacedDigit()
                                .frame(width: 42, alignment: .trailing)
                        }
                    }
                }.padding(.vertical, 8)
            } label: { Label("App mixer", systemImage: "slider.vertical.3") }
            .onChange(of: ui.mixer) { _, expanded in if expanded { eq.refreshSources() } }
            Divider()

            DisclosureGroup(isExpanded: $ui.room) {
                VStack(spacing: 10) {
                    Picker("Environment", selection: $eq.settings.room) {
                        Text("Off").tag(0)
                        Text("Studio").tag(1)
                        Text("Room").tag(2)
                        Text("Hall").tag(3)
                    }.labelsHidden().pickerStyle(.segmented)
                    Slider(value: $eq.settings.wet, in: 0...1) { Text("Wet mix") }
                        .disabled(eq.settings.room == 0)
                }.padding(.vertical, 8)
            } label: { Label("Room simulation", systemImage: "dot.radiowaves.left.and.right") }
            Divider()

            DisclosureGroup(isExpanded: $ui.effects) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(eq.effects) { effect in
                        HStack {
                            Text(effect.name).lineLimit(1)
                            Spacer()
                            Button {
                                eq.removeEffect(effect.id)
                            } label: { Image(systemName: "minus.circle") }
                                .accessibilityLabel("Remove \(effect.name)")
                        }
                    }
                    Menu("Add Audio Unit") {
                        if eq.availableEffects.isEmpty { Text("No compatible effects found") }
                        ForEach(eq.availableEffects) { effect in
                            Button(effect.name) { eq.addEffect(effect) }
                        }
                    }.disabled(eq.effects.count >= 4)
                }.padding(.vertical, 8)
            } label: { Label("Audio Units", systemImage: "waveform.path") }
            .onChange(of: ui.effects) { _, expanded in if expanded { eq.refreshEffects() } }
        }
        .modifier(CompactCard())
        .disabled(eq.starting)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let error = ui.outputError ?? eq.error {
                Label(error, systemImage: "exclamationmark.circle")
                    .font(.caption).foregroundStyle(.orange).lineLimit(2)
            }
            HStack {
                Image(systemName: "speaker.wave.2").foregroundStyle(accent).accessibilityHidden(true)
                Menu {
                    if ui.outputs.isEmpty { Text("No audio outputs found") }
                    ForEach(ui.outputs) { item in
                        Button {
                            selectOutput(item.id)
                        } label: {
                            if ui.output == item.id { Label(item.name, systemImage: "checkmark") }
                            else { Text(item.supported ? item.name : item.name + " (unsupported)") }
                        }.disabled(!item.supported || ui.output == item.id)
                    }
                } label: {
                    Text(ui.outputs.first { $0.id == ui.output }?.name ?? "System output")
                        .lineLimit(1)
                }
                .accessibilityLabel("Mac audio output")
                .accessibilityValue(ui.outputs.first { $0.id == ui.output }?.name ?? "Unknown")
                .disabled(eq.starting)
                Spacer()
                Button("Open Studio", action: showStudio)
                Menu {
                    Button("Quit ToneCurve") { NSApplication.shared.terminate(nil) }
                } label: { Image(systemName: "ellipsis.circle") }
                    .fixedSize().accessibilityLabel("ToneCurve actions")
            }
        }
    }

    private func refreshOutputs() {
        let available = AudioRoute.availableOutputs()
        let current = (try? AudioRoute.output().0) ?? 0
        if available != ui.outputs { ui.outputs = available }
        if current != ui.output { ui.output = current }
    }

    private func selectOutput(_ id: AudioObjectID) {
        do {
            try AudioRoute.setOutput(id)
            ui.outputError = nil
            refreshOutputs()
        } catch { ui.outputError = error.localizedDescription }
    }
}

private struct CompactCard: ViewModifier {
    func body(content: Content) -> some View {
        content.padding(12).frame(maxWidth: .infinity)
            .background(panel, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.08)))
    }
}

private struct Dial: View {
    enum Unit { case decibels, balance }
    let label: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let unit: Unit
    @FocusState private var focused: Bool

    var body: some View {
        let fraction = (value - range.lowerBound) / (range.upperBound - range.lowerBound)
        let angle = Angle.degrees(-135 + 270 * fraction)
        VStack(spacing: 4) {
            Text(label).font(.caption.weight(.medium)).foregroundStyle(muted)
            ZStack {
                Circle().trim(from: 0, to: 0.75)
                    .stroke(.white.opacity(0.14), style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .rotationEffect(.degrees(135))
                Circle().trim(from: 0, to: fraction * 0.75)
                    .stroke(accent, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .rotationEffect(.degrees(135))
                Circle().fill(canvas).padding(7)
                Capsule().fill(accent).frame(width: 2, height: 9)
                    .offset(y: -11).rotationEffect(angle)
            }
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { event in
                let dx = event.location.x - 22
                let dy = event.location.y - 22
                guard hypot(dx, dy) > 3 else { return }
                let angle = atan2(dx, -dy) * 180 / .pi
                let fraction = min(1, max(0, (angle + 135) / 270))
                set(range.lowerBound + fraction * (range.upperBound - range.lowerBound))
            })
            .focusable().focused($focused)
            .overlay(Circle().strokeBorder(accent, lineWidth: focused ? 1 : 0).padding(-4))
            .onMoveCommand { direction in
                switch direction {
                case .up, .right: set(value + step)
                case .down, .left: set(value - step)
                @unknown default: break
                }
            }
            .accessibilityRepresentation {
                Slider(value: $value, in: range, step: step) { Text(label) }
                    .accessibilityValue(readout)
            }
            Text(readout).font(.caption.monospacedDigit())
        }
        .frame(maxWidth: .infinity)
    }

    private var step: Double { unit == .decibels ? 0.5 : 0.01 }
    private var readout: String {
        if unit == .decibels {
            return value.formatted(.number.precision(.fractionLength(1)).sign(strategy: .always(includingZero: false))) + " dB"
        }
        if abs(value) < 0.005 { return "Center" }
        return "\(value < 0 ? "L" : "R") \(Int((abs(value) * 100).rounded()))%"
    }
    private func set(_ proposed: Double) {
        value = min(range.upperBound, max(range.lowerBound, (proposed / step).rounded() * step))
    }
}

private struct Fader: View {
    let label: String
    let hz: Double
    @Binding var value: Double

    var body: some View {
        VStack(spacing: 4) {
            Text(label).font(.system(size: 10, weight: .medium, design: .monospaced)).foregroundStyle(muted)
            Slider(value: $value, in: -12...12, step: 0.5) {
                Text("\(Int(hz.rounded())) hertz gain")
            }.labelsHidden()
                .frame(width: 98)
                .rotationEffect(.degrees(-90))
                .frame(width: 33, height: 102)
                .accessibilityValue("\(value.formatted()) decibels")
            Text(value.formatted(.number.precision(.fractionLength(1)).sign(strategy: .always(includingZero: false))))
                .font(.system(size: 10, design: .monospaced))
        }.frame(maxWidth: .infinity)
    }
}
