import AppKit
import SwiftUI

/// Who's getting what: live counters, then one row per visitor (IP), most
/// recently active first. Click a visitor for their requests, and a request
/// for its full details.
struct ActivityPage: View {
    @Bindable var model: AppModel
    let close: () -> Void
    @State private var expanded: UUID?
    @State private var openVisitor: String?
    @State private var filesOnly = false

    private var shown: [RequestLog] {
        let all = model.activity.reversed()
        return filesOnly ? all.filter { $0.fileSize != nil } : Array(all)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            stats
                .padding(.horizontal, 14)
                .padding(.bottom, 10)
            Divider().opacity(0.5)
            if shown.isEmpty {
                empty
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(visitors) { visitor in
                            VisitorRow(visitor: visitor, open: openVisitor == visitor.id)
                                .onTapGesture {
                                    withAnimation(.easeOut(duration: 0.15)) {
                                        openVisitor = openVisitor == visitor.id ? nil : visitor.id
                                    }
                                }
                            if openVisitor == visitor.id {
                                VStack(spacing: 2) {
                                    ForEach(visitor.logs) { log in
                                        ActivityRow(log: log, expanded: expanded == log.id, inGroup: true)
                                            .onTapGesture {
                                                withAnimation(.easeOut(duration: 0.15)) {
                                                    expanded = expanded == log.id ? nil : log.id
                                                }
                                            }
                                    }
                                }
                                .padding(.leading, 18)
                                .padding(.bottom, 6)
                                .overlay(alignment: .leading) {
                                    Rectangle().fill(Color.primary.opacity(0.1)).frame(width: 1).padding(.leading, 23)
                                }
                                .transition(.opacity)
                            }
                        }
                    }
                    .padding(8)
                }
            }
        }
    }

    /// Requests grouped by IP, busiest-right-now first, then most recent.
    private var visitors: [Visitor] {
        Dictionary(grouping: shown, by: \.client)
            .map { Visitor(id: $0.key, logs: $0.value.sorted { $0.date > $1.date }) }
            .sorted {
                if $0.isActive != $1.isActive { return $0.isActive }
                return $0.lastSeen > $1.lastSeen
            }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Button(action: close) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Text("Activity").font(.system(size: 17, weight: .bold))
            Spacer()
            Toggle("Files only", isOn: $filesOnly)
                .toggleStyle(.button)
                .controlSize(.small)
                .help("Hide pages and folder listings")
            Button("Clear", action: model.clearActivity)
                .controlSize(.small)
                .disabled(model.activity.isEmpty)
        }
        .padding(.leading, 8)
        .padding(.trailing, 14)
        .padding(.vertical, 10)
    }

    // MARK: Stats

    private var stats: some View {
        let active = model.activity.filter { $0.state == .active }.count
        let visitors = Set(model.activity.map(\.client)).count
        let sent = model.activity.reduce(UInt64(0)) { $0 + $1.sent }
        return HStack(spacing: 8) {
            StatTile(value: "\(active)", label: "Now", tint: active > 0 ? .green : nil)
            StatTile(value: "\(visitors)", label: visitors == 1 ? "Visitor" : "Visitors")
            StatTile(value: humanSize(Int64(sent)), label: "Sent")
        }
    }

    private var empty: some View {
        VStack(spacing: 8) {
            Image(systemName: "waveform.path.ecg")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(.tertiary)
            Text("No requests yet")
                .font(.system(size: 13, weight: .medium))
            Text("When someone opens a link, it shows up here.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct StatTile: View {
    let value: String
    let label: String
    var tint: Color? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value)
                .font(.system(size: 17, weight: .semibold).monospacedDigit())
                .foregroundStyle(tint ?? .primary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(label.uppercased())
                .font(.system(size: 9, weight: .semibold))
                .kerning(0.5)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(0.05)))
    }
}

// MARK: - Row

