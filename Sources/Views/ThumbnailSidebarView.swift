// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright © 2026 Jia Liu

import AppKit

/// A scrollable thumbnail sidebar shown on the left side of the viewer window.
/// Displays thumbnails of all loaded images; clicking a thumbnail switches to that image.
class ThumbnailSidebarView: NSView {
    /// Callback when a thumbnail is clicked, passing the index.
    var onThumbnailClick: ((Int) -> Void)?

    /// The current image index (highlighted).
    var currentIndex: Int = 0 {
        didSet {
            highlightCurrentIndex()
        }
    }

    private var imageURLs: [URL] = []
    private let scrollView = NSScrollView()
    private let stackView = NSStackView()
    private var thumbnailButtons: [NSButton] = []
    /// Thumbnail size (width and height).
    static let thumbnailSize: CGFloat = 80
    /// Spacing between thumbnails.
    static let spacing: CGFloat = 8
    /// Padding around the content.
    static let padding: CGFloat = 8

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupViews()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupViews() {
        wantsLayer = true
        layer?.backgroundColor = NSColor(red: 0.15, green: 0.15, blue: 0.15, alpha: 0.95).cgColor

        // ScrollView configuration
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false

        // StackView for thumbnails
        stackView.orientation = .vertical
        stackView.alignment = .centerX
        stackView.spacing = Self.spacing
        stackView.edgeInsets = NSEdgeInsets(top: Self.padding, left: Self.padding, bottom: Self.padding, right: Self.padding)
        stackView.translatesAutoresizingMaskIntoConstraints = false

        let clipView = NSClipView()
        clipView.documentView = stackView
        clipView.drawsBackground = false
        scrollView.contentView = clipView

        addSubview(scrollView)
    }

    override func layout() {
        super.layout()
        scrollView.frame = bounds
        // Update stackView height to fit all content
        let fittingHeight = stackView.fittingSize.height
        let width = bounds.width - Self.padding * 2
        stackView.frame = NSRect(x: Self.padding, y: 0, width: width, height: max(fittingHeight, bounds.height))
    }

    /// Update the thumbnail list with new URLs.
    func setImageURLs(_ urls: [URL]) {
        imageURLs = urls
        rebuildThumbnails()
    }

    private func rebuildThumbnails() {
        // Remove existing buttons
        for button in thumbnailButtons {
            button.removeFromSuperview()
        }
        thumbnailButtons.removeAll()

        // Create new buttons
        for (index, url) in imageURLs.enumerated() {
            let button = createThumbnailButton(for: url, at: index)
            thumbnailButtons.append(button)
            stackView.addArrangedSubview(button)
        }

        highlightCurrentIndex()
        needsLayout = true
    }

    private func createThumbnailButton(for url: URL, at index: Int) -> NSButton {
        let button = NSButton()
        button.target = self
        button.action = #selector(thumbnailClicked(_:))
        button.tag = index
        button.bezelStyle = .regularSquare
        button.isBordered = false
        button.wantsLayer = true
        button.layer?.cornerRadius = 6
        button.layer?.borderWidth = 2
        button.layer?.borderColor = NSColor.clear.cgColor

        let size = Self.thumbnailSize
        button.frame = NSRect(x: 0, y: 0, width: size, height: size)

        // Load thumbnail asynchronously
        loadThumbnail(for: url, into: button)

        return button
    }

    private func loadThumbnail(for url: URL, into button: NSButton) {
        // Check cache first
        if let cached = ImageCache.shared.image(for: url) {
            let thumbnail = resizeImagePreservingRatio(cached, maxSize: Self.thumbnailSize)
            button.image = thumbnail
            button.imagePosition = .imageOnly
            return
        }

        // Load asynchronously
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            if let image = NSImage(contentsOf: url) {
                let thumbnail = self.resizeImagePreservingRatio(image, maxSize: Self.thumbnailSize)
                DispatchQueue.main.async {
                    // Cache the thumbnail
                    ImageCache.shared.insert(thumbnail, for: url, scaled: true)
                    button.image = thumbnail
                    button.imagePosition = .imageOnly
                }
            }
        }
    }

    /// Resize image to fit within maxSize while preserving aspect ratio.
    private func resizeImagePreservingRatio(_ image: NSImage, maxSize: CGFloat) -> NSImage {
        let originalSize = image.size
        guard originalSize.width > 0, originalSize.height > 0 else { return image }

        let ratio = min(maxSize / originalSize.width, maxSize / originalSize.height)
        let newWidth = originalSize.width * ratio
        let newHeight = originalSize.height * ratio
        let newSize = NSSize(width: newWidth, height: newHeight)

        let newImage = NSImage(size: newSize)
        newImage.lockFocus()
        image.draw(in: NSRect(origin: .zero, size: newSize),
                   from: NSRect(origin: .zero, size: originalSize),
                   operation: .copy,
                   fraction: 1.0)
        newImage.unlockFocus()
        return newImage
    }

    private func resizeImage(_ image: NSImage, to size: NSSize) -> NSImage {
        let newImage = NSImage(size: size)
        newImage.lockFocus()
        image.draw(in: NSRect(origin: .zero, size: size),
                   from: NSRect(origin: .zero, size: image.size),
                   operation: .copy,
                   fraction: 1.0)
        newImage.unlockFocus()
        return newImage
    }

    @objc private func thumbnailClicked(_ sender: NSButton) {
        let index = sender.tag
        onThumbnailClick?(index)
    }

    private func highlightCurrentIndex() {
        for (index, button) in thumbnailButtons.enumerated() {
            if index == currentIndex {
                button.layer?.borderColor = NSColor.systemOrange.cgColor
            } else {
                button.layer?.borderColor = NSColor.clear.cgColor
            }
        }

        // Scroll to make current thumbnail visible
        if currentIndex >= 0, currentIndex < thumbnailButtons.count {
            let button = thumbnailButtons[currentIndex]
            scrollView.scrollToVisible(button.frame.insetBy(dx: 0, dy: -Self.spacing))
        }
    }

    /// Preferred width of the sidebar.
    static let preferredWidth: CGFloat = thumbnailSize + padding * 2 + 20 // extra for scrollbar
}
