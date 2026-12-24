import AppKit
import SwiftUI

struct MenuView: View {
    @ObservedObject var model: AppModel
    @State private var showsOptions = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header

            if !model.mainDevices.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(model.mainDevices) { DeviceRow(model: model, device: $0) }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            if model.state.mayLackPermission { permissionHint }
            if let error = model.state.error { message(error).foregroundStyle(.red) }

            if model.state.isSharing {
                shareButton("Stop sharing").buttonStyle(.bordered)
            } else if model.canShare {
                shareButton("Share audio").buttonStyle(.borderedProminent)
            } else {
                connectHint
            }

            HStack {
                Button { showsOptions.toggle() } label: {
                    Label {
                        Text("Options")
                    } icon: {
                        Image(systemName: "chevron.right").rotationEffect(.degrees(showsOptions ? 90 : 0))
                    }
                }
                Spacer()
                Button("Quit") { NSApplication.shared.terminate(nil) }
            }
            .buttonStyle(.plain).font(.caption).foregroundStyle(.secondary)

            if showsOptions { options }
        }
        .padding(14)
        .frame(width: 300)
    }

    private var header: some View {
        HStack(spacing: 10) {
            LogoTile(size: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text("Multiplears").font(.headline)
                Text(status).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if model.isMuted {
                Button { model.setMuted(false) } label: { Image(systemName: "speaker.slash.fill") }
                    .buttonStyle(.borderless).help("Turn sound on").accessibilityLabel("Turn sound on")
            }
        }
    }

    private var status: String {
        if model.state.isSharing {
            let count = model.readyCount
            if count == 0 { return "Waiting for your headphones" }
            return model.isMuted ? "Muted" : "Sharing with \(count) \(count == 1 ? "pair" : "pairs")"
        }
        return model.canShare ? "Ready to share" : "\(model.readyCount) of 2 connected"
    }

    private func shareButton(_ title: String) -> some View {
        Button(action: model.toggleSharing) { Text(title).frame(maxWidth: .infinity) }.controlSize(.large)
    }

    private var connectHint: some View {
        VStack(alignment: .leading, spacing: 10) {
            message(model.readyCount == 0
                    ? "Connect two pairs of headphones over Bluetooth. Wear at least one earbud of each."
                    : "Connect one more pair over Bluetooth. Wear at least one of its earbuds.")
            Button { open("x-apple.systempreferences:com.apple.BluetoothSettings") } label: {
                Text("Open Bluetooth Settings").frame(maxWidth: .infinity)
            }
            .controlSize(.large)
        }
    }

    private var permissionHint: some View {
        VStack(alignment: .leading, spacing: 8) {
            message("No sound is coming from other apps. If something is playing, allow Multiplears to record system audio.")
            Button("Open Privacy Settings") {
                open("x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
            }
        }
    }

    /// Most people never need these.
    private var options: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            ForEach(model.mainDevices.filter(model.isSelected)) { device in
                let delay = model.settings(for: device.id).delayMilliseconds
                HStack {
                    Text("Delay of \(device.name)").lineLimit(1)
                    Spacer()
                    Text("\(Int(delay)) ms").monospacedDigit().foregroundStyle(.secondary)
                }
                .font(.caption)
                Slider(value: Binding(get: { delay },
                                      set: { value in model.update(device.id) { $0.delayMilliseconds = value.rounded() } }),
                       in: 0...300)
                    .controlSize(.small)
                    .accessibilityLabel("Delay of \(device.name)")
            }
            if !model.otherDevices.isEmpty {
                Text("Other outputs").font(.caption).foregroundStyle(.secondary)
                ForEach(model.otherDevices) { SelectionToggle(model: model, device: $0) }
            }
        }
    }

    private func message(_ text: String) -> some View {
        Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
    }

    private func open(_ address: String) {
        if let url = URL(string: address) { NSWorkspace.shared.open(url) }
    }
}

private struct DeviceRow: View {
    @ObservedObject var model: AppModel
    let device: SharingState.Device

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            // With two pairs there is nothing to choose.
            if model.mainDevices.count > 2 || !device.isBluetooth || !model.isSelected(device) {
                SelectionToggle(model: model, device: device)
            } else {
                DeviceLabel(device: device)
            }
            if !device.isConnected {
                Text("Disconnected. Sound resumes when it returns.").font(.caption).foregroundStyle(.secondary)
            } else if model.isSelected(device) {
                let gain = model.settings(for: device.id).gain
                HStack(spacing: 8) {
                    Slider(value: Binding(get: { gain }, set: { value in model.update(device.id) { $0.gain = value } }), in: 0...1)
                        .controlSize(.small)
                        .accessibilityLabel("Volume of \(device.name)")
                    Text(gain, format: .percent.precision(.fractionLength(0)))
                        .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                        .frame(width: 36, alignment: .trailing)
                }
            }
        }
    }
}

private struct SelectionToggle: View {
    @ObservedObject var model: AppModel
    let device: SharingState.Device

    var body: some View {
        Toggle(isOn: Binding(get: { model.isSelected(device) },
                             set: { on in model.update(device.id) { $0.selected = on } })) {
            DeviceLabel(device: device)
        }
        .toggleStyle(.checkbox)
    }
}

private struct DeviceLabel: View {
    let device: SharingState.Device

    var body: some View {
        Label(device.name, systemImage: device.isBluetooth ? "headphones" : device.isBuiltIn ? "laptopcomputer" : "hifispeaker")
            .lineLimit(1)
    }
}
