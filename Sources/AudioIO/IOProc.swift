import CoreAudio

/// A running audio callback on one device. Stops when `stop()` is called or the object goes away.
final class IOProc {
    private let device: AudioObjectID
    private var procID: AudioDeviceIOProcID?

    /// `body` runs on the device's real-time thread. It must not allocate, lock, or block.
    init(device: AudioObjectID,
         body: @escaping (_ input: AudioBuffers, _ output: AudioBuffers) -> Void) throws {
        self.device = device
        let status = AudioDeviceCreateIOProcIDWithBlock(&procID, device, nil) { _, input, _, output, _ in
            body(AudioBuffers(UnsafeMutablePointer(mutating: input)), AudioBuffers(output))
        }
        try check(status, "Creating audio callback")
        let started = AudioDeviceStart(device, procID)
        if started != noErr {
            stop()
            throw AudioError("Starting audio device", started)
        }
    }

    func stop() {
        guard let procID else { return }
        AudioDeviceStop(device, procID)
        AudioDeviceDestroyIOProcID(device, procID)
        self.procID = nil
    }

    deinit { stop() }
}
