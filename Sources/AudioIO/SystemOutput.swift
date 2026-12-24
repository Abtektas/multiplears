import CoreAudio
import Foundation

/// The "Multiplears" entry in the system sound list.
///
/// It is a Multi-Output Device made of the chosen headphones, so it needs no driver. While sharing
/// runs, the tap mutes this path and the engine feeds the headphones. If the program dies, macOS
/// plays to the same headphones by itself, and nothing reaches the speakers.
public final class SystemOutput {
    static let uid = "multiplears.output"
    private let id: AudioObjectID

    /// Needs at least one connected headphone.
    public init(members: [String]) throws {
        try SystemOutput.removeLeftover()
        guard let first = members.first else { throw AudioError("The system output needs at least one device") }
        let settings: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Multiplears",
            kAudioAggregateDeviceUIDKey: SystemOutput.uid,
            kAudioAggregateDeviceIsPrivateKey: false,
            kAudioAggregateDeviceIsStackedKey: true,
            kAudioAggregateDeviceMainSubDeviceKey: first,
            kAudioAggregateDeviceSubDeviceListKey: members.map { uid -> [String: Any] in
                [kAudioSubDeviceUIDKey: uid, kAudioSubDeviceDriftCompensationKey: uid != first]
            },
        ]
        var device = AudioObjectID(kAudioObjectUnknown)
        try check(AudioHardwareCreateAggregateDevice(settings as CFDictionary, &device), "Creating the Multiplears output")
        id = device
    }

    deinit { remove() }

    /// Takes the entry out of the sound list. If it is selected, one of its headphones takes over.
    public func remove() { SystemOutput.destroy(id) }

    /// Changes the headphones behind the entry without removing it.
    public func setMembers(_ members: [String]) throws {
        var address = AudioObjectID.address(kAudioAggregateDevicePropertyFullSubDeviceList)
        var list = members as CFArray
        let status = withUnsafePointer(to: &list) {
            AudioObjectSetPropertyData(id, &address, 0, nil, UInt32(MemoryLayout<CFArray>.size), $0)
        }
        try check(status, "Changing the Multiplears output")
    }

    /// False after somebody else removed the entry, for example in Audio MIDI Setup.
    public var exists: Bool { (try? id.readString(kAudioDevicePropertyDeviceUID)) == SystemOutput.uid }

    public var isSelected: Bool { SystemOutput.selectedID == id }

    private static var selectedID: AudioObjectID? {
        try? AudioObjectID.system.read(kAudioHardwarePropertyDefaultOutputDevice, initial: AudioObjectID(0))
    }

    public func select() throws { try SystemOutput.select(id) }

    /// UID of the output that is selected in the system sound list now.
    public static var selectedUID: String? {
        try? selectedID?.readString(kAudioDevicePropertyDeviceUID)
    }

    /// Selects a real device in the system sound list.
    public static func select(_ device: OutputDevice) throws { try select(device.id) }

    private static func select(_ id: AudioObjectID) throws {
        var address = AudioObjectID.address(kAudioHardwarePropertyDefaultOutputDevice)
        var device = id
        try check(AudioObjectSetPropertyData(AudioObjectID.system, &address, 0, nil,
                                             UInt32(MemoryLayout<AudioObjectID>.size), &device), "Changing the system output")
    }

    /// Calls `handler` on `queue` when a device comes or goes, or when another output is selected.
    /// Meant for the lifetime of the process, so there is no way to stop it.
    public static func observeChanges(on queue: DispatchQueue, handler: @escaping () -> Void) {
        for selector in [kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDevices] {
            var address = AudioObjectID.address(selector)
            AudioObjectAddPropertyListenerBlock(AudioObjectID.system, &address, queue) { _, _ in handler() }
        }
    }

    /// A public device can outlive a crashed process. Call this only while holding a `CaptureLock`,
    /// or it could remove the entry of a running copy.
    public static func removeLeftover() throws {
        for device in try AudioObjectID.system.readIDs(kAudioHardwarePropertyDevices)
        where (try? device.readString(kAudioDevicePropertyDeviceUID)) == uid {
            destroy(device)
        }
    }

    /// An entry that vanishes while it is selected gets selected by macOS as soon as it returns, and
    /// sharing would start unasked. Selecting one of its headphones first prevents that.
    private static func destroy(_ id: AudioObjectID) {
        if selectedID == id, let member = try? id.readIDs(kAudioAggregateDevicePropertyActiveSubDeviceList).first {
            try? select(member)
        }
        id.destroyOwnAggregate()
    }
}
