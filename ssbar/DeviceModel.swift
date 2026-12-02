import AppKit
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
    @Published var loginItemOn = false

    private var timer: Timer?
    private var listener: Process?
    private var listenBuffer = Data()

    static let pollingOptions = [1000, 500, 250, 125]
    static let inactiveOptions = [15, 30, 45, 60, 90]

    init() {
        refreshLoginItemState()
        poll()
        timer = Timer.scheduledTimer(withTimeInterval: 45, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.poll() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.poll() }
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
        if mouse == nil && headset == nil {
            return "headphones"
        }
        return "headphones"
    }

    var lowBattery: Bool {
        menuIcon == "exclamationmark.triangle.fill"
    }

    // MARK: polling

    func poll() {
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

    // MARK: commands

    func applyDpi() { fire(["dpi", dpiText]) }
    func saveMouse() { fire(["save", "mouse"]) }
    func setPolling() { fire(["polling", String(polling)]) }
    func setSidetone() { fire(["sidetone", String(Int(sidetone))]) }
    func setInactive() { fire(["inactive", String(inactiveMinutes)]) }

    func setEqPreset(_ name: String) {
        // seed the custom sliders with the preset so tweaking starts there
        switch name {
        case "bass": eqCustom = [3.5, 4.0, 1.0, -1.5, -1.5, -1.0, -1.0, -1.0, -1.0, 5.5]
        case "smile": eqCustom = [3.0, 1.5, -1.5, -4.0, -4.0, -2.5, 1.5, 3.0, 4.0, 3.5]
        case "focus": eqCustom = [-5.0, -1.0, -3.5, -2.5, 4.0, 6.0, 3.5, -3.5, 0.0, -3.5]
        default: eqCustom = Array(repeating: 0, count: 10)
        }
        fire(["eq", "--preset", name])
    }

    func applyEqCustom() {
        fire(["eq", "--custom", eqCustom.map(Self.fmtEqBand).joined(separator: ",")])
    }

    static func fmtEqBand(_ v: Double) -> String {
        v == v.rounded() ? String(Int(v)) : String(format: "%.1f", v)
    }

    private func fire(_ args: [String]) {
        Task { @MainActor in
            do {
                _ = try await run(args)
                lastError = nil
                poll()
            } catch {
                lastError = "\(error)"
            }
        }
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
