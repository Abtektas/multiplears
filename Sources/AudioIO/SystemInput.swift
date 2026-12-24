import CoreAudio

/// Bluetooth headphones play with call quality while an app uses their microphone. Macs with a
/// built-in microphone can avoid that by using it as the system input.
public enum SystemInput {
    /// Switches from a Bluetooth microphone to the built-in one. Returns the UID of the old input,
    /// or nil when nothing changed.
    public static func leaveBluetooth() -> String? {
        guard let current = selected, isBluetooth(current), let uid = try? current.readString(kAudioDevicePropertyDeviceUID),
              let builtIn = inputs().first(where: { transport($0) == kAudioDeviceTransportTypeBuiltIn }),
              select(builtIn) else { return nil }
        return uid
    }

    /// Goes back to an input that `leaveBluetooth` left, unless another one was chosen since.
    public static func restore(_ uid: String) {
        guard let current = selected, transport(current) == kAudioDeviceTransportTypeBuiltIn,
              let old = inputs().first(where: { (try? $0.readString(kAudioDevicePropertyDeviceUID)) == uid }) else { return }
        _ = select(old)
    }

    private static var selected: AudioObjectID? {
        try? AudioObjectID.system.read(kAudioHardwarePropertyDefaultInputDevice, initial: AudioObjectID(0))
    }

    private static func inputs() -> [AudioObjectID] {
        ((try? AudioObjectID.system.readIDs(kAudioHardwarePropertyDevices)) ?? []).filter {
            (try? $0.readIDs(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput))?.isEmpty == false
        }
    }

    private static func transport(_ device: AudioObjectID) -> UInt32 {
        (try? device.read(kAudioDevicePropertyTransportType, initial: UInt32(0))) ?? 0
    }

    private static func isBluetooth(_ device: AudioObjectID) -> Bool {
        [kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE].contains(transport(device))
    }

    private static func select(_ device: AudioObjectID) -> Bool {
        var address = AudioObjectID.address(kAudioHardwarePropertyDefaultInputDevice)
        var device = device
        return AudioObjectSetPropertyData(AudioObjectID.system, &address, 0, nil,
                                          UInt32(MemoryLayout<AudioObjectID>.size), &device) == noErr
    }
}