private struct ActivityRow: View {
    let log: RequestLog
    let expanded: Bool
    /// Inside a visitor group the who/where line is already in the group header.
    var inGroup = false
    @State private var hover = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                DeviceIcon(device: log.agent.device, active: log.state == .active)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(log.name)
                            .font(.system(size: 13, weight: .medium))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        StatusBadge(status: log.status)
                        if log.isLikelyBot {
                            Tag(text: "Likely bot", color: .orange)
                                .help(log.botReasons.joined(separator: "\n"))
                        } else if log.isKnownBot {
                            Tag(text: "Bot", color: .secondary)
                        }
                        Spacer(minLength: 0)
                        TimelineView(.periodic(from: .now, by: 5)) { _ in
                            Text(ago(log.date))
                                .font(.system(size: 10).monospacedDigit())
                                .foregroundStyle(.tertiary)
                        }
                    }
                    if !inGroup {
                        Text(who)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    if log.method != "HEAD", log.reach != nil {
                        progress
                    } else {
                        Text(plainLine)
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            if expanded {
                RequestDetails(log: log)
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 9)
                .fill(expanded ? Color.primary.opacity(0.07) : (hover ? Color.primary.opacity(0.045) : .clear))
        )
        .contentShape(Rectangle())
        .onHover { hover = $0 }
    }

    private var who: String {
        let place = log.country.map { flag($0) + " " } ?? ""
        return "\(place)\(log.client) · \(log.agent.summary)"
    }

    private var plainLine: String {
        var parts = [log.method]
        if let opened = log.openedAs { parts.append(opened) }
        if log.bodyLength > 0 { parts.append(humanSize(Int64(log.bodyLength))) }
        return parts.joined(separator: " · ")
    }

    private var progress: some View {
        let reach = log.reach ?? 0
        let color: Color = switch log.state {
        case .active: accent
        case .done: .green
        case .stopped: .orange
        }
        return VStack(alignment: .leading, spacing: 3) {
            GeometryReader { geo in
                let start = log.fileSize.map { Double(log.rangeStart) / Double(max($0, 1)) } ?? 0
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.08))
                    // A range request covers start…reach of the file.
                    Capsule()
                        .fill(color)
                        .frame(width: max(3, geo.size.width * (reach - start)))
                        .offset(x: geo.size.width * start)
                }
            }
            .frame(height: 4)
            Text(progressText(reach))
                .font(.system(size: 10).monospacedDigit())
                .foregroundStyle(log.state == .stopped ? Color.orange : Color.secondary)
        }
    }

    private func progressText(_ reach: Double) -> String {
        let pct = "\(Int((reach * 100).rounded()))%"
        let size = log.fileSize.map { humanSize(Int64($0)) } ?? ""
        switch log.state {
        case .active:
            let speed = log.speed.map { " · \(humanSize(Int64($0)))/s" } ?? ""
            return "\(pct) of \(size)\(speed)"
        case .done:
            return log.rangeStart > 0 || log.bodyLength < (log.fileSize ?? 0)
                ? "Got \(humanSize(Int64(log.sent))) · up to \(pct) of \(size)"
                : "Complete · \(size)"
        case .stopped:
            return "Stopped at \(pct) of \(size)"
        }
    }
}

// MARK: - Visitor

/// Everything one IP asked for, newest first.
private struct Visitor: Identifiable {
    let id: String // the IP
    let logs: [RequestLog]

    var latest: RequestLog { logs[0] }
    var lastSeen: Date { latest.date }
    var isActive: Bool { logs.contains { $0.state == .active } }
    var sent: UInt64 { logs.reduce(0) { $0 + $1.sent } }
    var files: Int { Set(logs.filter { $0.fileSize != nil }.map(\.path)).count }
    var isLikelyBot: Bool { logs.contains(where: \.isLikelyBot) }
    var isKnownBot: Bool { logs.allSatisfy(\.isKnownBot) }

    /// "Safari on iPhone", or "Safari on iPhone +1" when several clients share the IP.
    var clients: String {
        var seen: [String] = []
        for log in logs where !seen.contains(log.agent.summary) { seen.append(log.agent.summary) }
        return seen.count > 1 ? "\(seen[0]) +\(seen.count - 1)" : seen[0]
    }

    var route: String {
        switch latest.route {
        case .cloudflare(let colo?): "via Cloudflare \(colo)"
        case .cloudflare(nil): "via Cloudflare"
        case .localNetwork: "local network"
        case .thisMac: "this Mac"
        }
    }
}

private struct VisitorRow: View {
    let visitor: Visitor
    let open: Bool
    @State private var hover = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            DeviceIcon(device: visitor.latest.agent.device, active: visitor.isActive)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if let c = visitor.latest.country { Text(flag(c)) }
                    Text(visitor.id)
                        .font(.system(size: 13, weight: .semibold).monospacedDigit())
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    if visitor.isLikelyBot {
                        Tag(text: "Likely bot", color: .orange)
                    } else if visitor.isKnownBot {
                        Tag(text: "Bot", color: .secondary)
                    }
                    Spacer(minLength: 0)
                    TimelineView(.periodic(from: .now, by: 5)) { _ in
                        Text(ago(visitor.lastSeen))
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                }
                Text("\(visitor.clients) · \(visitor.route)")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                HStack(spacing: 4) {
                    Text(summary)
                    if visitor.isActive {
                        Text("· downloading").foregroundStyle(accent)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .rotationEffect(.degrees(open ? 90 : 0))
                }
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 9)
                .fill(open ? Color.primary.opacity(0.07) : (hover ? Color.primary.opacity(0.045) : .clear))
        )
        .contentShape(Rectangle())
        .onHover { hover = $0 }
    }

    private var summary: String {
        let n = visitor.logs.count
        var parts = [n == 1 ? "1 request" : "\(n) requests"]
        let f = visitor.files
        if f > 0 { parts.append(f == 1 ? "1 file" : "\(f) files") }
        if visitor.sent > 0 { parts.append(humanSize(Int64(visitor.sent))) }
        return parts.joined(separator: " · ")
    }
}

