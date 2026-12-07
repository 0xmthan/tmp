import AppKit
import SwiftUI

/// tmp lives in the menu bar (no Dock icon). Clicking the icon opens a popover
/// centred under it, with an arrow pointing at the icon.
///
/// Plain AppKit, no SwiftUI `App`: an App needs at least one scene, and macOS
/// would open that scene as an empty window at launch. NSStatusItem + NSPopover
/// (rather than MenuBarExtra) is also what lets the panel centre under the icon.
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSDraggingDestination {
    private let model = AppModel()
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = Self.editMenu()
        Cloudflared.stopOrphans()
        handleQuitSignals()
        popover.behavior = .transient // closes when you click anywhere else
        popover.animates = true
        // A fixed size set up front: built with older SDKs, a popover sized late by
        // SwiftUI opens partly above the screen.
        let host = NSHostingController(rootView: Panel(model: model))
        host.sizingOptions = []
        popover.contentViewController = host
        popover.contentSize = Panel.size

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            button.action = #selector(togglePopover)
            button.target = self
        }
        // The popover closes as soon as you click into Finder, so the icon
        // itself takes drops: hovering a file over it opens the panel, and
        // dropping on it shares the files straight away. A status item's
        // window passes drag events to its delegate.
        statusItem.button?.window?.registerForDraggedTypes([.fileURL])
        statusItem.button?.window?.delegate = self

        model.onPinChange = { [weak self] pinned in
            // .applicationDefined: only we close it (icon click), not outside clicks.
            self?.popover.behavior = pinned ? .applicationDefined : .transient
        }
        model.onStatusChange = { [weak self] in self?.updateIcon() }
        updateIcon()
        model.updates.start()
    }

    /// Never shown (no menu bar of our own), but it's what makes ⌘C/⌘V/⌘A/⌘Z
    /// work in the panel's text fields, e.g. pasting the tunnel token.
    private static func editMenu() -> NSMenu {
        let main = NSMenu()
        let appItem = NSMenuItem()
        appItem.submenu = NSMenu(title: "tmp")
        appItem.submenu?.addItem(withTitle: "Quit tmp", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        main.addItem(appItem)

        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)
        return main
    }

    /// `kill`/`pkill` (and so `make run`) send SIGTERM, which would end the app
    /// without applicationWillTerminate: cloudflared left running, activity
    /// unsaved. Turn those signals into a normal quit instead.
    private var signalSources: [DispatchSourceSignal] = []

    private func handleQuitSignals() {
        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { NSApp.terminate(nil) }
            source.resume()
            signalSources.append(source)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.shutdown()
    }

    private var connectingTimer: Timer?

    /// Wormhole rings: outlined when idle, filled when live, pulsing inward
    /// while connecting, slashed when something broke.
    private func updateIcon() {
        connectingTimer?.invalidate()
        connectingTimer = nil
        switch model.tunnel {
        case .off: statusItem.button?.image = MenuBarIcon.off
        case .live: statusItem.button?.image = MenuBarIcon.live
        case .failed: statusItem.button?.image = MenuBarIcon.failed
        case .starting:
            let start = Date()
            statusItem.button?.image = MenuBarIcon.connecting(time: 0)
            connectingTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 20, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.statusItem.button?.image = MenuBarIcon.connecting(time: Date().timeIntervalSince(start))
                }
            }
        }
    }

    // MARK: Drops on the menu bar icon

    func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard !fileURLs(from: sender).isEmpty else { return [] }
        showPopover()
        return .copy
    }

    func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        fileURLs(from: sender).isEmpty ? [] : .copy
    }

    func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = fileURLs(from: sender)
        guard !urls.isEmpty else { return false }
        model.add(urls)
        showPopover()
        return true
    }

    private func fileURLs(from info: NSDraggingInfo) -> [URL] {
        info.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                            options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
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
