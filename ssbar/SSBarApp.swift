import SwiftUI

@main
struct SSBarApp: App {
    @StateObject private var model = DeviceModel()

    var body: some Scene {
        MenuBarExtra("SteelSeries", systemImage: model.menuIcon) {
            ContentView()
                .environmentObject(model)
        }
        .menuBarExtraStyle(.window)
    }
}
