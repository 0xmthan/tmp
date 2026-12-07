import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI

/// A QR code for a URL, drawn with CoreImage (no dependencies).
enum QRCode {
    static func image(for string: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        // The raw output is one pixel per module; scale it up so it stays sharp.
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 12, y: 12)),
              let cg = CIContext().createCGImage(output, from: output.extent)
        else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: output.extent.width, height: output.extent.height))
    }
}

struct QRTarget: Identifiable, Equatable {
    let title: String
    let url: URL
    var id: String { url.absoluteString }
}

/// Full-panel card showing a QR code; click outside or Close to dismiss.
struct QRCard: View {
    let target: QRTarget
    let close: () -> Void
    @State private var copied = false

    var body: some View {
        ZStack {
            Rectangle()
                .fill(.black.opacity(0.35))
                .ignoresSafeArea()
                .onTapGesture(perform: close)

            VStack(spacing: 14) {
                Text(target.title)
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)

                if let image = QRCode.image(for: target.url.absoluteString) {
                    Image(nsImage: image)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 200, height: 200)
                        .padding(12)
                        .background(RoundedRectangle(cornerRadius: 12).fill(.white))
                }

                Text(target.url.absoluteString)
                    .font(.system(size: 11).monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .textSelection(.enabled)

                HStack(spacing: 10) {
                    Button(copied ? "Copied!" : "Copy Link") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(target.url.absoluteString, forType: .string)
                        copied = true
                    }
                    Button("Close", action: close)
                        .keyboardShortcut(.cancelAction)
                }
            }
            .padding(20)
            .frame(width: 290)
            .background(RoundedRectangle(cornerRadius: 16).fill(.regularMaterial))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.primary.opacity(0.1)))
            .shadow(radius: 20)
        }
    }
}
