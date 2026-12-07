import AppKit
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

/// The popover under the menu bar icon.
struct Panel: View {
    static let size = CGSize(width: 340, height: 580)
    @Bindable var model: AppModel
    @State private var page: Page

    enum Page: Equatable { case main, settings, activity, license(License) }

    /// A visitor to show opened on the Activity page (README screenshots).
    private let openVisitor: String?

    init(model: AppModel, page: Page = .main, openVisitor: String? = nil) {
        self.model = model
        self.openVisitor = openVisitor
        _page = State(initialValue: page)
    }

    var body: some View {
        // The top bar stays put on every page; only what's under it changes.
        VStack(spacing: 0) {
            TopBar(model: model, page: $page)
            switch page {
            case .main:
                MainPage(model: model,
                         openSettings: { page = .settings },
                         openActivity: { page = .activity })
            case .settings:
                SettingsPage(model: model, openLicense: { page = .license($0) })
            case .activity:
                ActivityPage(model: model, openVisitor: openVisitor)
            case let .license(license):
                LicensePage(license: license, back: { page = .settings })
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .task {
            guard !AppModel.isShowcase else { return }
            model.cloudflaredVersion = await Cloudflared.version().map(shortVersion) ?? "not bundled"
        }
    }

    /// "cloudflared version 2026.11.2 (built …)" -> "2026.11.2"
    private func shortVersion(_ line: String) -> String {
        line.split(separator: " ").dropFirst(2).first.map(String.init) ?? line
    }
}

let accent = Color(red: 0.55, green: 0.36, blue: 0.96)

// MARK: - Main page

private struct MainPage: View {
    @Bindable var model: AppModel
    let openSettings: () -> Void
    let openActivity: () -> Void
    @State private var dropHover = false
    @State private var copied = false
    @State private var qr: QRTarget?
    @State private var expanded: URL?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                statusCard
                sharedSection
                if !model.recent.isEmpty { recentSection }
            }
            .padding(.horizontal, 14)
            .padding(.top, 4)
            .padding(.bottom, 14)
        }
        .overlay {
            if let qr {
                QRCard(target: qr) { self.qr = nil }
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: qr)
        .onChange(of: model.publicURL) { if $1 == nil { qr = nil } }
    }

    // MARK: Status card

