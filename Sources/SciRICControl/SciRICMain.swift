import SwiftUI

@main
struct SciRICApp: App {
    var body: some Scene {
        Window("SciRIC Control Panel", id: "control-panel") {
            ControlPanel()
        }
        .defaultSize(width: 1024, height: 720)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {}
        }
    }
}
