import AppKit
import SwiftUI

/// tmp lives in the menu bar (no Dock icon). Clicking the icon opens a popover
/// centred under it, with an arrow pointing at the icon.
///
/// This uses NSStatusItem + NSPopover rather than SwiftUI's MenuBarExtra,
/// because MenuBarExtra's window style pins the panel's left edge to the icon
/// and has no way to centre it.
@main
struct TmpApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        // The app has no windows of its own; the popover is managed by AppDelegate.
        Settings { EmptyView() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()

    func applicationDidFinishLaunching(_ notification: Notification) {
        popover.behavior = .transient // closes when you click anywhere else
        popover.animates = true
        popover.contentViewController = NSHostingController(rootView: Panel())

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "cloud", accessibilityDescription: "tmp")
            button.action = #selector(togglePopover)
            button.target = self
        }
    }

    @objc private func togglePopover() {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            NSApp.activate()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }
}
