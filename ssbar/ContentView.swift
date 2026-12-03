import AppKit
import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var model: DeviceModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            devices

            Divider()
            mouseControls

            Divider()
            headsetControls

            Divider()
            footer
        }
        .padding(14)
        .frame(width: 360)
    }

    // MARK: device cards

    @ViewBuilder
    private var devices: some View {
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
                    .padding(.leading, 26)
            }
        }
        if model.mouse == nil && model.headset == nil {
            HStack {
                Image(systemName: "headphones")
                    .foregroundColor(.secondary)
                Text("No SteelSeries devices — check your dongles")
                    .foregroundColor(.secondary)
            }
            .padding(.vertical, 4)
        }
    }

    // MARK: mouse settings

    private var mouseControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Mouse", systemImage: "computermouse")
                .font(.caption.bold())
                .foregroundColor(.secondary)

            HStack {
                Text("Polling")
                Spacer()
                Picker("", selection: $model.polling) {
                    ForEach(DeviceModel.pollingOptions, id: \.self) { hz in
                        Text("\(hz) Hz").tag(hz)
                    }
                }
                .pickerStyle(.menu)
                .onChange(of: model.polling) { _ in model.setPolling() }
            }

            HStack {
                Text("DPI")
                Spacer()
                TextField("800:800, 1600:1600", text: $model.dpiText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 150)
                    .onSubmit { model.applyDpi() }
                Button("Set") { model.applyDpi() }
            }
            Text("e.g. \"800:800, 1600:1600\" — up to 5 presets, X and Y separate")
                .font(.caption2)
                .foregroundColor(.secondary)

            HStack {
                Text("Active preset: \(model.mouseDpiActive)")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                Spacer()
                Button("Save to mouse") { model.saveMouse() }
            }
        }
    }

    // MARK: headset settings

    private var headsetControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Headset", systemImage: "headphones")
                .font(.caption.bold())
                .foregroundColor(.secondary)

            HStack {
                Text("Sidetone")
                Slider(
                    value: $model.sidetone,
                    in: 0 ... 3,
                    step: 1
                ) { editing in
                    if !editing { model.setSidetone() }
                }
                Text(["off", "1", "2", "3"][Int(model.sidetone)])
                    .frame(width: 34, alignment: .trailing)
                    .font(.caption.monospacedDigit())
            }

            HStack {
                Text("Sleep")
                Spacer()
                Picker("", selection: $model.inactiveMinutes) {
                    ForEach(DeviceModel.inactiveOptions, id: \.self) { m in
                        Text("\(m) min").tag(m)
                    }
                }
                .pickerStyle(.menu)
                .onChange(of: model.inactiveMinutes) { _ in model.setInactive() }
            }

            HStack {
                Text("EQ")
                Spacer()
                Picker("", selection: $model.eqSelection) {
                    Text("Flat").tag("flat")
                    Text("Bass").tag("bass")
                    Text("Smile").tag("smile")
                    Text("Focus").tag("focus")
                }
                .pickerStyle(.segmented)
                .frame(width: 240)
                .onChange(of: model.eqSelection) { newValue in
                    // "custom" just deselects the picker after a custom apply
                    guard newValue != "custom" else { return }
                    model.setEqPreset(newValue)
                }
            }

            DisclosureGroup("Custom EQ (dB)", isExpanded: $model.showCustomEq) {
                VStack(spacing: 6) {
                    ForEach(0 ..< 2, id: \.self) { row in
                        HStack(spacing: 8) {
                            ForEach(0 ..< 5, id: \.self) { col in
                                let idx = row * 5 + col
                                VStack(spacing: 1) {
                                    Text("B\(idx + 1)")
                                        .font(.system(size: 8))
                                        .foregroundColor(.secondary)
                                    Slider(
                                        value: Binding(
                                            get: { model.eqCustom[idx] },
                                            set: { model.eqCustom[idx] = $0 }
                                        ),
                                        in: -12 ... 12,
                                        step: 0.5
                                    )
                                    .frame(height: 14)
                                    Text(DeviceModel.fmtEqBand(model.eqCustom[idx]))
                                        .font(.system(size: 8).monospacedDigit())
                                        .foregroundColor(.secondary)
                                }
                            }
                        }
                    }
                    HStack {
                        Spacer()
                        Button("Apply EQ") { model.applyEqCustom() }
                    }
                }
                .padding(.top, 4)
            }
        }
    }

    // MARK: footer

    private var footer: some View {
        VStack(spacing: 8) {
            HStack {
                Toggle("Launch at login", isOn: Binding(
                    get: { model.loginItemOn },
                    set: { model.toggleLoginItem($0) }
                ))
                .controlSize(.small)
                Spacer()
            }
            HStack(spacing: 8) {
                if let err = model.lastError {
                    Text(err)
                        .font(.caption2)
                        .foregroundColor(.red)
                        .lineLimit(2)
                        .frame(maxWidth: 180, alignment: .leading)
                }
                Spacer()
                if let t = model.lastUpdated {
                    Text(Self.timeFormatter.string(from: t))
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
                Button("Refresh") { model.refreshStatus() }
                    .controlSize(.small)
                Button("Quit") { NSApp.terminate(nil) }
                    .controlSize(.small)
            }
        }
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()
}

// MARK: - device row

struct DeviceRow: View {
    let icon: String
    let name: String
    let percentText: String
    let percent: Double
    let charging: Bool
    let offline: Bool
    let discrete: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.title3)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(.headline)
                BatteryBar(percent: percent, discrete: discrete)
            }
            Spacer()
            if charging {
                Image(systemName: "bolt.fill")
                    .foregroundColor(.green)
            }
            if offline {
                Text("offline")
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else {
                Text(percentText)
                    .font(.title3.monospacedDigit())
            }
        }
    }
}

// MARK: - battery bar

struct BatteryBar: View {
    let percent: Double
    let discrete: Bool

    private var color: Color {
        if percent <= 20 { return .red }
        if percent <= 50 { return .orange }
        return .green
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.secondary.opacity(0.25))
                    .frame(height: 8)
                Capsule()
                    .fill(color)
                    .frame(width: max(6, geo.size.width * percent / 100), height: 8)
            }
        }
        .frame(height: 8)
        .overlay(alignment: .trailing) {
            if discrete {
                Text("4 levels")
                    .font(.system(size: 7))
                    .foregroundColor(.secondary)
                    .offset(x: 34)
            }
        }
    }
}

// MARK: - chatmix

struct ChatMixView: View {
    let game: Int
    let chat: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text("ChatMix")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Spacer()
                Text("game \(game)% · chat \(chat)%")
                    .font(.caption.monospacedDigit())
                    .foregroundColor(.secondary)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.secondary.opacity(0.2))
                    Capsule()
                        .fill(Color.blue.opacity(0.7))
                        .frame(width: geo.size.width * Double(game) / 100)
                    Capsule()
                        .fill(Color.purple.opacity(0.7))
                        .frame(width: geo.size.width * Double(chat) / 100)
                        .offset(x: geo.size.width * Double(game) / 100)
                }
            }
            .frame(height: 6)
        }
    }
}
