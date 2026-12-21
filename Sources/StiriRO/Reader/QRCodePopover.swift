import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import StiriCore
import SwiftUI

/// „Cod QR pentru telefon": the article's link as a QR code, generated on this Mac with
/// CoreImage (no QR server, no network). One module per pixel, scaled up with nearest-neighbour
/// sampling so every edge stays razor-sharp, always dark on a white plate with a wide quiet zone,
/// so the iPhone Camera reads it instantly in Light and Dark Mode.
struct QRCodePopover: View {
    let url: URL
    let title: String

    // `@State` is a macro in the macOS 27.2 SDK whose plugin ships only with Xcode, so state
    // is declared with the `State` property-wrapper type directly (see README).
    private let imageState = State<NSImage?>(initialValue: nil)

    private static let codeSide: Double = 216
    /// About four modules of a typical article URL's code: the quiet zone scanners expect.
    private static let quietZone: Double = 26

    var body: some View {
        VStack(spacing: 12) {
            Text("Scanează cu camera telefonului")
                .font(.headline)
            Group {
                if let image = imageState.wrappedValue {
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.none)
                        .antialiased(false)
                        .frame(width: Self.codeSide, height: Self.codeSide)
                        .accessibilityLabel("Cod QR pentru \(url.absoluteString)")
                } else {
                    Image(systemName: "qrcode")
                        .font(.system(size: 60))
                        .foregroundStyle(.black.opacity(0.3))
                        .frame(width: Self.codeSide, height: Self.codeSide)
                }
            }
            .padding(Self.quietZone)
            .background(.white, in: .rect(cornerRadius: Theme.cornerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous).strokeBorder(.black.opacity(0.08), lineWidth: 1)
            }

            VStack(spacing: 3) {
                Text(title)
                    .font(.callout.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                Text(ExternalURL.domain(of: url))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Label("Generat local, fără internet", systemImage: "lock.shield")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(20)
        .frame(width: Self.codeSide + Self.quietZone * 2 + 40)
        .onAppear {
            // One-shot, on demand: a few microseconds of CPU, nothing retained afterwards.
            if imageState.wrappedValue == nil { imageState.wrappedValue = QRCodeRenderer.image(for: url.absoluteString) }
        }
    }
}

/// Local QR rendering with CoreImage's built-in generator.
@MainActor
enum QRCodeRenderer {
    /// CPU renderer: the bitmap is a few dozen pixels, not worth waking the GPU.
    private static let context = CIContext(options: [.useSoftwareRenderer: true, .cacheIntermediates: false])

    /// The code at one pixel per module (sharp scaling is left to `.interpolation(.none)`).
    static func image(for string: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        // "M" (15 %): denser codes than "H" for long URLs, still robust on a screen.
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let extent = output.extent.integral
        guard let cgImage = context.createCGImage(output, from: extent) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: extent.width, height: extent.height))
    }
}
