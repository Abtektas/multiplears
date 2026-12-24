import AppKit

/// Reports the volume keys while it exists. It sees no other keys, and it does not block them for macOS.
final class VolumeKeys {
    enum Key: Int { case up = 0, down = 1, mute = 7 }

    private var monitors: [Any] = []

    init(handler: @escaping (Key) -> Void) {
        // The global monitor skips events for this app, so the open menu needs the local one.
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: .systemDefined, handler: { event in
            VolumeKeys.key(in: event).map(handler)
        }) { monitors.append(monitor) }
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: .systemDefined, handler: { event in
            VolumeKeys.key(in: event).map(handler)
            return event
        }) { monitors.append(monitor) }
    }

    deinit { monitors.forEach(NSEvent.removeMonitor) }

    /// Media keys arrive as subtype 8. Their data holds the key code, the key state and a repeat flag.
    private static func key(in event: NSEvent) -> Key? {
        guard event.type == .systemDefined, event.subtype.rawValue == 8 else { return nil }
        let isPressed = (event.data1 >> 8) & 0xFF == 0x0A
        guard isPressed, let key = Key(rawValue: (event.data1 >> 16) & 0xFFFF) else { return nil }
        // A held mute key must not switch back and forth.
        return key == .mute && event.data1 & 1 != 0 ? nil : key
    }
}