private struct DeviceIcon: View {
    let device: UserAgent.Device
    let active: Bool

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 13))
            .foregroundStyle(active ? accent : .secondary)
            .frame(width: 30, height: 30)
            .background(Circle().fill(active ? accent.opacity(0.15) : Color.primary.opacity(0.06)))
    }

    private var symbol: String {
        switch device {
        case .phone: "iphone"
        case .tablet: "ipad"
        case .computer: "laptopcomputer"
        case .preview: "text.bubble"
        case .tool: "terminal"
        case .unknown: "questionmark"
        }
    }
}

private struct Tag: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Capsule().strokeBorder(color.opacity(0.5)))
            .fixedSize()
    }
}

private struct StatusBadge: View {
    let status: Int

    var body: some View {
        Text("\(status)")
            .font(.system(size: 9, weight: .bold).monospacedDigit())
            .foregroundStyle(color)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(Capsule().fill(color.opacity(0.15)))
    }

    private var color: Color {
        switch status {
        case 200..<300: .green
        case 300..<400: .secondary
        case 400..<500: .orange
        default: .red
        }
    }
}

// MARK: - Details

private struct RequestDetails: View {
    let log: RequestLog
    @State private var showHeaders = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 4) {
                ForEach(fields, id: \.0) { label, value in
                    GridRow {
                        Text(label)
                            .foregroundStyle(.secondary)
                            .gridColumnAlignment(.trailing)
                        Text(value)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .font(.system(size: 11))

            DisclosureGroup("All headers", isExpanded: $showHeaders) {
                Text(log.headers.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: "\n"))
                    .font(.system(size: 10).monospaced())
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 4)
            }
            .font(.system(size: 11))

            Button("Copy details") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(fields.map { "\($0.0): \($0.1)" }.joined(separator: "\n"), forType: .string)
            }
            .controlSize(.small)
        }
        .padding(.leading, 40)
    }

    private var fields: [(String, String)] {
        var f: [(String, String)] = []
        f.append(("When", log.date.formatted(date: .abbreviated, time: .standard)))
        f.append(("Visitor", log.client))
        if let c = log.country { f.append(("Country", "\(flag(c)) \(countryName(c))")) }
        f.append(("Route", route))
        f.append(("Client", log.agent.summary))
        if log.isLikelyBot {
            f.append(("Bot check", "Likely bot: " + log.botReasons.joined(separator: "; ")))
        } else if log.isKnownBot {
            f.append(("Bot check", "Declared bot (\(log.agent.browser))"))
        }
        f.append(("Request", "\(log.method) \(log.path)\(log.query.map { "?\($0)" } ?? "")"))
        f.append(("Status", "\(log.status) \(reasonPhrase(log.status))"))
        if let opened = log.openedAs { f.append(("Opened as", opened)) }
        if let type = log.contentType { f.append(("Type", type)) }
        if let range = log.range { f.append(("Range", range)) }
        if let size = log.fileSize { f.append(("File size", humanSize(Int64(size)))) }
        if log.bodyLength > 0 {
            let pct = Int((Double(log.sent) / Double(log.bodyLength) * 100).rounded())
            f.append(("Sent", "\(humanSize(Int64(log.sent))) of \(humanSize(Int64(log.bodyLength))) (\(pct)%)"))
        }
        f.append(("Took", duration))
        if let s = log.speed { f.append(("Speed", "\(humanSize(Int64(s)))/s average")) }
        f.append(("Result", result))
        if let ref = log.referer { f.append(("Came from", ref)) }
        if let ray = log.cfRay { f.append(("CF-Ray", ray)) }
        if let ua = log.rawUserAgent { f.append(("User-Agent", ua)) }
        return f
    }

    private var route: String {
        switch log.route {
        case .cloudflare(let colo?): "Cloudflare tunnel · \(colo) data centre"
        case .cloudflare(nil): "Cloudflare tunnel"
        case .localNetwork: "Local network (direct)"
        case .thisMac: "This Mac"
        }
    }

    private var duration: String {
        let d = log.duration
        return d < 1 ? "\(Int(d * 1000)) ms" : String(format: "%.1f s", d)
    }

    private var result: String {
        switch log.state {
        case .active: "Still downloading"
        case .done: "Finished"
        case .stopped: "Stopped early (closed or cancelled)"
        }
    }
}

private func ago(_ date: Date) -> String {
    let s = Int(Date().timeIntervalSince(date))
    if s < 10 { return "now" }
    if s < 60 { return "\(s)s" }
    if s < 3600 { return "\(s / 60)m" }
    if s < 86400 { return "\(s / 3600)h" }
    return "\(s / 86400)d"
}
