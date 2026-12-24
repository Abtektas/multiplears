import CoreAudio
import EngineCore
import Foundation

public struct OutputRequest {
    public var device: OutputDevice
    public var gain: Double
    public var delaySeconds: Double

    public init(device: OutputDevice, gain: Double = 1, delaySeconds: Double = 0) {
        self.device = device
        self.gain = gain
        self.delaySeconds = delaySeconds
    }
}

/// Plays one source on several devices. Every method runs on the control thread that calls `tick`.
///
/// Capture runs from `start` to `stop` without a break, also while headphones are missing. Ending
/// it would send the other apps' audio to the Mac's own output.
public final class Session {
    private final class Output {
        var request: OutputRequest
        var ring: StereoRing?
        var channel: OutputChannel?
        var proc: IOProc?
        /// Seconds until the next attempt after a failed start, and the wait after that.
        var retryIn = 0.0
        var nextWait = Output.firstWait
        static let firstWait = 2.0
        static let longestWait = 60.0
        init(_ request: OutputRequest) { self.request = request }

        func close() {
            proc?.stop()
            proc = nil
            channel = nil
        }

        func failed() {
            close()
            retryIn = nextWait
            nextWait = min(Output.longestWait, nextWait * 2)
        }

        func resetRetry() {
            retryIn = 0
            nextWait = Output.firstWait
        }
    }

    private static let validRates = 8_000.0...384_000.0

    private let kind: SourceKind
    private let bufferSeconds: Double
    private let log: (String) -> Void
    private var outputs: [Output]
    /// Whether capture has been silent for a while although another app has an active output.
    /// A missing System Audio Recording permission looks like this, but so does a paused video.
    public private(set) var isUnexpectedlySilent = false
    private var capture: Capture?
    private var watch = SilenceWatch()

    public init(kind: SourceKind, requests: [OutputRequest], bufferSeconds: Double, log: @escaping (String) -> Void) {
        self.kind = kind
        self.bufferSeconds = bufferSeconds
        self.log = log
        outputs = requests.map(Output.init)
    }

    public func start() throws {
        do {
            try replaceCapture()
            var firstError: Error?
            for output in outputs {
                if let error = connect(output) { firstError = firstError ?? error }
            }
            if let firstError, outputs.allSatisfy({ $0.proc == nil }) { throw firstError }
        } catch {
            stop()
            throw error
        }
    }

    public func stop() {
        // Capture goes first so that other apps get their own output back at once.
        capture?.stop()
        capture = nil
        outputs.forEach { $0.close() }
    }

    /// Changes the set of devices during playback. Other apps stay muted meanwhile.
    /// If it fails, playback goes on with the old set.
    public func setOutputs(_ requests: [OutputRequest]) throws {
        let old = outputs
        outputs = requests.map(Output.init)
        do { try replaceCapture() } catch {
            outputs = old
            throw error
        }
        old.forEach { $0.close() }
        for output in outputs { _ = connect(output) }
    }

    /// Rebuilds capture and all outputs. Audio callbacks may not come back by themselves after sleep.
    public func restart() throws { try setOutputs(requests) }

    /// UIDs of the devices that play right now.
    public var playingUIDs: Set<String> {
        Set(outputs.filter { $0.proc != nil }.map(\.request.device.uid))
    }

    /// Current devices and settings, also of missing devices.
    public var requests: [OutputRequest] { outputs.map(\.request) }

    /// UIDs of all devices in the session, also those that are missing.
    public var requestedUIDs: Set<String> { Set(outputs.map(\.request.device.uid)) }

    public func setGain(uid: String, _ value: Double) {
        if let index = outputs.firstIndex(where: { $0.request.device.uid == uid }) { setGain(index, value) }
    }

    public func setDelay(uid: String, seconds: Double) {
        if let index = outputs.firstIndex(where: { $0.request.device.uid == uid }) { setDelay(index, seconds: seconds) }
    }

    public func setGain(_ index: Int, _ value: Double) {
        guard outputs.indices.contains(index) else { return }
        outputs[index].request.gain = value
        outputs[index].channel?.gainValue = value
    }

    public func setDelay(_ index: Int, seconds: Double) {
        guard outputs.indices.contains(index) else { return }
        outputs[index].request.delaySeconds = seconds
        outputs[index].channel?.delaySeconds = seconds
    }

