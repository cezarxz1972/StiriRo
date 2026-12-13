import AppKit
import AVFoundation
import AVKit

// This file deliberately does NOT import SwiftUI. Importing AVKit and SwiftUI in the same file
// activates the `_AVKit_SwiftUI` cross-import overlay, whose generic metadata crashed the app
// (`__swift_instantiateGenericMetadata` → `getSuperclassMetadata` → `swift::fatalError`) when
// AVKit was not loaded. The SwiftUI wrapper (`StreamPlayerView`) only sees this plain NSView.

/// AppKit host for a native `AVPlayerView` (inline controls, fullscreen button, PiP off).
@MainActor
final class PlayerHostView: NSView {
    private let playerView = AVPlayerView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        playerView.controlsStyle = .inline
        playerView.showsFullScreenToggleButton = true
        playerView.allowsPictureInPicturePlayback = false
        playerView.videoGravity = .resizeAspect
        playerView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(playerView)
        NSLayoutConstraint.activate([
            playerView.leadingAnchor.constraint(equalTo: leadingAnchor),
            playerView.trailingAnchor.constraint(equalTo: trailingAnchor),
            playerView.topAnchor.constraint(equalTo: topAnchor),
            playerView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// Shows `player`; does nothing if it is already attached (no reload on SwiftUI re-renders).
    func attach(_ player: AVPlayer?) {
        guard playerView.player !== player else { return }
        playerView.player = player
    }

    /// Detaches the player so AVPlayerView releases its layer and buffers. The player itself is
    /// paused and emptied by its owner (`StreamPlayerController.tearDown()`).
    func tearDown() {
        playerView.player?.pause()
        playerView.player = nil
        playerView.removeFromSuperview()
    }
}
