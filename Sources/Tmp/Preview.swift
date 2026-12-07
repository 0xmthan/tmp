import AppKit
import QuickLookThumbnailing
import SwiftUI

/// QuickLook thumbnails (the same ones Finder shows), cached by path and size.
@MainActor
final class Thumbnails {
    static let shared = Thumbnails()
    private let cache = NSCache<NSString, NSImage>()

    func image(for url: URL, size: CGSize) async -> NSImage? {
        let key = "\(url.path)|\(Int(size.width))x\(Int(size.height))" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let request = QLThumbnailGenerator.Request(
            fileAt: url, size: size,
            scale: NSScreen.main?.backingScaleFactor ?? 2,
            representationTypes: .all) // falls back to the file's icon
        let cg: CGImage? = await withCheckedContinuation { done in
            QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { rep, _ in
                done.resume(returning: rep?.cgImage)
            }
        }
        guard let cg else { return nil }
        let image = NSImage(cgImage: cg, size: .zero)
        cache.setObject(image, forKey: key)
        return image
    }
}

/// A file's thumbnail, loaded in the background.
struct Thumbnail: View {
    let url: URL
    let size: CGSize
    var corner: CGFloat = 6
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            } else {
                RoundedRectangle(cornerRadius: corner).fill(Color.primary.opacity(0.06))
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: corner))
        .task(id: url) { image = await Thumbnails.shared.image(for: url, size: size) }
    }
}

/// The expanded preview under a shared row: a big thumbnail for a file, or a
/// peek at the first few things inside a folder.
struct ItemPreview: View {
    let url: URL
    @State private var contents: [URL] = []
    @State private var total = 0

    private var isDir: Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }

    var body: some View {
        Group {
            if isDir { folderPeek } else { filePreview }
        }
        .padding(10)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.05)))
        .padding(.horizontal, 6)
    }

    private var filePreview: some View {
        VStack(spacing: 6) {
            Thumbnail(url: url, size: CGSize(width: 280, height: 180), corner: 8)
            Text(fileInfo)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
        .onTapGesture(count: 2) { NSWorkspace.shared.open(url) }
        .help("Double-click to open")
    }

    private var fileInfo: String {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { humanSize(Int64($0)) }
        return [url.pathExtension.uppercased(), size].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private var folderPeek: some View {
        VStack(alignment: .leading, spacing: 8) {
            if contents.isEmpty {
                Text(total == 0 ? "Empty folder" : "Loading…")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 10) {
                    ForEach(contents, id: \.self) { item in
                        VStack(spacing: 3) {
                            Thumbnail(url: item, size: CGSize(width: 52, height: 52))
                            Text(item.lastPathComponent)
                                .font(.system(size: 10))
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .foregroundStyle(.secondary)
                        }
                        .help(item.lastPathComponent)
                        .onTapGesture(count: 2) { NSWorkspace.shared.open(item) }
                    }
                }
                Text(total > contents.count ? "\(total) items · showing \(contents.count)" : (total == 1 ? "1 item" : "\(total) items"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
            }
        }
        .task(id: url) {
            // Hidden files are skipped here, matching what visitors see.
            let all = (try? FileManager.default.contentsOfDirectory(
                at: url, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
            let sorted = all.sorted {
                $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
            }
            total = sorted.count
            contents = Array(sorted.prefix(8))
        }
    }
}