    private var isLive: Bool { model.publicURL != nil }

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                StatusDot(color: statusColor, busy: model.tunnel == .starting)
                Text(statusTitle)
                    .font(.system(size: 15, weight: .semibold))
                Spacer()
                Toggle("Online", isOn: Binding(
                    get: { model.tunnel.isRunning },
                    set: { $0 ? model.startTunnel() : model.stopTunnel() }
                ))
                .toggleStyle(.switch)
                .tint(.green)
                .labelsHidden()
                .help(model.tunnel.isRunning ? "Take everything offline" : "Put everything online")
            }

            HStack(spacing: 4) {
                domainPicker
                if let url = model.publicURL {
                    CardIcon(systemName: copied ? "checkmark" : "doc.on.doc", help: "Copy link") { copy(url) }
                    CardIcon(systemName: "qrcode", help: "Show QR code") {
                        qr = QRTarget(title: "Everything shared", url: url)
                    }
                    CardIcon(systemName: "safari", help: "Open in browser") { NSWorkspace.shared.open(url) }
                }
            }

            statusDetail
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 14)
                .fill(isLive ? Color.green.opacity(0.08) : Color.primary.opacity(0.045))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(isLive ? Color.green.opacity(0.35) : Color.primary.opacity(0.08))
        )
        .animation(.easeOut(duration: 0.2), value: model.tunnel)
    }

    private var statusTitle: String {
        switch model.tunnel {
        case .off: "Offline"
        case .starting: "Connecting…"
        case .live: "Live"
        case .failed: "Couldn’t connect"
        }
    }

    private var statusColor: Color {
        switch model.tunnel {
        case .off: .secondary
        case .starting: .orange
        case .live: .green
        case .failed: .red
        }
    }

    @ViewBuilder private var statusDetail: some View {
        switch model.tunnel {
        case .failed(let message):
            Text(message)
                .font(.system(size: 11))
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        case .live where model.mode == .local && model.firewallOn:
            VStack(alignment: .leading, spacing: 4) {
                Text(detailText)
                    .foregroundStyle(.secondary)
                HStack(alignment: .top, spacing: 4) {
                    Image(systemName: "exclamationmark.shield")
                    Text("Your firewall is on. If other devices can’t connect, allow tmp in Firewall settings.")
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Open") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Network-Settings.extension?Firewall")!)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(accent)
                }
                .foregroundStyle(.orange)
            }
            .font(.system(size: 11))
        case .off where model.mode == .named && !model.hasToken:
            HStack(spacing: 4) {
                Text("Add your tunnel token to go online.")
                Button("Settings", action: openSettings)
                    .buttonStyle(.plain)
                    .foregroundStyle(accent)
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
        case .live:
            HStack(spacing: 4) {
                Text(detailText)
                Spacer()
                Button(action: openActivity) {
                    HStack(spacing: 2) {
                        Text("Activity")
                        Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold))
                    }
                }
                .buttonStyle(.plain)
                .foregroundStyle(accent)
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
        default:
            Text(detailText)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
    }

    private var detailText: String {
        let n = model.source == .port ? 1 : model.items.count
        let items = model.source == .port
            ? "localhost:\(model.targetPort)"
            : (n == 0 ? "Nothing shared yet" : (n == 1 ? "1 item" : "\(n) items"))
        switch model.tunnel {
        case .starting: return model.mode == .local ? "Opening to your network…" : "Connecting to Cloudflare…"
        case .live:
            let reqs = model.requests == 1 ? "1 request" : "\(model.requests) requests"
            let scope = model.mode == .local ? " · same network only" : ""
            return "\(items) · \(reqs)\(scope)"
        default:
            if model.mode == .local, n > 0 { return "\(items) ready · devices on your network can open it" }
            return n == 0 ? "Add something below, then switch on." : "\(items) ready · switch on to share"
        }
    }

    private func label(for mode: TunnelMode) -> String {
        switch mode {
        case .named: model.hostname
        case .quick: "Quick tunnel"
        case .local: "Local network"
        }
    }

    private var modeIcon: String { model.mode == .local ? "wifi" : "globe" }

    /// Host, plus the port when there is one (local network addresses).
    private func displayHost(_ url: URL) -> String {
        guard let host = url.host() else { return url.absoluteString }
        return url.port.map { "\(host):\($0)" } ?? host
    }

    /// The tunnel to use. While running it's locked and shows the real host,
    /// shrinking with a middle "…" so long quick-tunnel names can't push the
    /// panel wider than it is.
    @ViewBuilder private var domainPicker: some View {
        if model.tunnel.isRunning {
            HStack(spacing: 4) {
                Image(systemName: modeIcon).foregroundStyle(.secondary)
                Text(model.publicURL.map(displayHost) ?? label(for: model.mode))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .font(.system(size: 13, weight: .medium).monospaced())
            .frame(maxWidth: .infinity, alignment: .leading)
            .help(model.publicURL?.absoluteString ?? "Switch off to change the tunnel")
        } else {
            Menu {
                Picker("Tunnel", selection: $model.mode) {
                    ForEach(TunnelMode.allCases) { Text(label(for: $0)).tag($0) }
                }
                .pickerStyle(.inline)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: modeIcon).foregroundStyle(.secondary)
                    // The menu sizes itself to its label, so cap the text here.
                    Text(middleTruncated(label(for: model.mode), max: 30))
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .font(.system(size: 13, weight: .medium).monospaced())
                .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .frame(maxWidth: .infinity, alignment: .leading)
            .help("Which tunnel to use")
        }
    }

    private func middleTruncated(_ s: String, max: Int) -> String {
        guard s.count > max else { return s }
        let half = (max - 1) / 2
        return s.prefix(half) + "…" + s.suffix(max - 1 - half)
    }

    // MARK: Shared

    private var sharedSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center) {
                Picker("Share", selection: $model.source) {
                    Text("Files").tag(Source.files)
                    Text("Port").tag(Source.port)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .help("Share files and folders, or whatever is running on a local port")
                if model.source == .files, !model.items.isEmpty {
                    SectionHeading(title: "\(model.items.count)", detail: nil)
                }
                Spacer()
                if model.source == .files, !model.items.isEmpty {
                    Button("Clear all") {
                        withAnimation(.easeOut(duration: 0.15)) { model.removeAll() }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.trailing, 6)
                    .help("Remove everything from the shared list")
                }
            }
            if model.source == .port {
                appCard
            } else {
                VStack(spacing: 2) {
                    ForEach(model.items, id: \.self) { url in
                        let isPrivate = model.token(for: url) != nil
                        ItemRow(url: url,
                                subtitle: subtitle(for: url),
                                isPrivate: isPrivate,
                                onCopy: link(for: url).map { link in { copyString(link.absoluteString) } },
                                onQR: link(for: url).map { link in { qr = QRTarget(title: url.lastPathComponent, url: link) } },
                                onTogglePrivate: { model.setPrivate(url, !isPrivate) },
                                onRemove: { model.remove(url) })
                            .contextMenu {
                                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                                if let link = link(for: url) {
                                    Button("Copy Link") { copyString(link.absoluteString) }
                                    Button("Show QR Code") { qr = QRTarget(title: url.lastPathComponent, url: link) }
                                }
                                if isPrivate {
                                    Button("Make Public (list at the domain)") { model.setPrivate(url, false) }
                                    Button("New Private Link (old one stops working)") { model.setPrivate(url, true) }
                                } else {
                                    Button("Make Private") { model.setPrivate(url, true) }
                                }
                                Button("Remove") { model.remove(url) }
                            }
                            .onTapGesture {
                                withAnimation(.easeOut(duration: 0.15)) { expanded = expanded == url ? nil : url }
                            }
                        if expanded == url {
                            ItemPreview(url: url)
                                .padding(.bottom, 4)
                                .transition(.opacity)
                        }
                    }
                }
                dropZone(compact: !model.items.isEmpty)
            }
            if let error = model.serverError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.red)
                    .padding(.horizontal, 6)
            }
        }
    }

    // MARK: Port mode

    private var appCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.left.arrow.right")
                    .foregroundStyle(.secondary)
                Text("localhost:")
                    .foregroundStyle(.secondary)
                TextField("3000", value: $model.targetPort, format: .number.grouping(.never))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 70)
                Spacer()
            }
            .font(.system(size: 13, weight: .medium).monospaced())

            HStack(spacing: 6) {
                Circle().fill(portColor).frame(width: 7, height: 7)
                Text(portStatus)
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)

            Text("Every request goes to localhost:\(String(model.targetPort)), which sees Host: localhost (the public host is in X-Forwarded-Host).")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)))
    }

    private var portColor: Color {
        switch model.portListening {
        case true?: .green
        case false?: .orange
        case nil: .secondary
        }
    }

    private var portStatus: String {
        switch model.portListening {
        case true?: "Something is running on port \(String(model.targetPort))"
        case false?: "Nothing is running on port \(String(model.targetPort)) yet"
        case nil: "Checking…"
        }
    }

    private func subtitle(for url: URL) -> String {
        let folder = url.deletingLastPathComponent().path(percentEncoded: false)
        let home = model.displayHome.hasSuffix("/") ? model.displayHome : model.displayHome + "/"
        let short = folder.hasPrefix(home) ? "~/" + folder.dropFirst(home.count) : folder
        let trimmed = short.count > 1 && short.hasSuffix("/") ? String(short.dropLast()) : short
        return kind(of: url) == "folder" ? "Folder · \(trimmed)" : trimmed
    }

    /// The item's own URL on the live site, e.g. https://tmp.mthan.dev/song.mp3,
    /// or https://tmp.mthan.dev/<token>/song.mp3 when it's private.
    private func link(for url: URL) -> URL? {
        guard var base = model.publicURL else { return nil }
        if let token = model.token(for: url) { base = base.appending(path: token, directoryHint: .isDirectory) }
        let isDir = kind(of: url) == "folder"
        return base.appending(path: url.lastPathComponent, directoryHint: isDir ? .isDirectory : .notDirectory)
    }

    private func dropZone(compact: Bool) -> some View {
        Button(action: choose) {
            Group {
                if compact {
                    Label("Add files or folders", systemImage: "plus")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 8)
                } else {
                    VStack(spacing: 6) {
                        Image(systemName: "square.and.arrow.down")
                            .font(.system(size: 22, weight: .light))
                            .foregroundStyle(dropHover ? accent : .secondary)
                        Text("Drop files or folders")
                            .font(.system(size: 13, weight: .medium))
                        Text("or click to choose")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 26)
                }
            }
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(dropHover ? accent.opacity(0.14) : Color.primary.opacity(0.025))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(dropHover ? accent : Color.primary.opacity(0.15),
                                  style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onDrop(of: [.fileURL], isTargeted: $dropHover) { providers in
            for provider in providers {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    if let url { Task { @MainActor in model.add([url]) } }
                }
            }
            return !providers.isEmpty
        }
    }

    // MARK: Recent

    private var recentSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                SectionHeading(title: "Recent", detail: nil)
                Spacer()
                Button("Clear") {
                    withAnimation(.easeOut(duration: 0.15)) { model.clearRecent() }
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.trailing, 6)
                .help("Forget recently shared items")
            }
            VStack(spacing: 2) {
                ForEach(model.recent, id: \.self) { url in
                    ItemRow(url: url, subtitle: subtitle(for: url), dimmed: true, onAdd: { model.add([url]) })
                        .onTapGesture { model.add([url]) }
                        .help("Share again")
                }
            }
        }
    }

    // MARK: Actions

    private func copy(_ url: URL) {
        copyString(url.absoluteString)
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
    }

    private func copyString(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Share"
        NSApp.activate()
        if panel.runModal() == .OK { model.add(panel.urls) }
    }

    private func kind(of url: URL) -> String {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true ? "folder" : "file"
    }
}

