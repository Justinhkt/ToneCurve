import AudioToolbox
import CoreAudio
import SwiftUI

enum EQMode: String, Codable, CaseIterable, Identifiable {
    case basic = "Basic", graphic = "Graphic", expert = "Parametric"
    var id: Self { self }
}

enum FilterKind: Int32, Codable, CaseIterable, Identifiable {
    case bell = 1, lowShelf, highShelf, highPass, lowPass, notch
    var id: Self { self }
    var name: String {
        switch self {
        case .bell: "Bell"
        case .lowShelf: "Low shelf"
        case .highShelf: "High shelf"
        case .highPass: "High pass"
        case .lowPass: "Low pass"
        case .notch: "Notch"
        }
    }
    var usesGain: Bool { rawValue <= 3 }
}

enum EQChannel: Int32, Codable, CaseIterable, Identifiable {
    case left = 1, right = 2, stereo = 3
    var id: Self { self }
    var name: String {
        switch self {
        case .left: "Left"
        case .right: "Right"
        case .stereo: "Stereo"
        }
    }
}

struct EQBand: Codable, Identifiable {
    var id = UUID()
    var kind: FilterKind = .bell
    var hz: Double = 1000
    var gain: Double = 0
    var q: Double = 1.414
    var channel: EQChannel = .stereo
    var enabled = true
}

struct EQSettings: Codable {
    static let frequencies: [Double] = [31.25, 62.5, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
    var mode: EQMode = .graphic
    var graphic = frequencies.map { EQBand(hz: $0) }
    var basic = [EQBand(kind: .lowShelf, hz: 120, q: 0.707), EQBand(hz: 1000, q: 0.707),
                 EQBand(kind: .highShelf, hz: 6500, q: 0.707)]
    var expert = [EQBand(hz: 125), EQBand(hz: 1000), EQBand(hz: 8000)]
    var trim = 0.0
    var balance = 0.0
    var room = 0
    var wet = 0.24

    var activeFilters: [EQBand] {
        switch mode {
        case .basic: basic
        case .graphic: graphic
        case .expert: expert
        }
    }
}

struct MixSource: Identifiable {
    let id: AudioObjectID
    let name: String
    var level = 1.0
}

struct HostedEffect: Identifiable {
    let id = UUID()
    let name: String
    let description: AudioComponentDescription

