import CoreAudio
import EngineCore
import Foundation

public enum SourceKind {
    /// Everything other apps play. Their original output is muted while capture runs.
    case system
    /// A 440 Hz test tone. Needs no permission and leaves other apps alone.
    case tone
}

/// Feeds one stereo stream into a set of rings.
final class Capture {
    let sampleRate: Double
    let clock: OutputDevice
    /// Consecutive frames in which every sample was exactly zero.
    let zeroFrames = AtomicCounter()

    private var proc: IOProc?
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var aggregate = AudioObjectID(kAudioObjectUnknown)

    /// `clock` paces the capture. The built-in output is the safest choice because it never disconnects.
    init(kind: SourceKind, clock: OutputDevice) throws {
        self.clock = clock
        switch kind {
        case .tone:
            sampleRate = clock.sampleRate
            toneDevice = clock.id
        case .system:
            toneDevice = nil
            do {
                (tap, aggregate) = try Capture.makeTap(clock: clock)
                let format = try aggregate.streamFormat(kAudioObjectPropertyScopeInput)
                guard format.isFloat32 else { throw AudioError("The system audio tap is not 32-bit float") }
                sampleRate = format.mSampleRate
            } catch {
                Capture.destroy(tap: tap, aggregate: aggregate)
                throw error
            }
        }
    }

    private let toneDevice: AudioObjectID?

    func start(rings: [StereoRing]) throws {
        let zeroFrames = self.zeroFrames
        // Reading an Array of objects checks for a bridged NSArray, which the audio thread can do without.
        let rings = ContiguousArray(rings)
        if let toneDevice {
            let maxFrames = 8192
            let tone = ToneBuffer(frames: maxFrames)
            let step = 2 * Double.pi * 440 / sampleRate
            proc = try IOProc(device: toneDevice) { _, output in
                guard let view = StereoView(output) else { return }
                clear(output)
                let frames = min(view.frames, maxFrames)
                tone.fill(frames: frames, step: step)
                for ring in rings { ring.write(left: tone.samples, right: tone.samples, stride: 1, frames: frames) }
            }
            return
        }
        proc = try IOProc(device: aggregate) { input, output in
            clear(output)
            guard let view = StereoView(input) else { return }
            var silent = true
            for i in 0..<view.frames where view.left[i * view.stride] != 0 || view.right[i * view.stride] != 0 {
                silent = false
                break
            }
            if silent { zeroFrames.add(UInt64(view.frames)) } else { zeroFrames.value = 0 }
            for ring in rings { ring.write(left: view.left, right: view.right, stride: view.stride, frames: view.frames) }
        }
    }

    func stop() {
        proc?.stop()
        proc = nil
        Capture.destroy(tap: tap, aggregate: aggregate)
        tap = AudioObjectID(kAudioObjectUnknown)
        aggregate = AudioObjectID(kAudioObjectUnknown)
    }

    deinit { stop() }

    private static func makeTap(clock: OutputDevice) throws -> (AudioObjectID, AudioObjectID) {
        // Leaving this process out prevents feedback: its own output must not be captured again.
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [try ownProcessObject()])
        description.name = "Multiplears"
        description.isPrivate = true
        // Muted for as long as the tap exists, even if reading stalls: audio meant for headphones
        // must not reach the speakers.
        description.muteBehavior = .muted

        var tap = AudioObjectID(kAudioObjectUnknown)
        try check(AudioHardwareCreateProcessTap(description, &tap), "Creating the system audio tap")

        let settings: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Multiplears Capture",
            kAudioAggregateDeviceUIDKey: "multiplears.capture.\(UUID().uuidString)",
            kAudioAggregateDeviceMainSubDeviceKey: clock.uid,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: clock.uid]],
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapUIDKey: description.uuid.uuidString,
                kAudioSubTapDriftCompensationKey: true,
            ]],
        ]
        var aggregate = AudioObjectID(kAudioObjectUnknown)
        let status = AudioHardwareCreateAggregateDevice(settings as CFDictionary, &aggregate)
        guard status == noErr else {
            destroy(tap: tap, aggregate: aggregate)
            throw AudioError("Creating the capture device", status)
        }
        return (tap, aggregate)
    }

    private static func destroy(tap: AudioObjectID, aggregate: AudioObjectID) {
        if aggregate != kAudioObjectUnknown { aggregate.destroyOwnAggregate() }
        if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap) }
    }

    static func ownProcessObject() throws -> AudioObjectID {
        var address = AudioObjectID.address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var pid = getpid()
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID.system, &address,
                                                UInt32(MemoryLayout<pid_t>.size), &pid, &size, &object)
        try check(status, "Finding this process in Core Audio")
        guard object != kAudioObjectUnknown else { throw AudioError("Core Audio does not know this process yet") }
        return object
    }

    /// Whether any other process has an output stream running.
    static func otherAppsPlaying() -> Bool {
        guard let own = try? ownProcessObject(),
              let processes = try? AudioObjectID.system.readIDs(kAudioHardwarePropertyProcessObjectList) else { return false }
        return processes.contains { process in
            process != own && ((try? process.read(kAudioProcessPropertyIsRunningOutput, initial: UInt32(0))) ?? 0) != 0
        }
    }
}

/// Preallocated tone samples, used only on the capture thread.
private final class ToneBuffer {
    let samples: UnsafeMutablePointer<Float>
    private var phase = 0.0

    init(frames: Int) {
        samples = .allocate(capacity: frames)
        samples.initialize(repeating: 0, count: frames)
    }

    deinit { samples.deallocate() }

    func fill(frames: Int, step: Double) {
        for i in 0..<frames {
            samples[i] = Float(0.2 * sin(phase))
            phase += step
        }
        phase.formTruncatingRemainder(dividingBy: 2 * .pi)
    }
}
