import AppKit
import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var model: DeviceModel

    private let labelWidth: CGFloat = 92

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            devicesSection

            Divider()
            mouseSection

            Divider()
            headsetSection

            Divider()
            footer
        }
        .padding(16)
        .frame(width: 380)
    }

    // MARK: - devices

    @ViewBuilder
    private var devicesSection: some View {
        if let m = model.mouse {
            DeviceRow(
                icon: "computermouse",
                name: "Rival 3 Wireless Gen 2",
                percentText: "\(m.battery)%",
                percent: Double(m.battery),
                charging: m.charging,
                offline: false,
                discrete: false
            )
        }
        if let h = model.headset {
            DeviceRow(
                icon: "headphones",
                name: "Arctis 7+",
                percentText: h.online ? "~\(h.battery_percent)%" : "—",
                percent: h.online ? Double(h.battery_percent) : 0,
                charging: h.charging,
                offline: !h.online,
                discrete: true
            )
            if h.online {
                ChatMixView(game: model.chatmixGame, chat: model.chatmixChat)
                    .padding(.top, 4)
            }
        }
        if model.mouse == nil && model.headset == nil {
            HStack(spacing: 8) {
                Image(systemName: "headphones")
                    .foregroundColor(.secondary)
                Text("No SteelSeries devices — check your dongles")
                    .foregroundColor(.secondary)
            }
            .padding(.vertical, 6)
        }
    }

    // MARK: - mouse

    private var mouseSection: some View {
        section("Mouse", systemImage: "computermouse") {
            row("Polling (Hz)") {
                Picker("", selection: $model.polling) {
                    ForEach(DeviceModel.pollingOptions, id: \.self) { hz in
                        Text("\(hz)").tag(hz)
                    }
                }
                .pickerStyle(.segmented)
                .onChange(of: model.polling) { _ in model.setPolling() }
            }

            row("DPI presets") {
                TextField("800:800, 1600:1600", text: $model.dpiText)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { model.applyDpi() }
                Button("Set") { model.applyDpi() }
            }
            Text("Up to 5 presets, \"X:Y\" per axis. Live only — Save writes to the mouse.")
                .font(.caption2)
                .foregroundColor(.secondary)
                .padding(.leading, labelWidth + 8)

            HStack {
                Text("Active preset: \(model.mouseDpiActive)")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Spacer()
                Button("Save to mouse") { model.saveMouse() }
            }
            .padding(.top, 2)
        }
    }

    // MARK: - headset

    private var headsetSection: some View {
        section("Headset", systemImage: "headphones") {
            row("Sidetone") {
                Slider(
                    value: $model.sidetone,
                    in: 0 ... 3,
                    step: 1
                ) { editing in
                    if !editing { model.setSidetone() }
                }
                Text(["off", "1", "2", "3"][Int(model.sidetone)])
                    .font(.callout.monospacedDigit())
                    .frame(width: 30, alignment: .trailing)
            }

            row("Sleep (min)") {
                Picker("", selection: $model.inactiveMinutes) {
                    ForEach(DeviceModel.inactiveOptions, id: \.self) { m in
                        Text("\(m)").tag(m)
                    }
                }
                .pickerStyle(.segmented)
                .onChange(of: model.inactiveMinutes) { _ in model.setInactive() }
            }

            row("Equalizer") {
                Picker("", selection: $model.eqSelection) {
                    Text("Flat").tag("flat")
                    Text("Bass").tag("bass")
                    Text("Smile").tag("smile")
                    Text("Focus").tag("focus")
                }
                .pickerStyle(.segmented)
                .onChange(of: model.eqSelection) { newValue in
                    // "custom" just deselects the picker after a custom apply
                    guard newValue != "custom" else { return }
                    model.setEqPreset(newValue)
                }
            }

            DisclosureGroup("Custom EQ (dB)", isExpanded: $model.showCustomEq) {
                VStack(spacing: 10) {
                    ForEach(0 ..< 2, id: \.self) { bandRow in
                        HStack(spacing: 6) {
                            ForEach(0 ..< 5, id: \.self) { col in
                                eqBand(index: bandRow * 5 + col)
                            }
                        }
                    }
                    HStack {
                        Spacer()
                        Button("Apply EQ") { model.applyEqCustom() }
                    }
                }
                .padding(.vertical, 4)
            }
            .font(.callout)

            if model.eqWaiting {
                HStack(spacing: 8) {
                    Image(systemName: "waveform")
                        .font(.caption)
                        .foregroundColor(.orange)
                    Text("Audio is playing — EQ applies when you pause it.")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    Spacer()
                    Button("Apply anyway") { model.applyEqNow() }
                        .controlSize(.small)
                }
            }

            Text("Writing EQ while audio streams corrupts playback on this headset (firmware limitation) — SSBar waits for a pause automatically. Power-cycle the headset to recover a broken state.")
                .font(.caption2)
                .foregroundColor(.secondary)

            HStack {
                Text("Headset changes are live — Save writes them to flash.")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                Spacer()
                Button("Save to headset") { model.saveHeadset() }
            }
            .padding(.top, 2)
        }
    }

    private func eqBand(index: Int) -> some View {
        VStack(spacing: 3) {
            Text("B\(index + 1)")
                .font(.system(size: 9, weight: .medium))
                .foregroundColor(.secondary)
            Slider(
                value: Binding(
                    get: { model.eqCustom[index] },
                    set: { model.eqCustom[index] = $0 }
                ),
                in: -12 ... 12,
                step: 0.5
            )
            .controlSize(.mini)
            Text(DeviceModel.fmtEqBand(model.eqCustom[index]))
                .font(.system(size: 9).monospacedDigit())
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - footer

    private var footer: some View {
        VStack(spacing: 10) {
            HStack {
                Toggle("Launch at login", isOn: Binding(
                    get: { model.loginItemOn },
                    set: { model.toggleLoginItem($0) }
                ))
                .controlSize(.small)
                Spacer()
                if let t = model.lastUpdated {
                    Text(Self.timeFormatter.string(from: t))
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }

            HStack(spacing: 8) {
                if let err = model.lastError {
                    Text(err)
                        .font(.caption2)
                        .foregroundColor(.red)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Spacer()
                }
                Button("Refresh") { model.refreshStatus() }
                    .controlSize(.small)
                Button("Quit") { NSApp.terminate(nil) }
                    .controlSize(.small)
            }
        }
    }

    // MARK: - building blocks

    private func section<Content: View>(
        _ title: String,
        systemImage: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: systemImage)
                .font(.caption.bold())
                .foregroundColor(.secondary)
            content()
        }
    }

    private func row<Content: View>(
        _ label: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Text(label)
                .font(.callout)
                .frame(width: labelWidth, alignment: .leading)
            content()
        }
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()
}

