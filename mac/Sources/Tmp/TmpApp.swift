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
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSDraggingDestination {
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
        // The popover closes as soon as you click into Finder, so the icon
        // itself takes drops: hovering a file over it opens the panel, and
        // dropping on it exposes the file straight away. A status item's
        // window passes drag events to its delegate.
        statusItem.button?.window?.registerForDraggedTypes([.fileURL])
        statusItem.button?.window?.delegate = self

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

    // MARK: Drops on the menu bar icon

    func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard fileURL(from: sender) != nil else { return [] }
        showPopover()
        return .copy
    }

    func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        fileURL(from: sender) != nil ? .copy : []
    }

    func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let url = fileURL(from: sender) else { return false }
        model.expose(url)
        showPopover()
        return true
    }

    private func fileURL(from info: NSDraggingInfo) -> URL? {
        info.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                            options: [.urlReadingFileURLsOnly: true])?.first as? URL
    }

    // MARK: Popover

    private func showPopover() {
        guard let button = statusItem.button, !popover.isShown else { return }
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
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
