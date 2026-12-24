import AudioIO
import EngineCore
import Foundation

struct DeviceSettings: Codable, Equatable {
    /// Nil means automatic: connected Bluetooth headphones take part.
    var selected: Bool?
    /// Starts at half, so the first share is never loud.
    var gain = 0.5
    var delayMilliseconds = 0.0
}

struct SharingState: Equatable {
    struct Device: Identifiable, Equatable {
        let id: String
        let name: String
        let isBluetooth: Bool
        let isBuiltIn: Bool
        var isConnected = true
        var isSelected = false
    }

    var devices: [Device] = []
    var isSharing = false
    /// "Multiplears" is the system output, which has no volume control of its own.
    var isSystemOutput = false
    var mayLackPermission = false
    var error: String?
}

/// Owns the audio session and the "Multiplears" entry in the system sound list. Sharing runs while
/// that entry is selected, and the Share button only selects it.
///
/// All Core Audio calls run on one serial queue, so a slow Bluetooth device cannot freeze the menu.
/// The queue also guards every property, which makes the class safe to share between threads.
final class SharingController: @unchecked Sendable {
    private let queue = DispatchQueue(label: "multiplears.sharing")
    private let publish: (SharingState) -> Void
    private var state = SharingState()
    private var published: SharingState?
    private var settings: [String: DeviceSettings] = [:]
    private var isMuted = false
    private var session: Session?
    private var lock: CaptureLock?
    private var timer: DispatchSourceTimer?

    private var entry: SystemOutput?
    private var entryMembers: Set<String> = []
    private var follower = SelectionFollower()
    /// The output to go back to when sharing stops.
    private var previousOutput: String?
    /// macOS applies a new selection a moment later. Until then the old one means nothing.
    private var selectionPending = 0.0
    /// After Stop or a failed start, sharing waits until the entry is selected anew.
    private var startBlocked = false
    private var hasQuit = false
    /// The Bluetooth microphone that was the system input before sharing.
    private var previousInput: String?
    private var presentWhileSharing: Set<String> = []
    /// Seconds until sharing ends if no headphones play then. Counts down after the Mac wakes.
    private var wakeGrace: Double?

    /// `publish` is called on the main queue.
    init(publish: @escaping (SharingState) -> Void) {
        self.publish = publish
        queue.async { [self] in
            // A copy that crashed may have left its entry behind.
            if let lock = try? CaptureLock() { withExtendedLifetime(lock) { try? SystemOutput.removeLeftover() } }
            SystemOutput.observeChanges(on: self.queue) { [weak self] in self?.refresh(elapsed: 0) }
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            timer.schedule(deadline: .now(), repeating: 1, leeway: .milliseconds(100))
            timer.setEventHandler { [weak self] in self?.refresh(elapsed: 1) }
            timer.resume()
            self.timer = timer
        }
    }

    func apply(_ settings: [String: DeviceSettings], isMuted: Bool) {
        queue.async {
            let old = self.settings
            let muteChanged = self.isMuted != isMuted
            self.settings = settings
            self.isMuted = isMuted
            if muteChanged { self.session?.requestedUIDs.forEach { self.session?.setGain(uid: $0, self.gain($0)) } }
            for (uid, value) in settings where old[uid] != value {
                self.session?.setGain(uid: uid, self.gain(uid))
                self.session?.setDelay(uid: uid, seconds: value.delayMilliseconds / 1000)
            }
            self.refresh(elapsed: 0)
        }
    }

    func start() {
        queue.async {
            guard self.session == nil, let devices = try? OutputDevice.all() else { return }
            if devices.filter(self.isSelected).count < 2 {
                self.state.error = "Connect two headphones first."
            } else {
                self.startSession(devices: devices)
                // Without the entry, sharing still works. It is only missing from the sound list.
                if self.session != nil, let entry = self.entry, !entry.isSelected, (try? entry.select()) != nil {
                    self.selectionPending = 3
                }
            }
            self.refresh(elapsed: 0)
        }
    }

    func stop() {
        queue.async {
            self.endSession()
            self.refresh(elapsed: 0)
        }
    }

    /// Rebuilds the audio path after sleep. If no headphones return, sharing ends, because the Mac
    /// would otherwise stay mute for no visible reason.
    func didWake() {
        queue.asyncAfter(deadline: .now() + 2) {
            guard let session = self.session else { return }
            self.wakeGrace = 30
            do { try session.restart() } catch { self.state.error = "\(error)" }
            self.refresh(elapsed: 0)
        }
    }

    /// Blocks until other apps have their own output back. Used when the app quits.
    func stopAndWait() {
        queue.sync {
            hasQuit = true
            timer?.cancel()
            endSession()
            entry?.remove()
            entry = nil
            lock = nil
        }
    }

    private func startSession(devices: [OutputDevice]) {
        do {
            if lock == nil { lock = try CaptureLock() }
            let new = Session(kind: .system, requests: requests(from: devices), bufferSeconds: 0.06) { _ in }
            try new.start()
            session = new
            state.error = nil
        } catch {
            startBlocked = true
            state.error = "\(error)"
        }
    }

    private func endSession() {
        // The output changes first. Otherwise other apps would play through the entry for a moment.
        if let entry, entry.isSelected || selectionPending > 0 {
            startBlocked = true
            // Headphones are the fallback, so sound never moves to the speakers unasked.
            let devices = (try? OutputDevice.all()) ?? []
            let members = session?.requestedUIDs ?? entryMembers
            if let device = devices.first(where: { $0.uid == previousOutput }) ?? devices.first(where: { members.contains($0.uid) }) {
                try? SystemOutput.select(device)
            }
        }
        selectionPending = 0
        wakeGrace = nil
        session?.stop()
        session = nil
        if let previousInput { SystemInput.restore(previousInput) }
        previousInput = nil
        presentWhileSharing = []
    }

