import AppKit
import CoreAudio
import Foundation
import ServiceManagement

// MARK: - sscore JSON contract

struct MouseStatus: Codable {
    var battery: Int
    var charging: Bool
}

struct HeadsetStatus: Codable {
    var online: Bool
    var battery_level: Int
    var battery_percent: Int
    var charging: Bool
    var game_volume: Int
    var chat_volume: Int
}

struct StatusReply: Codable {
    var mouse: MouseStatus?
    var headset: HeadsetStatus?
}

struct ChatmixEvent: Codable {
    var type: String
    var game: Int
    var chat: Int
}

struct MouseDpiEvent: Codable {
    var type: String
    var count: Int
    var active: Int
}

// MARK: - command queue
//
// SteelSeries dongles misbehave when reports land back-to-back: rapid EQ
// changes while audio is streaming make the Arctis DSP glitch (dropouts,
// overlapping sounds). Every device write is therefore serialized through a
// single worker with spacing between commands, and a newer command of the
// same kind supersedes an older queued one.

enum SSCommand: Equatable {
    case dpi(String)
    case polling(Int)
    case sidetone(Int)
    case inactive(Int)
    case eqPreset(String, force: Bool)
    case eqCustom([Double], force: Bool)
    case saveMouse
    case saveHeadset

    var args: [String] {
        switch self {
        case .dpi(let s): return ["dpi", s]
        case .polling(let hz): return ["polling", String(hz)]
        case .sidetone(let level): return ["sidetone", String(level)]
        case .inactive(let minutes): return ["inactive", String(minutes)]
        case .eqPreset(let name, _): return ["eq", "--preset", name]
        case .eqCustom(let values, _):
            return ["eq", "--custom", values.map(DeviceModel.fmtEqBand).joined(separator: ",")]
        case .saveMouse: return ["save", "mouse"]
        case .saveHeadset: return ["save", "headset"]
        }
    }

    /// Commands that must not run while the headset is streaming audio:
    /// writing EQ frames mid-playback corrupts the Arctis 7+ DSP (firmware
    /// limitation, verified on hardware — applying EQ while paused is safe).
    var needsIdleHeadset: Bool {
        switch self {
        case .eqPreset(_, let force), .eqCustom(_, let force):
            return !force
        case .saveHeadset:
            return true
        default:
            return false
        }
    }
}

// MARK: - model

@MainActor
final class DeviceModel: ObservableObject {
    @Published var mouse: MouseStatus?
    @Published var headset: HeadsetStatus?
    @Published var lastUpdated: Date?
    @Published var lastError: String?

    // live values (updated by the event listener between polls)
    @Published var chatmixGame: Int = 0
    @Published var chatmixChat: Int = 0
    @Published var mouseDpiActive: Int = 1

    // control inputs
    @Published var dpiText: String = "800:800, 1600:1600"
    @Published var polling: Int = 1000
    @Published var sidetone: Double = 0
    @Published var inactiveMinutes: Int = 30
    @Published var eqCustom: [Double] = Array(repeating: 0, count: 10)
    @Published var showCustomEq = false
    @Published var eqSelection: String = "flat"
    @Published var loginItemOn = false
    @Published var eqWaiting = false

    private var queue: [SSCommand] = []
    private var workerActive = false
    private var eqWaitStart: Date?
    private var timer: Timer?
    private var listener: Process?
    private var listenBuffer = Data()

    static let pollingOptions = [1000, 500, 250, 125]
    static let inactiveOptions = [15, 30, 45, 60, 90]

