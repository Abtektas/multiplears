import CoreAudio
import Foundation

public struct OutputDevice {
    public let id: AudioObjectID
    public let uid: String
    public let name: String
    public let sampleRate: Double
    public let isBluetooth: Bool
    public let isBuiltIn: Bool
    let hasInput: Bool

    init(id: AudioObjectID) throws {
        self.id = id
        uid = try id.readString(kAudioDevicePropertyDeviceUID)
        // Bluetooth names come from the other device. Without this filter they could send
        // escape sequences to the terminal.
        name = OutputDevice.printable(try id.readString(kAudioObjectPropertyName))
        sampleRate = try id.read(kAudioDevicePropertyNominalSampleRate, initial: 0.0)
        let transport = try id.read(kAudioDevicePropertyTransportType, initial: UInt32(0))
        isBluetooth = transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
        isBuiltIn = transport == kAudioDeviceTransportTypeBuiltIn
        hasInput = try !id.readIDs(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput).isEmpty
    }

    /// The UID without control characters. USB devices can put their own text into it.
    public var printableUID: String { OutputDevice.printable(uid) }

    private static func printable(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }))
    }

    /// Every device that has an output stream, without the ones this project creates.
    /// Devices that vanish during the call are skipped.
    public static func all() throws -> [OutputDevice] {
        try AudioObjectID.system.readIDs(kAudioHardwarePropertyDevices).compactMap { id in
            guard let streams = try? id.readIDs(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeOutput),
                  !streams.isEmpty else { return nil }
            guard let device = try? OutputDevice(id: id), !device.uid.hasPrefix("multiplears.") else { return nil }
            return device
        }
    }

    /// Device that paces the capture. It must have no input stream, because the capture device
    /// would then deliver that microphone in place of the system audio.
    static func captureClock() throws -> OutputDevice {
        let candidates = try all().filter { !$0.hasInput }
        guard let clock = candidates.first(where: \.isBuiltIn) ?? candidates.first else {
            throw AudioError("No output device without a microphone is available to pace the capture")
        }
        return clock
    }

    /// Matches a full UID, or a part of the name when only one device has it.
    public static func find(_ query: String) throws -> OutputDevice {
        let devices = try all()
        if let exact = devices.first(where: { $0.uid == query }) { return exact }
        let matches = devices.filter { $0.name.localizedCaseInsensitiveContains(query) }
        guard matches.count < 2 else {
            throw AudioError("\"\(query)\" matches \(matches.count) devices. Use the UID from `multiplears list`")
        }
        guard let match = matches.first else { throw AudioError("No output device matches \"\(query)\"") }
        return match
    }
}
