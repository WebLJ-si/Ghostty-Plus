import AppKit
import AVKit
import PDFKit
import QuickLookThumbnailing
import UniformTypeIdentifiers

/// ghostty+ inline-media: looks at pictures, videos and PDFs inside the terminal window.
/// Files are untrusted (see `MediaStore`): they are only displayed, and PDF links do nothing.
final class MediaViewer: NSView, PDFViewDelegate {
    private static weak var current: MediaViewer?

    private let urls: [URL]
    private var index: Int
    private let title = NSTextField(labelWithString: "")
    private let stage = NSView()
    private let strip = NSStackView()
    private var zoomButtons: [NSButton] = []
    private var monitor: Any?
    private weak var previousResponder: NSResponder?

    static func show(_ urls: [URL], index: Int, in window: NSWindow? = NSApp.keyWindow ?? NSApp.mainWindow) {
        guard urls.indices.contains(index), let window,
              let content = window.contentView else { return NSSound.beep() }
        current?.close()
        let viewer = MediaViewer(urls: urls, index: index)
        viewer.frame = content.bounds
        viewer.autoresizingMask = [.width, .height]
        viewer.previousResponder = window.firstResponder
        content.addSubview(viewer)
        window.makeFirstResponder(viewer)
        viewer.watchKeys()
        viewer.select(index)
        current = viewer
    }

    private init(urls: [URL], index: Int) {
        self.urls = urls
        self.index = index
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 0.09, alpha: 1).cgColor
        appearance = NSAppearance(named: .darkAqua)
        build()
    }

    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { true }
    // Nothing under the viewer gets clicks or scrolls.
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}
    override func scrollWheel(with event: NSEvent) {}

    // MARK: - Layout

    private func build() {
        zoomButtons = [
            button("minus.magnifyingglass", "Zoom out (−)", #selector(zoomOut)),
            button("arrow.up.left.and.arrow.down.right", "Fit to window (0)", #selector(zoomFit)),
            button("plus.magnifyingglass", "Zoom in (+)", #selector(zoomIn)),
        ]
        title.lineBreakMode = .byTruncatingMiddle
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let bar = NSStackView(views: [title, spacer] + zoomButtons + [
            button("folder", "Show in Finder", #selector(reveal)),
            button("xmark", "Close (Esc)", #selector(close)),
        ])
        bar.spacing = 12

        strip.spacing = 8
        let scroller = NSScrollView()
        scroller.drawsBackground = false
        scroller.hasHorizontalScroller = true
        scroller.scrollerStyle = .overlay
        scroller.documentView = strip
        strip.translatesAutoresizingMaskIntoConstraints = false
        if urls.count > 1 {
            for (i, url) in urls.enumerated() { strip.addArrangedSubview(thumbnail(url, i)) }
        }

        for view in [bar, stage, scroller] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor, constant: 10),
            bar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            bar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            stage.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 10),
            stage.leadingAnchor.constraint(equalTo: leadingAnchor),
            stage.trailingAnchor.constraint(equalTo: trailingAnchor),
            stage.bottomAnchor.constraint(equalTo: scroller.topAnchor),
            scroller.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            scroller.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            scroller.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            scroller.heightAnchor.constraint(equalToConstant: urls.count > 1 ? 80 : 0),
            strip.topAnchor.constraint(equalTo: scroller.contentView.topAnchor, constant: 8),
            strip.leadingAnchor.constraint(equalTo: scroller.contentView.leadingAnchor),
            strip.heightAnchor.constraint(equalToConstant: 64),
        ])
    }

    private func button(_ symbol: String, _ label: String, _ action: Selector) -> NSButton {
        let button = NSButton(
            image: NSImage(systemSymbolName: symbol, accessibilityDescription: label) ?? NSImage(),
            target: self, action: action)
        button.bezelStyle = .accessoryBarAction
        button.toolTip = label
        button.setAccessibilityLabel(label)
        return button
    }

    private func thumbnail(_ url: URL, _ i: Int) -> NSButton {
        let button = NSButton(
            image: NSWorkspace.shared.icon(forFile: url.path), target: self, action: #selector(pick(_:)))
        button.tag = i
        button.isBordered = false
        button.imageScaling = .scaleProportionallyUpOrDown
        button.toolTip = url.lastPathComponent
        button.setAccessibilityLabel(url.lastPathComponent)
        button.wantsLayer = true
        button.layer?.cornerRadius = 6
        button.widthAnchor.constraint(equalToConstant: 84).isActive = true
        button.heightAnchor.constraint(equalToConstant: 64).isActive = true
        let request = QLThumbnailGenerator.Request(
            fileAt: url, size: CGSize(width: 168, height: 128), scale: 1, representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak button] result, _ in
            guard let image = result?.nsImage else { return }
            DispatchQueue.main.async { button?.image = image }
        }
        return button
    }

    // MARK: - Showing a file

    func select(_ new: Int) {
        guard urls.indices.contains(new) else { return }
        index = new
        let url = urls[index]
        stage.subviews.forEach { ($0 as? AVPlayerView)?.player?.pause(); $0.removeFromSuperview() }

        let type = UTType(filenameExtension: url.pathExtension.lowercased())
        let view: NSView
        if type?.conforms(to: .pdf) == true {
            let pdf = PDFView()
            pdf.delegate = self
            pdf.document = PDFDocument(url: url)
            pdf.autoScales = true
            pdf.backgroundColor = .clear
            view = pdf
        } else if type?.conforms(to: .movie) == true {
            let player = AVPlayerView()
            player.player = AVPlayer(url: url)
            view = player
        } else {
            view = ZoomView(image: NSImage(contentsOf: url) ?? NSImage())
        }
        view.frame = stage.bounds
        view.autoresizingMask = [.width, .height]
        stage.addSubview(view)

        zoomButtons.forEach { $0.isHidden = view is AVPlayerView }
        title.stringValue = urls.count > 1
            ? "\(index + 1) of \(urls.count)   \(url.lastPathComponent)" : url.lastPathComponent
        for case let (i, button as NSButton) in strip.arrangedSubviews.enumerated() {
            button.layer?.borderWidth = i == index ? 2 : 0
            button.layer?.borderColor = NSColor.controlAccentColor.cgColor
            if i == index { button.scrollToVisible(button.bounds) }
        }
    }

    func pdfViewWillClick(onLink sender: PDFView, with url: URL) {}

    // MARK: - Actions

    @objc private func pick(_ sender: NSButton) { select(sender.tag) }
    @objc private func reveal() { NSWorkspace.shared.activateFileViewerSelecting([urls[index]]) }
    @objc private func zoomIn() { zoom(1.25) }
    @objc private func zoomOut() { zoom(0.8) }

    @objc private func zoomFit() {
        if let pdf = stage.subviews.first as? PDFView { pdf.autoScales = true }
        (stage.subviews.first as? ZoomView)?.fit()
    }

    private func zoom(_ factor: CGFloat) {
        if let pdf = stage.subviews.first as? PDFView { pdf.scaleFactor *= factor }
        (stage.subviews.first as? ZoomView)?.zoom(by: factor)
    }

    @objc func close() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        stage.subviews.forEach { ($0 as? AVPlayerView)?.player?.pause() }
        let window = window
        removeFromSuperview()
        window?.makeFirstResponder(previousResponder)
    }

    /// Keys work wherever the focus is inside the viewer's window, and none reach the terminal.
    private func watchKeys() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.window,
                  !event.modifierFlags.contains(.command) else { return event }
            switch (event.keyCode, event.charactersIgnoringModifiers) {
            case (53, _): self.close()
            case (123, _): self.select(self.index - 1)
            case (124, _): self.select(self.index + 1)
            case (_, "+"), (_, "="): self.zoomIn()
            case (_, "-"): self.zoomOut()
            case (_, "0"): self.zoomFit()
            case (49, _):
                let player = (self.stage.subviews.first as? AVPlayerView)?.player
                if player?.rate == 0 { player?.play() } else { player?.pause() }
            default: break
            }
            return nil
        }
    }
}