    init() {
        refreshLoginItemState()
        refreshStatus()
        timer = Timer.scheduledTimer(withTimeInterval: 45, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshStatus() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.refreshStatus() }
        }
        startListener()
    }

    // MARK: icon

    var menuIcon: String {
        let lowMouse = mouse.map { $0.battery < 20 } ?? false
        let lowHeadset = headset.map { $0.online && $0.battery_percent <= 20 } ?? false
        if lowMouse || lowHeadset {
            return "exclamationmark.triangle.fill"
        }
        return "headphones"
    }

    var lowBattery: Bool {
        menuIcon == "exclamationmark.triangle.fill"
    }

    // MARK: status polling

    /// Read device status (battery, chatmix) via sscore. Never called from
    /// the command worker while a write is in flight — sscore serializes
    /// access with a lock file anyway.
    func refreshStatus() {
        Task { @MainActor in
            do {
                let json = try await run(["status", "--json"])
                let reply = try JSONDecoder().decode(StatusReply.self, from: Data(json.utf8))
                mouse = reply.mouse
                headset = reply.headset
                if let h = reply.headset {
                    chatmixGame = h.game_volume
                    chatmixChat = h.chat_volume
                }
                lastUpdated = Date()
                lastError = nil
            } catch {
                lastError = "\(error)"
            }
            if listener?.isRunning != true {
                startListener()
            }
        }
    }

    // MARK: commands (queued + serialized)

    func applyDpi() { enqueue(.dpi(dpiText)) }
    func saveMouse() { enqueue(.saveMouse) }
    func setPolling() { enqueue(.polling(polling)) }
    func setSidetone() { enqueue(.sidetone(Int(sidetone))) }
    func setInactive() { enqueue(.inactive(inactiveMinutes)) }

    func setEqPreset(_ name: String) {
        eqSelection = name
        // seed the custom sliders with the preset so tweaking starts there
        switch name {
        case "bass": eqCustom = [3.5, 4.0, 1.0, -1.5, -1.5, -1.0, -1.0, -1.0, -1.0, 5.5]
        case "smile": eqCustom = [3.0, 1.5, -1.5, -4.0, -4.0, -2.5, 1.5, 3.0, 4.0, 3.5]
        case "focus": eqCustom = [-5.0, -1.0, -3.5, -2.5, 4.0, 6.0, 3.5, -3.5, 0.0, -3.5]
        default: eqCustom = Array(repeating: 0, count: 10)
        }
        enqueue(.eqPreset(name, force: false))
    }

    func applyEqCustom() {
        eqSelection = "custom" // deselect the segmented picker
        enqueue(.eqCustom(eqCustom, force: false))
    }

    /// Bypass the wait-for-idle gate and write EQ right now.
    func applyEqNow() {
        if eqSelection == "custom" {
            enqueue(.eqCustom(eqCustom, force: true))
        } else {
            enqueue(.eqPreset(eqSelection, force: true))
        }
    }

    func saveHeadset() {
        enqueue(.saveHeadset)
    }

    static func fmtEqBand(_ v: Double) -> String {
        v == v.rounded() ? String(Int(v)) : String(format: "%.1f", v)
    }

    private func enqueue(_ c: SSCommand) {
        // a newer command of the same kind supersedes an older queued one
        queue.removeAll { pending in
            switch (pending, c) {
            case (.dpi, .dpi), (.polling, .polling), (.sidetone, .sidetone),
                 (.inactive, .inactive), (.eqPreset, .eqPreset),
                 (.eqCustom, .eqCustom), (.saveMouse, .saveMouse),
                 (.saveHeadset, .saveHeadset):
                return true
            default:
                return false
            }
        }
        queue.append(c)
        startWorkerIfNeeded()
    }

    /// Single long-lived worker: processes one command at a time with
    /// breathing room between writes, then refreshes status once the queue
    /// is empty. EQ and headset-save commands are held back while the
    /// headset is actively playing audio (writing them mid-playback
    /// corrupts the Arctis DSP — verified on hardware; paused = safe).
    private func startWorkerIfNeeded() {
        guard !workerActive else { return }
        workerActive = true
        Task { @MainActor in
            while true {
                if queue.isEmpty {
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    continue
                }
                if let front = queue.first, front.needsIdleHeadset, headsetAudioPlaying() {
                    if eqWaitStart == nil {
                        eqWaitStart = Date()
                    }
                    eqWaiting = true
                    if Date().timeIntervalSince(eqWaitStart!) > 120 {
                        queue.removeFirst()
                        eqWaitStart = nil
                        eqWaiting = false
                        lastError = "EQ skipped — audio kept playing. Pause playback or use Apply anyway."
                    } else {
                        try? await Task.sleep(nanoseconds: 1_000_000_000)
                    }
                    continue
                }
                eqWaiting = false
                eqWaitStart = nil

                let cmd = queue.removeFirst()
                do {
                    _ = try await run(cmd.args)
                    lastError = nil
                } catch {
                    lastError = "\(error)"
                    queue.removeAll()
                }
                // give the device breathing room between writes — the Arctis
                // DSP glitches when reports land back-to-back while audio
                // is streaming
                try? await Task.sleep(nanoseconds: 400_000_000)
                if queue.isEmpty {
                    refreshStatus()
                }
            }
        }
    }

    // MARK: audio activity detection (CoreAudio)

    /// True when any Arctis output device currently streams audio.
    private func headsetAudioPlaying() -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var count: UInt32 = 0
        var csize = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &csize, &count) == noErr,
            count > 0
        else { return false }
        var devices = [AudioObjectID](repeating: 0, count: Int(count))
        var dsize = UInt32(MemoryLayout<AudioObjectID>.stride * Int(count))
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &dsize, &devices) == noErr
        else { return false }

        for id in devices {
            var name: CFString = "" as CFString
            guard getProp(id, kAudioObjectPropertyName, kAudioObjectPropertyScopeGlobal, &name)
            else { continue }
            guard (name as String).localizedCaseInsensitiveContains("Arctis") else { continue }
            var streams: UInt32 = 0
            guard getProp(id, kAudioDevicePropertyStreams, kAudioDevicePropertyScopeOutput, &streams),
                  streams > 0
            else { continue }
            var running: UInt32 = 0
            if getProp(id, kAudioDevicePropertyDeviceIsRunningSomewhere,
                       kAudioObjectPropertyScopeGlobal, &running), running == 1 {
                return true
            }
        }
        return false
    }

    private func getProp<T>(_ id: AudioObjectID, _ sel: AudioObjectPropertySelector,
                            _ scope: AudioObjectPropertyScope, _ value: inout T) -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: sel, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value) == noErr
    }

    // MARK: login item

    func toggleLoginItem(_ on: Bool) {
        do {
            if on {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            loginItemOn = on
            lastError = nil
        } catch {
            lastError = "Login item: \(error)"
        }
    }

    private func refreshLoginItemState() {
        loginItemOn = SMAppService.mainApp.status == .enabled
    }

    // MARK: sscore process plumbing

    static func sscorePath() -> String {
        if let env = ProcessInfo.processInfo.environment["SSCORE_PATH"], !env.isEmpty {
            return env
        }
        let bundled = Bundle.main.bundleURL
            .appendingPathComponent("Contents/MacOS/sscore").path
        if FileManager.default.fileExists(atPath: bundled) {
            return bundled
        }
        // dev fallback: repo next to the Swift sources
        let dev = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("sscore/target/release/sscore").path
        if FileManager.default.fileExists(atPath: dev) {
            return dev
        }
        return "sscore"
    }

    private func run(_ args: [String]) async throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: Self.sscorePath())
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        try p.run()
        p.waitUntilExit()
        let data = out.fileHandleForReading.readDataToEndOfFile()
            + (p.standardError as? Pipe).map { $0.fileHandleForReading.readDataToEndOfFile() }!
        let text = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if p.terminationStatus != 0 {
            throw NSError(domain: "sscore", code: Int(p.terminationStatus),
                          userInfo: [NSLocalizedDescriptionKey: text.isEmpty ? "sscore failed" : text])
        }
        return text
    }

    // MARK: event listener (chatmix dial / DPI button)

    private func startListener() {
        if let l = listener, l.isRunning { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: Self.sscorePath())
        p.arguments = ["listen"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        out.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            Task { @MainActor in
                self?.handleListenData(chunk)
            }
        }
        do {
            try p.run()
            listener = p
            listenBuffer.removeAll()
        } catch {
            listener = nil
        }
    }

    private func handleListenData(_ chunk: Data) {
        listenBuffer.append(chunk)
        while let nl = listenBuffer.firstIndex(of: 0x0A) {
            let lineData = Data(listenBuffer[listenBuffer.startIndex ..< nl])
            listenBuffer.removeSubrange(listenBuffer.startIndex ... nl)
            guard let line = String(data: lineData, encoding: .utf8) else { continue }
            handleListenLine(line)
        }
    }

    private func handleListenLine(_ line: String) {
        if let ev = try? JSONDecoder().decode(ChatmixEvent.self, from: Data(line.utf8)),
           ev.type == "chatmix" {
            chatmixGame = ev.game
            chatmixChat = ev.chat
            if let h = headset {
                headset = HeadsetStatus(
                    online: h.online,
                    battery_level: h.battery_level,
                    battery_percent: h.battery_percent,
                    charging: h.charging,
                    game_volume: ev.game,
                    chat_volume: ev.chat
                )
            }
        } else if let ev = try? JSONDecoder().decode(MouseDpiEvent.self, from: Data(line.utf8)),
                  ev.type == "mouse_dpi" {
            mouseDpiActive = ev.active
        }
    }
}
