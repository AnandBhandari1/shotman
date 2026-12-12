import AppKit
import AVKit
import ShotmanCore

@MainActor
enum PreviewWindow {
    private static var panel: NSPanel?
    private static var playerView: AVPlayerView?
    private static var imageView: NSImageView?
    private static let delegate = Delegate()

    static func show(url: URL) {
        releaseMedia()

        let isVideo = url.pathExtension.lowercased() == "mp4"
        let content: NSView
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens.first
        let backing = screen?.backingScaleFactor ?? 2
        var pixels = CGSize(width: 960, height: 720)
        if isVideo {
            let view = AVPlayerView()
            let asset = AVURLAsset(url: url)
            view.player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
            view.player?.play()
            playerView = view
            content = view
            if let track = asset.tracks(withMediaType: .video).first {
                let s = track.naturalSize.applying(track.preferredTransform)
                pixels = CGSize(width: abs(s.width), height: abs(s.height))
            }
        } else {
            let view = NSImageView()
            let image = NSImage(contentsOf: url)
            view.image = image
            view.imageScaling = .scaleProportionallyUpOrDown
            imageView = view
            content = view
            if let rep = image?.representations.first, rep.pixelsWide > 0, rep.pixelsHigh > 0 {
                pixels = CGSize(width: rep.pixelsWide, height: rep.pixelsHigh)
            }
        }
        let natural = CGSize(width: max(1, pixels.width / backing), height: max(1, pixels.height / backing))
        let fit = min(1, 480 / natural.width, 360 / natural.height)
        let size = NSSize(width: max(isVideo ? 320 : 420, natural.width * fit), height: max(120, natural.height * fit))
        let contentSize = NSSize(width: size.width, height: size.height + 44)

        let window: NSPanel
        if let existing = panel {
            window = existing
        } else {
            let created = NSPanel(contentRect: NSRect(origin: .zero, size: contentSize),
                                  styleMask: [.titled, .closable, .resizable, .nonactivatingPanel],
                                  backing: .buffered, defer: false)
            created.isReleasedWhenClosed = false
            created.hidesOnDeactivate = false
            created.becomesKeyOnlyIfNeeded = true
            created.level = .floating
            created.collectionBehavior = [.moveToActiveSpace]
            created.delegate = delegate
            panel = created
            window = created
        }
        window.title = url.lastPathComponent

        let close = { [weak window] in
            releaseMedia()
            window?.close()
        }
        var buttons: [NSButton] = []
        if !isVideo {
            buttons.append(ActionButton.make("Edit") {
                close()
                NSApp.activate(ignoringOtherApps: true)
                Editor.open(url: url)
            })
            buttons.append(ActionButton.make("Pin") {
                close()
                PinnedWindow.pin(url: url)
            })
            buttons.append(ActionButton.make("Copy") { Output.copyToClipboard(fileURL: url) })
        } else {
            buttons.append(ActionButton.make("Copy File") { Output.copyToClipboard(fileURL: url) })
        }
        buttons.append(ActionButton.make("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) })
        buttons.append(ActionButton.make("Close") { close() })

        let bar = NSStackView(views: buttons)
        bar.orientation = .horizontal
        bar.spacing = 8
        let root = NSStackView(views: [content, bar])
        root.orientation = .vertical
        root.spacing = 8
        root.edgeInsets = NSEdgeInsets(top: 0, left: 0, bottom: 10, right: 0)
        content.setContentHuggingPriority(.defaultLow, for: .horizontal)
        content.setContentHuggingPriority(.defaultLow, for: .vertical)
        content.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        content.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        window.contentView = root
        window.setContentSize(contentSize)

        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let f = window.frame
        window.setFrameOrigin(NSPoint(x: visible.maxX - f.width - 20, y: visible.minY + 20))
        window.orderFrontRegardless()
    }

    private static func releaseMedia() {
        playerView?.player?.pause()
        playerView?.player = nil
        playerView = nil
        imageView?.image = nil
        imageView = nil
        panel?.contentView = nil
    }

    @MainActor
    private final class Delegate: NSObject, NSWindowDelegate {
        func windowWillClose(_ notification: Notification) {
            PreviewWindow.releaseMedia()
        }
    }
}

@MainActor
final class ActionButton: NSButton {
    private var handler: (() -> Void)?

    static func make(_ title: String, _ handler: @escaping () -> Void) -> ActionButton {
        let b = ActionButton(title: title, target: nil, action: nil)
        b.handler = handler
        b.target = b
        b.action = #selector(fire)
        b.bezelStyle = .rounded
        return b
    }

    @objc private func fire() { handler?() }
}