/// An image that pinches, Cmd-scrolls and double-clicks to zoom, and drags to pan.
private final class ZoomView: NSScrollView {
    /// Whether the image follows the window size.
    private var fitted = true

    init(image: NSImage) {
        super.init(frame: .zero)
        let pixels = image.representations.first.map { NSSize(width: $0.pixelsWide, height: $0.pixelsHigh) }
        let size = pixels.flatMap { $0.width > 0 && $0.height > 0 ? $0 : nil } ?? image.size
        let picture = PanView(frame: NSRect(origin: .zero, size: size))
        picture.image = image
        picture.imageScaling = .scaleProportionallyUpOrDown
        contentView = CenteringClipView()
        documentView = picture
        drawsBackground = false
        hasVerticalScroller = true
        hasHorizontalScroller = true
        autohidesScrollers = true
        scrollerStyle = .overlay
        allowsMagnification = true
        minMagnification = 0.02
        maxMagnification = 32
        NotificationCenter.default.addObserver(
            self, selector: #selector(userZoomed), name: NSScrollView.willStartLiveMagnifyNotification, object: self)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        if fitted { fit() }
    }

    func fit() {
        fitted = true
        guard let size = documentView?.frame.size, size.width > 0, size.height > 0,
              frame.width > 0, frame.height > 0 else { return }
        // Small pictures stay at their own size.
        magnification = min(frame.width / size.width, frame.height / size.height, 1)
    }

    func zoom(by factor: CGFloat) {
        userZoomed()
        let center = NSPoint(x: documentVisibleRect.midX, y: documentVisibleRect.midY)
        setMagnification(magnification * factor, centeredAt: center)
    }

    @objc private func userZoomed() { fitted = false }

    func toggle(at point: NSPoint) {
        if !fitted { return fit() }
        userZoomed()
        setMagnification(max(1, magnification * 3), centeredAt: point)
    }

    override func scrollWheel(with event: NSEvent) {
        guard event.modifierFlags.contains(.command), let documentView else { return super.scrollWheel(with: event) }
        userZoomed()
        setMagnification(
            magnification * (1 + event.scrollingDeltaY * 0.01),
            centeredAt: documentView.convert(event.locationInWindow, from: nil))
    }
}

private final class PanView: NSImageView {
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            (enclosingScrollView as? ZoomView)?.toggle(at: convert(event.locationInWindow, from: nil))
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let scroll = enclosingScrollView else { return }
        let clip = scroll.contentView
        var bounds = clip.bounds
        bounds.origin.x -= event.deltaX / scroll.magnification
        bounds.origin.y += (clip.isFlipped ? -event.deltaY : event.deltaY) / scroll.magnification
        clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
        scroll.reflectScrolledClipView(clip)
    }
}

/// Keeps a picture smaller than the window in the middle of it.
private final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposed: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposed)
        guard let size = documentView?.frame.size else { return rect }
        if rect.width > size.width { rect.origin.x = (size.width - rect.width) / 2 }
        if rect.height > size.height { rect.origin.y = (size.height - rect.height) / 2 }
        return rect
    }
}