// MARK: - device card

struct DeviceRow: View {
    let icon: String
    let name: String
    let percentText: String
    let percent: Double
    let charging: Bool
    let offline: Bool
    let discrete: Bool

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.accentColor.opacity(0.14))
                    .frame(width: 34, height: 34)
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .medium))
            }
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(name)
                        .font(.headline)
                    if charging {
                        Image(systemName: "bolt.fill")
                            .font(.caption)
                            .foregroundColor(.green)
                    }
                    if offline {
                        Text("offline")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
                BatteryBar(percent: percent)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(percentText)
                    .font(.title3.monospacedDigit())
                if discrete {
                    Text("4-level")
                        .font(.system(size: 9))
                        .foregroundColor(.secondary)
                }
            }
        }
    }
}

// MARK: - battery bar

struct BatteryBar: View {
    let percent: Double

    private var color: Color {
        if percent <= 20 { return .red }
        if percent <= 50 { return .orange }
        return .green
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.secondary.opacity(0.22))
                Capsule()
                    .fill(color)
                    .frame(width: max(6, geo.size.width * percent / 100))
            }
        }
        .frame(height: 8)
        .accessibilityLabel("Battery \(Int(percent))%")
    }
}

// MARK: - chatmix

struct ChatMixView: View {
    let game: Int
    let chat: Int

    var body: some View {
        VStack(spacing: 4) {
            chatRow("GAME", value: game, color: .blue)
            chatRow("CHAT", value: chat, color: .purple)
        }
        .padding(.leading, 46) // align with the device name column
    }

    private func chatRow(_ label: String, value: Int, color: Color) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 9, weight: .semibold))
                .foregroundColor(.secondary)
                .frame(width: 34, alignment: .leading)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.secondary.opacity(0.18))
                    Capsule()
                        .fill(color.opacity(0.8))
                        .frame(width: geo.size.width * Double(value) / 100)
                }
            }
            .frame(height: 5)
            Text("\(value)")
                .font(.caption.monospacedDigit())
                .foregroundColor(.secondary)
                .frame(width: 26, alignment: .trailing)
        }
    }
}