    static func installed() -> [HostedEffect] {
        var filter = AudioComponentDescription(componentType: kAudioUnitType_Effect, componentSubType: 0,
                                               componentManufacturer: 0, componentFlags: 0, componentFlagsMask: 0)
        var cursor: AudioComponent?
        var result: [HostedEffect] = []
        while let next = AudioComponentFindNext(cursor, &filter) {
            cursor = next
            var description = AudioComponentDescription()
            var name: Unmanaged<CFString>?
            guard AudioComponentGetDescription(next, &description) == noErr,
                  tone_supports_effect(description),
                  AudioComponentCopyName(next, &name) == noErr, let name else { continue }
            result.append(HostedEffect(name: name.takeRetainedValue() as String, description: description))
        }
        return result.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

struct SavedPreset: Codable, Identifiable {
    var id = UUID()
    let name: String
    let settings: EQSettings
}

@MainActor
final class Equalizer: ObservableObject {
    static let builtIns: [(String, [Double], Double)] = [
        ("Flat", Array(repeating: 0, count: 10), 0),
        ("Bass boost", [5, 5, 3, 1, 0, 0, 0, 0, 0, 0], -6),
        ("Voice clarity", [-5, -4, -3, -2, 0, 2, 4, 3, 1, 0], -5),
        ("Softer treble", [0, 0, 0, 0, 0, 0, -1, -2, -4, -5], 0)
    ]
    @Published var settings = EQSettings() {
        didSet {
            route?.update(settings)
            persist(settings, "StudioSettings")
        }
    }
    @Published private(set) var active = false
    @Published private(set) var starting = false
    @Published private(set) var status = "Bypassed"
    @Published private(set) var error: String?
    @Published private(set) var apps: [MixSource] = []
    @Published private(set) var effects: [HostedEffect] = []
    @Published private(set) var availableEffects: [HostedEffect] = []
    @Published private(set) var presets: [SavedPreset] = []
    private var route: AudioRoute?
    private var monitoring: Task<Void, Never>?
    @Published private(set) var outputRules: [String: UUID] = [:]
    @Published private(set) var appRules: [String: UUID] = [:]
    private var lastRule: UUID?
    private var assignedApps: [AudioObjectID: Double] = [:]
    private var routeApps: [AudioObjectID] = []
    var rate: Double { route?.rate ?? 48000 }

    init() {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: "StudioSettings"),
           let stored = try? JSONDecoder().decode(EQSettings.self, from: data),
           stored.basic.count == 3, stored.graphic.count == 10, stored.expert.count <= Int(ToneMaxBands) {
            settings = stored
        } else if let gains = defaults.array(forKey: "Gains") as? [Double], gains.count == 10 {
            for i in gains.indices { settings.graphic[i].gain = gains[i].isFinite ? min(12, max(-12, gains[i])) : 0 }
            let trim = defaults.double(forKey: "Trim")
            settings.trim = trim.isFinite ? min(0, max(-24, trim)) : 0
        }
        if let data = defaults.data(forKey: "StudioPresets"),
           let decoded = try? JSONDecoder().decode([SavedPreset].self, from: data) { presets = decoded }
        if let data = defaults.data(forKey: "OutputRules"),
           let decoded = try? JSONDecoder().decode([String: UUID].self, from: data) { outputRules = decoded }
        if let data = defaults.data(forKey: "AppRules"),
           let decoded = try? JSONDecoder().decode([String: UUID].self, from: data) { appRules = decoded }
    }

    func setOutputRule(_ preset: UUID?) {
        guard active else { return }
        outputRules[status] = preset
        persist(outputRules, "OutputRules")
        updateAutomaticPreset()
    }

    func setAppRule(_ name: String, _ preset: UUID?) {
        appRules[name] = preset
        persist(appRules, "AppRules")
        updateAutomaticPreset()
    }

    private func updateAutomaticPreset() {
        guard active else { return }
        let playing = AudioRoute.sources()
        let next = playing.lazy.compactMap { self.appRules[$0.name] }.first ?? outputRules[status]
        guard lastRule != next else { return }
        lastRule = next
        if let preset = presets.first(where: { $0.id == next }) { settings = preset.settings }
    }

    private func persist<T: Encodable>(_ value: T, _ key: String) {
        if let data = try? JSONEncoder().encode(value) { UserDefaults.standard.set(data, forKey: key) }
    }

    func apply(_ preset: (String, [Double], Double)) {
        var result = settings
        result.mode = .graphic
        for i in result.graphic.indices { result.graphic[i].gain = preset.1[i] }
        result.trim = preset.2
        settings = result
    }

    func moveFilter(_ id: UUID, to frequency: Double, gain: Double) {
        guard let index = settings.expert.firstIndex(where: { $0.id == id }) else { return }
        var updated = settings
        updated.expert[index].hz = frequency.rounded()
        if updated.expert[index].kind.usesGain {
            updated.expert[index].gain = (gain * 10).rounded() / 10
        }
        settings = updated
    }

    func reset() {
        var result = settings
        switch result.mode {
        case .basic: result.basic = EQSettings().basic
        case .graphic: result.graphic = EQSettings().graphic
        case .expert: result.expert = EQSettings().expert
        }
        result.trim = 0
        settings = result
    }

    func savePreset(_ name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        if let index = presets.firstIndex(where: { $0.name == name }) {
            let id = presets[index].id
            presets[index] = SavedPreset(id: id, name: name, settings: settings)
        } else {
            presets.append(SavedPreset(name: name, settings: settings))
        }
        persist(presets, "StudioPresets")
    }

    func deletePreset(_ id: UUID) {
        presets.removeAll { $0.id == id }
        outputRules = outputRules.filter { $0.value != id }
        appRules = appRules.filter { $0.value != id }
        persist(presets, "StudioPresets")
        persist(outputRules, "OutputRules")
        persist(appRules, "AppRules")
    }

    func refreshSources() {
        let detected = AudioRoute.sources()
        var updated = detected.map {
            MixSource(id: $0.id, name: $0.name, level: assignedApps[$0.id] ?? 1)
        }
        updated += apps.filter { assignedApps[$0.id] != nil && !detected.map(\.id).contains($0.id) }
        if updated.map(\.id) != apps.map(\.id) { apps = updated }
    }

    func changeLevel(_ id: AudioObjectID, _ value: Double) {
        guard let index = apps.firstIndex(where: { $0.id == id }) else { return }
        if assignedApps[id] == nil && assignedApps.count == Int(ToneMaxApps) {
            error = "The mixer supports up to \(ToneMaxApps) adjusted processes at a time."
            return
        }
        assignedApps[id] = value
        apps[index].level = value
        if active && !routeApps.contains(id) { enable(true) }
        route?.mix(apps)
    }

    func resetMixer() {
        assignedApps.removeAll()
        apps = []
        refreshSources()
        if active { enable(true) }
    }

    func refreshEffects() { availableEffects = HostedEffect.installed() }

    func addEffect(_ effect: HostedEffect) {
        guard effects.count < 4 else { return }
        let old = effects
        effects.append(HostedEffect(name: effect.name, description: effect.description))
        if active { rebuildEffects(previous: old) }
    }

    func removeEffect(_ id: UUID) {
        let old = effects
        effects.removeAll { $0.id == id }
        if active { rebuildEffects(previous: old) }
    }

    func moveEffect(_ id: UUID, _ direction: Int) {
        guard let index = effects.firstIndex(where: { $0.id == id }),
              effects.indices.contains(index + direction) else { return }
        let old = effects
        effects.swapAt(index, index + direction)
        if active { rebuildEffects(previous: old) }
    }

    private func rebuildEffects(previous: [HostedEffect]) {
        start(rollback: previous)
    }

    func spectrum() -> [Float] { route?.spectrum() ?? [] }

    func enable(_ enabled: Bool) {
        guard !starting else { return }
        if enabled {
            start()
        } else {
            stop()
            lastRule = nil
        }
    }

    private func stop() {
        monitoring?.cancel()
        monitoring = nil
        route = nil
        error = nil
        active = false
        status = "Bypassed"
    }

    private func start(rollback: [HostedEffect]? = nil, previousError: String? = nil) {
        guard !starting else { return }
        stop()
        starting = true
        status = "Starting audio…"
        let sources = apps.filter { assignedApps[$0.id] != nil }.sorted { $0.id < $1.id }
        let settings = self.settings
        let effects = self.effects
        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                Result { try AudioRoute(settings: settings, apps: sources, effects: effects) }
            }.value
            guard let self else { return }
            self.starting = false
            switch result {
            case .success(let next):
                self.route = next
                self.routeApps = sources.map(\.id)
                next.update(self.settings)
                next.mix(self.apps)
                self.active = true
                self.status = next.name
                self.error = previousError
                self.updateAutomaticPreset()
                self.monitor()
            case .failure(let failure):
                if let rollback {
                    self.effects = rollback
                    self.start(previousError: failure.localizedDescription)
                } else {
                    self.status = "Bypassed"
                    self.error = previousError ?? failure.localizedDescription
                }
            }
        }
    }