// MARK: - Top bar

/// Name (links to GitHub), an Update button when a newer release is out, pin,
/// and the Activity and Settings buttons, on every page. Those two light up
/// while their page is open, and clicking one again goes back.
private struct TopBar: View {
    @Bindable var model: AppModel
    @Binding var page: Panel.Page

    var body: some View {
        HStack(spacing: 6) {
            Link(destination: Updates.repoURL) {
                HStack(spacing: 6) {
                    Image(nsImage: MenuBarIcon.live)
                        .renderingMode(.template)
                        .resizable()
                        .frame(width: 16, height: 16)
                        .foregroundStyle(accent)
                    Text("tmp")
                        .font(.system(size: 15, weight: .bold))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("tmp on GitHub")
            Spacer()
            if let update = model.updates.available {
                Link(destination: update.url) {
                    Text("Update \(update.version)")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(accent))
                }
                .buttonStyle(.plain)
                .help("A newer tmp is out: open the release on GitHub")
            }
            PinToggle(pinned: $model.pinned)
            HeaderIcon(systemName: "waveform.path.ecg", help: "Activity: who's getting what",
                       active: page == .activity) { toggle(.activity) }
                .overlay(alignment: .topTrailing) {
                    if model.activity.contains(where: { $0.state == .active }) {
                        Circle().fill(.green).frame(width: 7, height: 7).offset(x: -4, y: 4)
                    }
                }
            HeaderIcon(systemName: "gearshape", help: "Settings", active: page.isSettings) { toggle(.settings) }
            HeaderIcon(systemName: "power", help: "Quit tmp") { NSApplication.shared.terminate(nil) }
        }
        .padding(.leading, 18)
        .padding(.trailing, 10)
        .padding(.vertical, 10)
    }

    private func toggle(_ target: Panel.Page) {
        page = page == target ? .main : target
    }
}

extension Panel.Page {
    var isSettings: Bool {
        switch self {
        case .settings, .license: true
        default: false
        }
    }
}

// MARK: - Updates

/// "Version 0.1.0", what the last check found, and a button to check now.
private struct UpdateRow: View {
    let updates: Updates

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Version \(updates.current)")
                status.font(.system(size: 11))
            }
            Spacer()
            Button("Check for updates", action: updates.check)
                .controlSize(.small)
                .disabled(updates.state == .checking)
        }
    }

    @ViewBuilder private var status: some View {
        switch updates.state {
        case .idle:
            Text(" ").foregroundStyle(.secondary)
        case .checking:
            Text("Checking…").foregroundStyle(.secondary)
        case .upToDate:
            Text("Up to date").foregroundStyle(.secondary)
        case let .available(version, url):
            Link("\(version) is out: get it", destination: url).foregroundStyle(accent)
        case let .failed(reason):
            HStack(spacing: 4) {
                Text(reason).foregroundStyle(.secondary)
                Link("Releases", destination: Updates.releasesURL).foregroundStyle(accent)
            }
        }
    }
}

