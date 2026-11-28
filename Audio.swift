import AppKit
import AudioToolbox
import CoreAudio
import Foundation

private struct AudioFailure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

private func check(_ status: OSStatus, _ operation: String) throws {
    guard status == noErr else { throw AudioFailure("\(operation) (Core Audio \(status)).") }
}

private func read<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                     _ fallback: T, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) throws -> T {
    var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope,
                                             mElement: kAudioObjectPropertyElementMain)
    var value = fallback
    var size = UInt32(MemoryLayout<T>.size)
    let status = withUnsafeMutablePointer(to: &value) {
        AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0)
    }
    try check(status, "Couldn’t read audio device settings")
    return value
}

final class AudioRoute {
    private static let system = AudioObjectID(kAudioObjectSystemObject)
    private var taps: [AudioObjectID] = []
    private let appIDs: [AudioObjectID]
    private var aggregate: AudioObjectID = 0
    private var io: AudioDeviceIOProcID?
    private var dsp: OpaquePointer?
    private var started = false
    let device: AudioObjectID
    let rate: Double
    let name: String

    static func output() throws -> (AudioObjectID, Double) {
        let device = try read(system, kAudioHardwarePropertyDefaultOutputDevice, AudioObjectID(0))
        guard device != 0 else { throw AudioFailure("Choose an output in System Settings → Sound.") }
        return (device, try read(device, kAudioDevicePropertyNominalSampleRate, 0.0))
    }

    struct Output: Identifiable, Equatable {
        let id: AudioObjectID
        let name: String
        let supported: Bool
    }