    private func refresh(elapsed: Double) {
        guard !hasQuit, let devices = try? OutputDevice.all() else { return }
        updateEntry(devices: devices)
        followSelection(devices: devices, elapsed: elapsed)
        if let session { follow(session, devices: devices, elapsed: elapsed) }
        if session == nil, entry == nil { lock = nil }

        state.devices = devices.map {
            SharingState.Device(id: $0.uid, name: $0.name, isBluetooth: $0.isBluetooth, isBuiltIn: $0.isBuiltIn,
                                isSelected: isSelected($0))
        }
        // Missing headphones stay visible, because other apps are muted while we wait for them.
        let present = Set(devices.map(\.uid))
        for device in (session?.requests ?? []).map(\.device) where !present.contains(device.uid) {
            state.devices.append(SharingState.Device(id: device.uid, name: device.name, isBluetooth: device.isBluetooth,
                                                     isBuiltIn: device.isBuiltIn, isConnected: false, isSelected: true))
        }
        state.isSharing = session != nil
        state.isSystemOutput = entry?.isSelected ?? false
        state.mayLackPermission = session?.isUnexpectedlySilent ?? false
        send()
    }

    /// Shows the entry while two headphones are ready or sharing runs.
    private func updateEntry(devices: [OutputDevice]) {
        // Audio MIDI Setup can delete the entry, and an audio server restart can take it away.
        if let entry, !entry.exists {
            endSession()
            self.entry = nil
        }
        let members = session?.requestedUIDs ?? Set(devices.filter(isSelected).map(\.uid))
        if let entry {
            if session == nil, members.count < 2 {
                entry.remove()
                self.entry = nil
            } else if members != entryMembers, !members.isEmpty, (try? entry.setMembers(members.sorted())) != nil {
                entryMembers = members
            }
        } else if members.count >= 2 {
            // The lock keeps a second copy from removing this entry.
            if lock == nil { lock = try? CaptureLock() }
            guard lock != nil else { return }
            entry = try? SystemOutput(members: members.sorted())
            entryMembers = members
        }
    }

    /// Starts and stops sharing with the choice in the system sound list.
    private func followSelection(devices: [OutputDevice], elapsed: Double) {
        guard let entry else { return }
        let selected = entry.isSelected
        selectionPending = selected ? 0 : max(0, selectionPending - elapsed)
        if !selected {
            startBlocked = false
            if session == nil { previousOutput = SystemOutput.selectedUID }
        }
        guard selectionPending == 0 else { return }
        switch follower.update(selected: selected, sharing: session != nil, wanted: session?.requestedUIDs ?? entryMembers,
                               present: Set(devices.map(\.uid)), elapsed: elapsed) {
        case .none: break
        case .start: if !startBlocked { startSession(devices: devices) }
        case .stop: endSession()
        case .reselect: try? entry.select()
        }
    }

    /// Matches the session to the selection. A selected device that disconnects stays in the
    /// session, so it resumes by itself and nothing falls back to the speakers.
    private func follow(_ session: Session, devices: [OutputDevice], elapsed: Double) {
        let current = session.requestedUIDs
        let wanted = Set((devices + session.requests.map(\.device)).filter(isSelected).map(\.uid))
        guard !wanted.isEmpty else {
            endSession()
            return
        }
        if wanted != current {
            let kept = session.requests.filter { wanted.contains($0.device.uid) }
            let added = requests(from: devices).filter { !current.contains($0.device.uid) }
            do {
                try session.setOutputs(kept + added)
                state.error = nil
            } catch {
                state.error = "\(error)"
            }
        }
        if elapsed > 0 { session.tick(elapsed: elapsed) }

        // macOS picks a headphone microphone again when a pair connects. A choice that the user makes
        // at another time stays.
        let present = Set(devices.map(\.uid)).intersection(wanted)
        if present != presentWhileSharing {
            presentWhileSharing = present
            if let left = SystemInput.leaveBluetooth(), previousInput == nil { previousInput = left }
        }

        if let grace = wakeGrace {
            // Outputs can look alive right after waking and vanish a moment later, so only the end counts.
            wakeGrace = grace - elapsed > 0 ? grace - elapsed : nil
            if wakeGrace == nil, session.playingUIDs.isEmpty { endSession() }
        }
    }

    private func gain(_ uid: String) -> Double { isMuted ? 0 : (settings[uid] ?? DeviceSettings()).gain }

    /// Headphones that connect while sharing runs do not join by themselves. The user has to pick them.
    private func isSelected(_ device: OutputDevice) -> Bool {
        settings[device.uid]?.selected ?? session?.requestedUIDs.contains(device.uid) ?? device.isBluetooth
    }

    private func requests(from devices: [OutputDevice]) -> [OutputRequest] {
        devices.compactMap { device in
            guard isSelected(device) else { return nil }
            let value = settings[device.uid] ?? DeviceSettings()
            return OutputRequest(device: device, gain: gain(device.uid), delaySeconds: value.delayMilliseconds / 1000)
        }
    }

    /// Publishing redraws the menu bar icon, so it happens only when something changed.
    private func send() {
        guard state != published else { return }
        published = state
        let state = self.state
        DispatchQueue.main.async { self.publish(state) }
    }
}
