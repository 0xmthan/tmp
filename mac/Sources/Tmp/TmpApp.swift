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
    private let model = AppModel()
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()

    func applicationDidFinishLaunching(_ notification: Notification) {
        popover.behavior = .transient // closes when you click anywhere else
        popover.animates = true
        popover.contentViewController = NSHostingController(rootView: Panel(model: model))

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            button.action = #selector(togglePopover)
            button.target = self
        }
        model.onStatusChange = { [weak self] in self?.updateIcon() }
        updateIcon()
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.shutdown()
    }

    /// Outline cloud when idle, filled when live, warning when something broke.
    private func updateIcon() {
        let name = switch model.tunnel {
        case .off: "cloud"
        case .starting: "icloud.and.arrow.up"
        case .live: "cloud.fill"
        case .failed: "exclamationmark.icloud"
        }
        let image = NSImage(systemSymbolName: name, accessibilityDescription: "tmp")
            ?? NSImage(systemSymbolName: "cloud", accessibilityDescription: "tmp")
        image?.isTemplate = true
        statusItem.button?.image = image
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