// MARK: - Settings page

private struct SettingsPage: View {
    @Bindable var model: AppModel
    let openLicense: (License) -> Void
    @State private var token = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Settings")
                .font(.system(size: 17, weight: .bold))
                .frame(height: 28)
                .padding(.horizontal, 18)
                .padding(.top, 2)
                .padding(.bottom, 12)

            Divider().opacity(0.5)

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 8) {
                        SectionHeading(title: "Named tunnel")
                        field("Hostname") {
                            TextField("tmp.mthan.dev", text: $model.hostname)
                        }
                        field(model.hasToken ? "Token · saved in Keychain" : "Token") {
                            SecureField(model.hasToken ? "paste to replace" : "paste tunnel token", text: $token)
                                .onSubmit(save)
                        }
                        HStack {
                            Button("Save token", action: save).disabled(token.isEmpty)
                            if model.hasToken {
                                Button("Remove", role: .destructive, action: model.removeToken)
                            }
                        }
                        .padding(.horizontal, 6)
                        Text("Zero Trust → Networks → Tunnels → your tunnel → Configure, then copy the token from the install command. Its Service URL must be http://localhost:28080.")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 6)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        SectionHeading(title: "Serving")
                        Toggle("New shares get a private link", isOn: $model.privateByDefault)
                            .padding(.horizontal, 6)
                        Text("Private items aren't listed at the domain, so nobody can find them by visiting it. They're only at their own link, which has a long random code in it. Use the lock on a row to switch.")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 6)
                        Toggle("Show dotfiles in listings", isOn: $model.showHidden)
                            .padding(.horizontal, 6)
                        Toggle("Serve index.html instead of a listing", isOn: $model.useIndex)
                            .padding(.horizontal, 6)
                        Text("Folders with an index.html show it as a page. When only one folder is shared, it becomes the whole site at /, so static sites work as is.")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 6)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        SectionHeading(title: "App")
                        Toggle("Launch tmp at login", isOn: $model.launchAtLogin)
                            .padding(.horizontal, 6)
                        if model.loginItemNeedsApproval {
                            HStack(spacing: 4) {
                                Text("Needs your OK in Login Items.")
                                Button("Open") { SMAppService.openSystemSettingsLoginItems() }
                                    .buttonStyle(.plain)
                                    .foregroundStyle(accent)
                            }
                            .font(.system(size: 11))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 6)
                        }
                        if let error = model.loginItemError {
                            Text(error)
                                .font(.system(size: 11))
                                .foregroundStyle(.red)
                                .padding(.horizontal, 6)
                        }
                        UpdateRow(updates: model.updates)
                            .padding(.horizontal, 6)
                    }

                    VStack(spacing: 6) {
                        Link(destination: Updates.repoURL) {
                            HStack(spacing: 4) {
                                Image(systemName: "chevron.left.forwardslash.chevron.right")
                                Text("tmp on GitHub")
                                Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .semibold))
                            }
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(accent)
                        }
                        .help("github.com/0xmthan/tmp")
                        HStack(spacing: 4) {
                            Image(systemName: "shippingbox")
                            Text("cloudflared \(model.cloudflaredVersion) · bundled")
                        }
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                        LicenseLinks(open: openLicense)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 8)
                }
                .padding(14)
            }
        }
    }

    private func field(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
            content().textFieldStyle(.roundedBorder)
        }
        .padding(.horizontal, 6)
    }

    private func save() {
        guard !token.isEmpty else { return }
        model.saveToken(token)
        token = ""
    }
}

