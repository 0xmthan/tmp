import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The popover under the menu bar icon.
struct Panel: View {
    @Bindable var model: AppModel
    @State private var showSettings = false

    var body: some View {
        Group {
            if showSettings {
                SettingsPage(model: model) { showSettings = false }
            } else {
                MainPage(model: model) { showSettings = true }
            }
        }
        .frame(width: 340, height: 480)
        .task {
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
    @State private var dropHover = false
    @State private var copied = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.5)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    exposingSection
                    tunnelSection
                    if !model.recent.isEmpty { recentSection }
                }
                .padding(14)
            }
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                domainPicker
                Spacer()
                moreMenu
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("tmp")
                Text(status.word).foregroundStyle(status.color)
            }
            .font(.system(size: 34, weight: .bold))
        }
        .padding(.horizontal, 20)
        .padding(.top, 14)
        .padding(.bottom, 12)
    }

    private var status: (word: String, color: Color) {
        switch model.tunnel {
        case .live: ("live", .green)
        case .starting: ("starting", .orange)
        case .failed: ("error", .red)
        case .off: model.target == nil ? ("idle", Color.red.opacity(0.85)) : ("ready", accent)
        }
    }

    private func label(for mode: TunnelMode) -> String {
        mode == .named ? model.hostname : "Quick tunnel"
    }

    private var domainPicker: some View {
        Menu {
            Picker("Tunnel", selection: $model.mode) {
                ForEach(TunnelMode.allCases) { Text(label(for: $0)).tag($0) }
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 4) {
                Text(label(for: model.mode))
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
            }
            .font(.system(size: 13, weight: .semibold))
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(Capsule().fill(Color.primary.opacity(0.1)))
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12)))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(model.tunnel.isRunning)
        .help(model.tunnel.isRunning ? "Stop the tunnel to switch" : "Which tunnel to use")
    }

    private var moreMenu: some View {
        Menu {
            Button("Choose folder or file…", action: choose)
            if model.target != nil { Button("Stop exposing", action: model.stopExposing) }
            Divider()
            Button("Settings…", action: openSettings)
            Divider()
            Button("Quit tmp") { NSApplication.shared.terminate(nil) }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    // MARK: Exposing

    private var exposingSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeading(title: "EXPOSING",
                           detail: model.target == nil ? nil : requestsText,
                           color: accent)
            if let target = model.target {
                Row(dot: accent, caption: kind(of: target), title: target.lastPathComponent,
                    subtitle: target.deletingLastPathComponent().path(percentEncoded: false))
                    .contextMenu {
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([target]) }
                        Button("Stop exposing", action: model.stopExposing)
                    }
            } else {
                dropZone
            }
            if let error = model.serverError {
                Text(error)
                    .font(.system(size: 12))
                    .foregroundStyle(.red)
                    .padding(.horizontal, 6)
            }
        }
    }

    private var requestsText: String {
        model.requests == 1 ? "1 request" : "\(model.requests) requests"
    }

    private var dropZone: some View {
        Button(action: choose) {
            VStack(spacing: 6) {
                Image(systemName: "arrow.down.doc")
                    .font(.system(size: 22, weight: .light))
                Text("Drop a folder or file")
                    .font(.system(size: 14, weight: .medium))
                Text("or click to choose")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 22)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .fill(dropHover ? accent.opacity(0.18) : Color.primary.opacity(0.04))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(dropHover ? accent : Color.secondary.opacity(0.4),
                                  style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onDrop(of: [.fileURL], isTargeted: $dropHover) { providers in
            guard let provider = providers.first else { return false }
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url { Task { @MainActor in model.expose(url) } }
            }
            return true
        }
    }

    // MARK: Tunnel

    private var tunnelSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeading(title: "TUNNEL", detail: nil, color: .secondary)
            tunnelRow
            goLiveButton
        }
    }

    @ViewBuilder private var tunnelRow: some View {
        switch model.tunnel {
        case .off:
            Row(dot: .gray, caption: "offline", title: label(for: model.mode),
                subtitle: model.mode == .named
                    ? (model.hasToken ? "named tunnel" : "named tunnel · add token in Settings")
                    : "random *.trycloudflare.com URL")
        case .starting:
            Row(dot: .orange, caption: "connecting…", title: label(for: model.mode), subtitle: nil)
        case .live(let url):
            Row(dot: .green, caption: copied ? "copied!" : "live · click to copy",
                title: url?.host() ?? label(for: model.mode),
                subtitle: model.target == nil ? "nothing exposed yet" : nil)
                .onTapGesture { copy(url) }
                .contextMenu {
                    Button("Copy URL") { copy(url) }
                    if let url { Button("Open in Browser") { NSWorkspace.shared.open(url) } }
                }
        case .failed(let message):
            Row(dot: .red, caption: "error", title: label(for: model.mode), subtitle: message, wrap: true)
        }
    }

    private var goLiveButton: some View {
        Button(action: model.toggleTunnel) {
            Text(model.tunnel.isRunning ? "Stop tunnel" : "Go live")
                .font(.system(size: 14, weight: .semibold))
                .frame(maxWidth: .infinity)
                .frame(height: 34)
                .foregroundStyle(model.tunnel.isRunning ? Color.primary : .white)
                .background(
                    Capsule().fill(model.tunnel.isRunning ? Color.primary.opacity(0.1) : accent)
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 6)
    }

    private func copy(_ url: URL?) {
        guard let url else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
    }

    // MARK: Recent

    private var recentSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeading(title: "RECENT", detail: nil, color: .secondary)
            ForEach(model.recent, id: \.self) { url in
                Row(dot: .brown, caption: kind(of: url), title: url.lastPathComponent, subtitle: nil)
                    .onTapGesture { model.expose(url) }
            }
        }
    }

    // MARK: Actions

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Expose"
        NSApp.activate()
        if panel.runModal() == .OK, let url = panel.url { model.expose(url) }
    }

    private func kind(of url: URL) -> String {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true ? "folder" : "file"
    }
}