    static func availableOutputs() -> [Output] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                                mScope: kAudioObjectPropertyScopeGlobal,
                                                mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr,
              size >= MemoryLayout<AudioObjectID>.stride else { return [] }
        var devices = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.stride)
        let status = devices.withUnsafeMutableBytes {
            AudioObjectGetPropertyData(system, &address, 0, nil, &size, $0.baseAddress!)
        }
        guard status == noErr else { return [] }
        return devices.prefix(Int(size) / MemoryLayout<AudioObjectID>.stride).compactMap { device in
            guard let count = try? channels(device, kAudioObjectPropertyScopeOutput), count > 0,
                  let name = try? read(device, kAudioObjectPropertyName, "" as CFString) else { return nil }
            return Output(id: device, name: name as String,
                          supported: count <= 2 && !hasInput(device))
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func setOutput(_ id: AudioObjectID) throws {
        guard availableOutputs().contains(where: { $0.id == id && $0.supported }) else {
            throw AudioFailure("This device is unavailable or has an unsupported channel layout.")
        }
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                mScope: kAudioObjectPropertyScopeGlobal,
                                                mElement: kAudioObjectPropertyElementMain)
        var value = id
        try check(AudioObjectSetPropertyData(system, &address, 0, nil,
                                             UInt32(MemoryLayout<AudioObjectID>.stride), &value),
                  "Couldn’t change the Mac’s audio output")
    }

    private static func hasInput(_ device: AudioObjectID) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams,
                                                mScope: kAudioObjectPropertyScopeInput,
                                                mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr && size > 0
    }

    private static func channels(_ device: AudioObjectID, _ scope: AudioObjectPropertyScope) throws -> Int {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration,
                                                mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        try check(AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size), "Couldn’t inspect audio channels")
        guard size >= MemoryLayout<AudioBufferList>.size else { return 0 }
        let storage = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { storage.deallocate() }
        try check(AudioObjectGetPropertyData(device, &address, 0, nil, &size, storage), "Couldn’t read audio channels")
        let buffers = UnsafeMutableAudioBufferListPointer(storage.assumingMemoryBound(to: AudioBufferList.self))
        return buffers.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    init(settings: EQSettings, apps: [MixSource] = [], effects: [HostedEffect] = [], mute: Bool = true) throws {
        appIDs = apps.map(\.id)
        (device, rate) = try Self.output()
        name = try read(device, kAudioObjectPropertyName, "" as CFString) as String
        let uid = try read(device, kAudioDevicePropertyDeviceUID, "" as CFString) as String
        // Physical input streams would be placed alongside the system audio tap.
        guard !Self.hasInput(device) else {
            throw AudioFailure("Choose an output-only device, such as Mac speakers or wired headphones.")
        }
        var pid = getpid()
        var ownProcess = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
                                            mScope: kAudioObjectPropertyScopeGlobal,
                                            mElement: kAudioObjectPropertyElementMain)
        try check(AudioObjectGetPropertyData(Self.system, &address, UInt32(MemoryLayout<pid_t>.size),
                                             &pid, &size, &ownProcess), "Couldn’t identify ToneCurve’s audio process")
        guard ownProcess != 0 else { throw AudioFailure("Core Audio couldn’t identify ToneCurve’s audio process.") }

        do {
            let dryMix = CATapDescription(stereoGlobalTapButExcludeProcesses: [ownProcess] + appIDs)
            let allTaps = [dryMix] + appIDs.map { CATapDescription(stereoMixdownOfProcesses: [$0]) }
            var tapUIDs: [String] = []
            for (index, description) in allTaps.enumerated() {
                description.name = "ToneCurve Mix \(index)"
                description.isPrivate = true
                description.muteBehavior = mute ? .mutedWhenTapped : .unmuted
                var tap: AudioObjectID = 0
                try check(AudioHardwareCreateProcessTap(description, &tap), "Couldn’t create a system audio tap")
                taps.append(tap)
                tapUIDs.append(try read(tap, kAudioTapPropertyUID, "" as CFString) as String)
            }
            let configuration: [String: Any] = [
                kAudioAggregateDeviceNameKey: "ToneCurve Playback",
                kAudioAggregateDeviceUIDKey: UUID().uuidString,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceMainSubDeviceKey: uid,
                kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: uid]],
                kAudioAggregateDeviceTapListKey: tapUIDs.map { [kAudioSubTapUIDKey: $0, kAudioSubTapDriftCompensationKey: true] }
            ]
            try check(AudioHardwareCreateAggregateDevice(configuration as CFDictionary, &aggregate),
                      "Couldn’t open the selected output")
            let outputs = try Self.channels(aggregate, kAudioObjectPropertyScopeOutput)
            let inputs = try Self.channels(aggregate, kAudioObjectPropertyScopeInput)
            guard (1...2).contains(outputs), inputs == 2 * allTaps.count else {
                throw AudioFailure("This output has an unsupported channel layout. Choose a mono or stereo output.")
            }
            let aggregateRate = try read(aggregate, kAudioDevicePropertyNominalSampleRate, 0.0)
            guard aggregateRate > 0, let processor = tone_create(aggregateRate) else {
                throw AudioFailure("Couldn’t initialize the equalizer.")
            }
            dsp = processor
            tone_set_input_count(processor, Int32(allTaps.count))
            update(settings)
            mix(apps)
            for effect in effects {
                try check(tone_add_effect(processor, effect.description), "Couldn’t load \(effect.name)")
            }
            try check(AudioDeviceCreateIOProcIDWithBlock(&io, aggregate, nil) { _, input, _, output, _ in
                tone_render(processor, input, output)
            }, "Couldn’t prepare playback")
            guard let io else { throw AudioFailure("Core Audio didn’t provide a playback callback.") }
            try check(AudioDeviceStart(aggregate, io), "Couldn’t start playback. Check System Audio Recording permission")
            started = true
        } catch {
            stop()
            throw error
        }
    }

    func update(_ settings: EQSettings) {
        guard let dsp else { return }
        let filters = settings.activeFilters
        for i in 0..<Int(ToneMaxBands) {
            if i < filters.count {
                let band = filters[i]
                tone_filter(dsp, Int32(i), band.enabled ? band.kind.rawValue : 0,
                            Float(band.hz), Float(band.gain), Float(band.q), band.channel.rawValue)
            } else { tone_filter(dsp, Int32(i), 0, 0, 0, 0, 0) }
        }
        tone_controls(dsp, Float(settings.trim), Float(settings.balance),
                      Int32(settings.room), Float(settings.wet))
    }

    func mix(_ apps: [MixSource]) {
        guard let dsp else { return }
        for (index, id) in appIDs.enumerated() {
            let level = apps.first { $0.id == id }?.level ?? 1
            tone_mix(dsp, Int32(index + 1), Float(level))
        }
    }

    func spectrum() -> [Float] {
        var values = [Float](repeating: -96, count: 64)
        if let dsp { tone_spectrum(dsp, &values) }
        return values
    }

    func diagnostics() -> (UInt64, Float) {
        var callbacks: UInt64 = 0
        var peak: Float = 0
        if let dsp { tone_diagnostics(dsp, &callbacks, &peak) }
        return (callbacks, peak)
    }

    var effectError: OSStatus { dsp.map(tone_effect_error) ?? noErr }

    static func sources() -> [MixSource] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.stride)
        let status = ids.withUnsafeMutableBytes {
            AudioObjectGetPropertyData(system, &address, 0, nil, &size, $0.baseAddress!)
        }
        guard status == noErr else { return [] }
        return ids.compactMap { id in
            guard let pid = try? read(id, kAudioProcessPropertyPID, pid_t(0)), pid > 0, pid != getpid(),
                  (try? read(id, kAudioProcessPropertyIsRunningOutput, UInt32(0))) == 1 else { return nil }
            let application = NSRunningApplication(processIdentifier: pid)
            let bundle = (try? read(id, kAudioProcessPropertyBundleID, "" as CFString)) as String?
            return MixSource(id: id, name: application?.localizedName ?? (bundle.flatMap { $0.isEmpty ? nil : $0 }) ?? "Process \(pid)")
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func stop() {
        if let io {
            if started { AudioDeviceStop(aggregate, io) }
            AudioDeviceDestroyIOProcID(aggregate, io)
            self.io = nil
        }
        if aggregate != 0 { AudioHardwareDestroyAggregateDevice(aggregate); aggregate = 0 }
        for tap in taps { AudioHardwareDestroyProcessTap(tap) }
        taps.removeAll()
        if let dsp { tone_destroy(dsp); self.dsp = nil }
    }

    deinit { stop() }
}