    /// Follows device changes and a stuck tap. Call it about once a second.
    public func tick(elapsed: Double) {
        guard let devices = try? OutputDevice.all() else { return }
        let present = Dictionary(devices.map { ($0.uid, $0) }, uniquingKeysWith: { a, _ in a })

        if let reason = captureProblem(present: present, elapsed: elapsed) {
            log(reason)
            do { try replaceCapture() } catch { log("Restarting capture failed, trying again: \(error)") }
        }

        for output in outputs {
            let old = output.request.device
            guard let device = present[old.uid] else {
                if output.proc != nil { log("\(old.name): disconnected, waiting for it") }
                output.close()
                output.resetRetry()
                continue
            }
            if device.id != old.id || device.sampleRate != old.sampleRate {
                output.request.device = device
                output.close()
                output.resetRetry()
            }
            output.retryIn = max(0, output.retryIn - elapsed)
            if output.proc == nil && output.retryIn == 0 {
                log("\(device.name): connecting at \(Int(device.sampleRate)) Hz")
                _ = connect(output)
            }
        }
    }

    public var status: [String] {
        outputs.enumerated().map { index, output in
            guard let channel = output.channel else { return "[\(index + 1)] \(output.request.device.name): not connected" }
            return String(format: "[%d] %@: buffer %.1f ms, clock %+.0f ppm, underruns %llu, overflows %llu",
                          index + 1, output.request.device.name, channel.bufferedSeconds * 1000, channel.correctionPPM,
                          channel.underruns.value, channel.ring.overflows.value)
        }
    }

    private func captureProblem(present: [String: OutputDevice], elapsed: Double) -> String? {
        guard let capture else { return "Capture is not running, starting it" }
        let clock = present[capture.clock.uid]
        if clock?.id != capture.clock.id || clock?.sampleRate != capture.clock.sampleRate {
            return "\(capture.clock.name): the capture clock changed, restarting capture"
        }
        guard kind == .system else { return nil }
        let silent = Double(capture.zeroFrames.value) / capture.sampleRate > 1
        if !silent { isUnexpectedlySilent = false }
        guard watch.shouldRebuild(silent: silent, otherAppsPlaying: silent && Capture.otherAppsPlaying(), elapsed: elapsed) else {
            return nil
        }
        isUnexpectedlySilent = true
        return "System audio is silent while another app has an active output, rebuilding the tap. If this repeats, check the System Audio Recording permission (see README)"
    }

    /// Starts a new capture before it ends the old one, so other apps stay muted in between.
    /// If it fails, the old capture stays. Every output needs `connect` afterwards.
    private func replaceCapture() throws {
        let new = try Capture(kind: kind, clock: OutputDevice.captureClock())
        guard Session.validRates.contains(new.sampleRate) else {
            throw AudioError("Unusable capture sample rate \(new.sampleRate)")
        }
        let rings = outputs.map { _ in OutputChannel.makeRing(sourceRate: new.sampleRate, bufferSeconds: bufferSeconds) }
        try new.start(rings: rings)
        capture?.stop()
        capture = new
        for (output, ring) in zip(outputs, rings) {
            output.close()
            output.resetRetry()
            output.ring = ring
        }
    }

    /// Opens one device without touching the others. A failure is logged and retried by `tick`.
    private func connect(_ output: Output) -> Error? {
        do {
            try open(output)
            output.resetRetry()
            return nil
        } catch {
            log("\(output.request.device.name): \(error)")
            output.failed()
            return error
        }
    }

    private func open(_ output: Output) throws {
        guard let capture, let ring = output.ring else { throw AudioError("Capture is not running") }
        let device = output.request.device
        let format = try device.id.streamFormat(kAudioObjectPropertyScopeOutput)
        guard format.isFloat32 else { throw AudioError("\(device.name) does not accept 32-bit float audio") }
        guard Session.validRates.contains(device.sampleRate) else {
            throw AudioError("\(device.name) reports an unusable sample rate \(device.sampleRate)")
        }
        // Without this, a device that returns would first play what it missed.
        ring.discardUnread()
        let channel = OutputChannel(ring: ring, sourceRate: capture.sampleRate, outputRate: device.sampleRate,
                                    bufferSeconds: bufferSeconds, gain: output.request.gain,
                                    delaySeconds: output.request.delaySeconds)
        output.channel = channel
        output.proc = try IOProc(device: device.id) { _, buffers in
            clear(buffers)
            guard let view = StereoView(buffers) else { return }
            channel.render(left: view.left, right: view.right, stride: view.stride, frames: view.frames)
        }
    }
}