// MARK: - Settings page

private struct SettingsPage: View {
    @Bindable var model: AppModel
    let close: () -> Void
    @State private var token = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Button(action: close) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Text("Settings").font(.system(size: 22, weight: .bold))
            }
            .padding(.horizontal, 14)
            .padding(.top, 14)
            .padding(.bottom, 12)

            Divider().opacity(0.5)

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 8) {
                        SectionHeading(title: "NAMED TUNNEL", detail: nil, color: accent)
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
                        SectionHeading(title: "SERVING", detail: nil, color: .secondary)
                        Toggle("Show dotfiles in listings", isOn: $model.showHidden)
                            .padding(.horizontal, 6)
                    }


                    HStack(spacing: 4) {
                        Image(systemName: "shippingbox")
                        Text("cloudflared \(model.cloudflaredVersion) · bundled")
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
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

struct SectionHeading: View {
    let title: String
    let detail: String?
    let color: Color

    var body: some View {
        HStack(spacing: 6) {
            Text(title).foregroundStyle(color)
            if let detail { Text(detail).foregroundStyle(color.opacity(0.8)).fontWeight(.regular) }
        }
        .font(.system(size: 15, weight: .bold))
        .padding(.horizontal, 6)
    }
}

struct Row: View {
    let dot: Color
    let caption: String
    let title: String
    let subtitle: String?
    var wrap = false
    @State private var hover = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Circle().fill(dot).frame(width: 12, height: 12).padding(.top, 4)
            VStack(alignment: .leading, spacing: 1) {
                Text(caption)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text(title)
                    .font(.system(size: 15))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(wrap ? 4 : 1)
                        .truncationMode(wrap ? .tail : .head)
                        .fixedSize(horizontal: false, vertical: wrap)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8).fill(hover ? Color.primary.opacity(0.07) : .clear))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
    }
}
