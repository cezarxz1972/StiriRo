import AppKit
import StiriCore
import SwiftUI

/// Reader toolbar „Partajează": the native macOS Share sheet (AirDrop, Messages, Mail, Notes)
/// and a local QR code to continue reading on the phone.
struct ReaderShareButton: View {
    let article: Article
    /// The headline as the reader shows it (the page's own title once extracted).
    let title: String

    @Environment(AppModel.self) private var model
    // `@State` is a macro in the macOS 27.2 SDK whose plugin ships only with Xcode, so state
    // is declared with the `State` property-wrapper type directly (see README).
    private let shareRequestState = State<Int>(initialValue: 0)
    private let showsQRState = State<Bool>(initialValue: false)

    var body: some View {
        Menu {
            Button("AirDrop / Partajează…", systemImage: "square.and.arrow.up") {
                shareRequestState.wrappedValue += 1
            }
            Button("Cod QR pentru telefon", systemImage: "qrcode") {
                showsQRState.wrappedValue = true
            }
            Divider()
            Button("Copiază link", systemImage: "link") { model.copyLink(article) }
        } label: {
            Label("Partajează", systemImage: "square.and.arrow.up")
        }
        .help("Trimite pe telefon: AirDrop, Mesaje, Mail, Notițe sau cod QR")
        .background(SharingPickerAnchor(url: article.url, title: title, request: shareRequestState.wrappedValue))
        .popover(isPresented: showsQRState.projectedValue, arrowEdge: .bottom) {
            QRCodePopover(url: article.url, title: title)
        }
    }
}

/// Invisible anchor that opens the real `NSSharingServicePicker` (AirDrop, Messages, Mail,
/// Notes…) next to the control it sits behind, each time `request` changes. Main-actor only;
/// nothing runs until the user asks.
struct SharingPickerAnchor: NSViewRepresentable {
    let url: URL
    let title: String
    /// Bumped by the button; the picker opens once per change (never on first render).
    let request: Int

    final class Coordinator {
        var handledRequest: Int
        init(request: Int) { handledRequest = request }
    }

    func makeCoordinator() -> Coordinator { Coordinator(request: request) }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        view.setAccessibilityElement(false)
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        guard request != context.coordinator.handledRequest else { return }
        context.coordinator.handledRequest = request
        let url = url, title = title
        // After the menu that asked for it has closed, so the picker is not dismissed with it.
        Task { @MainActor [weak view] in
            guard let view else { return }
            Self.showPicker(url: url, title: title, from: view)
        }
    }

    @MainActor
    static func showPicker(url: URL, title: String, from view: NSView) {
        // Canonical URL first (AirDrop opens it in Safari on the iPhone), then the headline.
        let picker = NSSharingServicePicker(items: [url as NSURL, title as NSString])
        if view.window != nil {
            picker.show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
        } else if let content = NSApp.keyWindow?.contentView {
            // Toolbar overflow menus have no anchor on screen: the window's top-right corner.
            let corner = NSRect(x: content.bounds.maxX - 60, y: content.bounds.maxY - 8, width: 1, height: 1)
            picker.show(relativeTo: corner, of: content, preferredEdge: .minY)
        }
    }
}
