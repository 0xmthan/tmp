import SwiftUI

/// tmp lives only in the menu bar: no Dock icon, no main window.
@main
struct TmpApp: App {
    var body: some Scene {
        MenuBarExtra("tmp", systemImage: "cloud") {
            Text("Nothing exposed")
            Divider()
            Button("Quit tmp") { NSApplication.shared.terminate(nil) }
                .keyboardShortcut("q")
        }
    }
}