    private func monitor() {
        monitoring = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(700))
                guard !Task.isCancelled, let self,
                      let device = self.route?.device, let rate = self.route?.rate else { return }
                self.refreshSources()
                self.updateAutomaticPreset()
                if let failure = self.route?.effectError, failure != noErr {
                    self.error = "An Audio Unit was skipped after a render error (\(failure))."
                }
                if let current = try? AudioRoute.output(), current.0 == device, current.1 == rate { continue }
                self.enable(true)
                return
            }
        }
    }
}

extension Equalizer {
    func importPreset(_ text: String) throws {
        var imported: [EQBand] = []
        var preamp = 0.0
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            let fields = line.split(whereSeparator: \.isWhitespace).map(String.init)
            if fields.first == "Preamp:", fields.count >= 2, let gain = Double(fields[1]), gain.isFinite {
                preamp = min(12, max(-24, gain))
            }
            guard fields.count >= 4, fields[0] == "Filter" else { continue }
            let types: [String: FilterKind] = ["PK": .bell, "LS": .lowShelf, "LSC": .lowShelf,
                                                "HS": .highShelf, "HSC": .highShelf,
                                                "HP": .highPass, "LP": .lowPass, "NO": .notch]
            func number(_ label: String) -> Double? {
                guard let index = fields.firstIndex(of: label), fields.indices.contains(index + 1),
                      let value = Double(fields[index + 1]), value.isFinite else { return nil }
                return value
            }
            guard let kind = types[fields[3]], let hz = number("Fc"), (20...20000).contains(hz) else { continue }
            imported.append(EQBand(kind: kind, hz: hz, gain: min(24, max(-24, number("Gain") ?? 0)),
                                   q: min(20, max(0.1, number("Q") ?? 0.707)), enabled: fields[2] == "ON"))
        }
        guard !imported.isEmpty, imported.count <= Int(ToneMaxBands) else {
            throw NSError(domain: "ToneCurve", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Choose a parametric AutoEQ or Equalizer APO file containing 1–\(ToneMaxBands) supported filters."
            ])
        }
        var result = settings
        result.mode = .expert
        result.expert = imported
        result.trim = preamp
        settings = result
    }
}
