import AppKit
import AVFoundation
import SwiftUI

/// SwiftUI wrapper around the AppKit `AVPlayerView` host. Replaces SwiftUI's `VideoPlayer`
/// (`_AVKit_SwiftUI`), which crashed on launch of playback in SwiftPM builds.
struct StreamPlayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> PlayerHostView {
        let view = PlayerHostView(frame: .zero)
        view.attach(player)
        return view
    }

    func updateNSView(_ view: PlayerHostView, context: Context) {
        // Identity check inside `attach` keeps re-renders from touching playback.
        view.attach(player)
    }

    static func dismantleNSView(_ view: PlayerHostView, coordinator: ()) {
        view.tearDown()
    }
}
