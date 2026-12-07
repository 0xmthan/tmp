import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum TunnelMode: String, CaseIterable, Identifiable {
    case named = "tmp.mthan.dev"
    case quick = "Quick tunnel"
    var id: Self { self }
}

/// The drop-down panel. State here is UI-only for now: nothing is served yet.
struct Panel: View {
    @State private var target: URL?
    @State private var recent: [URL] = []
    @State private var mode: TunnelMode = .named
    @State private var cloudflared = "checking…"
    @State private var dropHover = false

    private let accent = Color(red: 0.55, green: 0.36, blue: 0.96)

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.5)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    exposingSection
                    tunnelSection
                    if !recent.isEmpty { recentSection }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 14)
            }
        }
        .frame(width: 340, height: 480)
        .task { cloudflared = await Cloudflared.version().map(shortVersion) ?? "not bundled" }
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
                Text(target == nil ? "idle" : "ready")
                    .foregroundStyle(target == nil ? Color.red.opacity(0.85) : Color.green)
            }
            .font(.system(size: 34, weight: .bold))
        }
        .padding(.horizontal, 20)
        .padding(.top, 14)
        .padding(.bottom, 12)
    }

    private var domainPicker: some View {
        Menu {
            Picker("Tunnel", selection: $mode) {
                ForEach(TunnelMode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 4) {
                Text(mode.rawValue)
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
    }

    private var moreMenu: some View {
        Menu {
            Button("Choose folder or file…", action: choose)
            if target != nil { Button("Stop exposing") { target = nil } }
            Divider()
            Button("Settings…") {}.disabled(true)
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

    // MARK: Sections

    private var exposingSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeading(title: "EXPOSING", detail: target == nil ? nil : "localhost:28080", color: accent)
            if let target {
                Row(dot: accent, caption: kind(of: target), title: target.lastPathComponent,
                    subtitle: target.deletingLastPathComponent().path(percentEncoded: false))
                    .contextMenu { Button("Stop exposing") { self.target = nil } }
            } else {
                dropZone
            }
        }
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
                if let url { Task { @MainActor in expose(url) } }
            }
            return true
        }
    }

    private var tunnelSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeading(title: "TUNNEL", detail: nil, color: .secondary)
            Row(dot: .gray, caption: "offline", title: mode.rawValue,
                subtitle: mode == .named ? "named tunnel · needs token" : "random *.trycloudflare.com URL")
            Row(dot: .teal, caption: "bundled", title: "cloudflared", subtitle: cloudflared)
        }
    }

    private var recentSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeading(title: "RECENT", detail: nil, color: .secondary)
            ForEach(recent, id: \.self) { url in
                Row(dot: .brown, caption: kind(of: url), title: url.lastPathComponent, subtitle: nil)
                    .onTapGesture { expose(url) }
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
        if panel.runModal() == .OK, let url = panel.url { expose(url) }
    }

    private func expose(_ url: URL) {
        if let old = target, old != url {
            recent.removeAll { $0 == old }
            recent.insert(old, at: 0)
            recent = Array(recent.prefix(5))
        }
        recent.removeAll { $0 == url }
        target = url
    }

    private func kind(of url: URL) -> String {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true ? "folder" : "file"
    }

    /// "cloudflared version 2026.11.2 (built …)" -> "2026.11.2"
    private func shortVersion(_ line: String) -> String {
        line.split(separator: " ").dropFirst(2).first.map(String.init) ?? line
    }
}

// MARK: - Pieces

private struct SectionHeading: View {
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

private struct Row: View {
    let dot: Color
    let caption: String
    let title: String
    let subtitle: String?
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
                        .lineLimit(1)
                        .truncationMode(.head)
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
