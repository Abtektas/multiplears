import AppKit
import EngineCore

@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var state = SharingState() {
        didSet {
            let wantsKeys = state.isSharing && state.isSystemOutput
            if wantsKeys, volumeKeys == nil {
                volumeKeys = VolumeKeys { [weak self] key in MainActor.assumeIsolated { self?.pressed(key) } }
            } else if !wantsKeys {
                volumeKeys = nil
            }
            if !state.isSharing, isMuted { setMuted(false) }
        }
    }
    @Published private(set) var isMuted = false
    @Published private(set) var settings: [String: DeviceSettings]

    private var volumeKeys: VolumeKeys?
    private static let settingsKey = "deviceSettings"
    private let terminationSignal = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
    private lazy var controller = SharingController { [weak self] state in
        MainActor.assumeIsolated { self?.state = state }
    }

    init() {
        let saved = UserDefaults.standard.data(forKey: Self.settingsKey)
        settings = saved.flatMap { try? JSONDecoder().decode([String: DeviceSettings].self, from: $0) } ?? [:]
        controller.apply(settings, isMuted: false)
        // Registered here because the menu may never open when people use the sound list instead.
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil,
                                               queue: nil) { [controller] _ in controller.stopAndWait() }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil,
                                                          queue: nil) { [controller] _ in controller.didWake() }
        signal(SIGTERM, SIG_IGN)
        terminationSignal.setEventHandler { NSApplication.shared.terminate(nil) }
        terminationSignal.resume()
    }

    /// Bluetooth devices first, because sharing is mostly about headphones.
    var devices: [SharingState.Device] {
        state.devices.sorted {
            $0.isBluetooth != $1.isBluetooth ? $0.isBluetooth
                : $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    /// Headphones, and any other output that the user picked.
    var mainDevices: [SharingState.Device] { devices.filter { $0.isBluetooth || isSelected($0) } }
    var otherDevices: [SharingState.Device] { devices.filter { !$0.isBluetooth && !isSelected($0) } }
    var readyCount: Int { devices.filter { $0.isConnected && isSelected($0) }.count }
    var canShare: Bool { readyCount >= 2 }

    func isSelected(_ device: SharingState.Device) -> Bool { settings[device.id]?.selected ?? device.isSelected }

    func settings(for id: String) -> DeviceSettings { settings[id] ?? DeviceSettings() }

    func update(_ id: String, _ change: (inout DeviceSettings) -> Void) {
        var value = settings(for: id)
        change(&value)
        settings[id] = value
        save()
    }

    func setMuted(_ muted: Bool) {
        isMuted = muted
        controller.apply(settings, isMuted: muted)
    }

    private func pressed(_ key: VolumeKeys.Key) {
        if key == .mute { return setMuted(!isMuted) }
        let sharing = state.devices.filter(isSelected).map { ($0.id, settings(for: $0.id).gain) }
        for (id, gain) in VolumeStep.apply(up: key == .up, to: Dictionary(sharing, uniquingKeysWith: { a, _ in a })) {
            var value = settings(for: id)
            value.gain = gain
            settings[id] = value
        }
        isMuted = false
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: Self.settingsKey)
        }
        controller.apply(settings, isMuted: isMuted)
    }

    func toggleSharing() { state.isSharing ? controller.stop() : controller.start() }
}