// MARK: - Pieces

/// Keeps the panel open while you work elsewhere. Tilted pin when off,
/// upright and filled in the accent colour when on.
private struct PinToggle: View {
    @Binding var pinned: Bool
    @State private var hover = false

    var body: some View {
        Button {
            withAnimation(.spring(duration: 0.25)) { pinned.toggle() }
        } label: {
            Image(systemName: pinned ? "pin.fill" : "pin")
                .font(.system(size: 14, weight: .medium))
                .rotationEffect(.degrees(pinned ? 0 : 45))
                .foregroundStyle(pinned ? accent : (hover ? .primary : .secondary))
                .frame(width: 28, height: 28)
                .background(Circle().fill(pinned ? accent.opacity(0.15) : (hover ? Color.primary.opacity(0.08) : .clear)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(pinned ? "Unpin: close when clicking elsewhere" : "Pin: keep this open until you click the menu bar icon")
        .onHover { hover = $0 }
    }
}

private struct HeaderIcon: View {
    let systemName: String
    let help: String
    var active = false
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(active ? accent : (hover ? .primary : .secondary))
                .frame(width: 28, height: 28)
                .background(Circle().fill(active ? accent.opacity(0.15) : (hover ? Color.primary.opacity(0.08) : .clear)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
        .onHover { hover = $0 }
    }
}

struct SectionHeading: View {
    let title: String
    var detail: String? = nil
    var color: Color = .secondary

    var body: some View {
        HStack(spacing: 6) {
            Text(title.uppercased())
                .kerning(0.6)
            if let detail {
                Text(detail)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(Color.primary.opacity(0.08)))
            }
        }
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(color)
        .padding(.horizontal, 6)
    }
}

/// A shared or recent file/folder: thumbnail, name, where it lives, and
/// actions that appear on hover.
struct ItemRow: View {
    let url: URL
    let subtitle: String
    var dimmed = false
    /// nil for rows where it doesn't apply (recent).
    var isPrivate: Bool? = nil
    var onCopy: (() -> Void)? = nil
    var onQR: (() -> Void)? = nil
    var onTogglePrivate: (() -> Void)? = nil
    var onRemove: (() -> Void)? = nil
    var onAdd: (() -> Void)? = nil
    @State private var hover = false
    @State private var copied = false

    var body: some View {
        HStack(spacing: 10) {
            Thumbnail(url: url, size: CGSize(width: 32, height: 32))
                .opacity(dimmed ? 0.7 : 1)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(url.lastPathComponent)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(dimmed ? .secondary : .primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if isPrivate == true {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(accent)
                            .help("Private: not listed at the domain, only at its own link")
                    }
                }
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            Spacer(minLength: 0)
            HStack(spacing: 2) {
                if let onCopy {
                    RowIcon(systemName: copied ? "checkmark" : "link", help: "Copy link") {
                        onCopy()
                        copied = true
                        Task {
                            try? await Task.sleep(for: .seconds(1.5))
                            copied = false
                        }
                    }
                }
                if let onQR { RowIcon(systemName: "qrcode", help: "Show QR code", action: onQR) }
                if let onTogglePrivate, let isPrivate {
                    RowIcon(systemName: isPrivate ? "lock.fill" : "lock.open",
                            help: isPrivate ? "Private. Click to list it at the domain"
                                            : "Listed at the domain. Click to give it a private link",
                            action: onTogglePrivate)
                }
                if let onAdd { RowIcon(systemName: "plus.circle", help: "Share again", action: onAdd) }
                if let onRemove { RowIcon(systemName: "xmark", help: "Remove", action: onRemove) }
            }
            .opacity(hover ? 1 : 0)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 8).fill(hover ? Color.primary.opacity(0.06) : .clear))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
    }
}

private struct RowIcon: View {
    let systemName: String
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

private struct CardIcon: View {
    let systemName: String
    let help: String
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(hover ? .primary : .secondary)
                .frame(width: 26, height: 26)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(hover ? 0.1 : 0.05)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .onHover { hover = $0 }
    }
}

/// A still status light; a small spinner while connecting. No looping
/// animations: they keep replaying every time the panel opens.
private struct StatusDot: View {
    let color: Color
    let busy: Bool

    var body: some View {
        Group {
            if busy {
                ProgressView().controlSize(.mini)
            } else {
                Circle()
                    .fill(color)
                    .frame(width: 9, height: 9)
                    .shadow(color: color.opacity(0.6), radius: color == .green ? 3 : 0)
            }
        }
        .frame(width: 14, height: 14)
    }
}

struct License: Hashable {
    let name: String, kind: String, url: URL

    /// Empty under `swift run`.
    static let bundled = [("tmp", "MIT", "LICENSE"), ("cloudflared", "Apache-2.0", "cloudflared-LICENSE")]
        .compactMap { name, kind, file in
            Bundle.main.url(forResource: file, withExtension: nil).map { License(name: name, kind: kind, url: $0) }
        }

    /// Paragraphs unwrapped so they flow to the panel's width.
    var text: String {
        guard let raw = try? String(contentsOf: url, encoding: .utf8) else {
            return "Couldn't read \(url.lastPathComponent)."
        }
        return raw.components(separatedBy: "\n\n")
            .map { $0.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ") }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
    }
}

private struct LicenseLinks: View {
    let open: (License) -> Void

    var body: some View {
        if !License.bundled.isEmpty {
            HStack(spacing: 4) {
                Image(systemName: "doc.text")
                Text("Licenses:")
                ForEach(Array(License.bundled.enumerated()), id: \.offset) { index, license in
                    if index > 0 { Text("·") }
                    Button("\(license.name) (\(license.kind))") { open(license) }
                        .buttonStyle(.plain)
                        .underline()
                        .help("Show the \(license.name) license")
                }
            }
            .font(.system(size: 11))
            .foregroundStyle(.tertiary)
        }
    }
}

// MARK: - License page

private struct LicensePage: View {
    let license: License
    let back: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Button(action: back) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(accent)
                .help("Back to Settings")
                Text(license.name)
                    .font(.system(size: 17, weight: .bold))
                Text(license.kind)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.primary.opacity(0.08)))
            }
            .frame(height: 28)
            .padding(.horizontal, 12)
            .padding(.top, 2)
            .padding(.bottom, 12)

            Divider().opacity(0.5)

            ScrollView {
                Text(license.text)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
            }
        }
    }
}
