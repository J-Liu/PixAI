// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright © 2026 Jia Liu

import AppKit
import UniformTypeIdentifiers

/// Content container for a viewer window.
///
/// All children are positioned EXPLICITLY in `layoutChildren()`, which is called
/// from both `layout()` and `setFrameSize(_:)`. No autoresizing masks are used:
/// per Apple's documentation, autoresizing recomputes subview frames relative to
/// the superview's OLD size, so a container that starts at zero size produces
/// undefined (broken) layouts. Explicit re-layout on every resize is deterministic.
///
/// AppKit's default coordinate system is NON-flipped: origin at the bottom-left
/// corner, y increases upward (see NSView.isFlipped).
class ViewerContainerView: NSView {
    var imageView: ZoomableImageView?
    var statusBar: StatusBarView?
    var toolbar: AutoHideToolbar?
    var placeholder: PlaceholderView?
    var keyboardHandler: KeyboardHandlerView?
    /// Shown centered in the image area when the current file cannot be decoded.
    var unsupportedView: NSView?
    /// Interactive crop rectangle overlay (exactly over the image view).
    var cropOverlay: NSView?
    /// Left edge navigation button (auto-hides).
    var leftNavButton: NavigationButtonView?
    /// Right edge navigation button (auto-hides).
    var rightNavButton: NavigationButtonView?
    /// Thumbnail sidebar shown on the left side.
    var thumbnailSidebar: ThumbnailSidebarView?
    private let onDrop: ([URL]) -> Void

    /// Height of the bottom status bar.
    static let statusBarHeight: CGFloat = 28
    /// Width of the floating toolbar (15 buttons + dividers).
    static let toolbarWidth: CGFloat = 1108
    /// Distance of the toolbar above the status bar.
    static let toolbarBottomInset: CGFloat = 20
    /// Width of the thumbnail sidebar.
    static let sidebarWidth: CGFloat = ThumbnailSidebarView.preferredWidth

    init(onDrop: @escaping ([URL]) -> Void) {
        self.onDrop = onDrop
        super.init(frame: .zero)
        registerForDraggedTypes(DragDropHelper.draggedTypes)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        layoutChildren()
    }

    /// Runs on every resize (including the initial sizing when this view becomes
    /// the window's content view).
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        layoutChildren()
    }

    /// Position all children based on the current bounds.
    func layoutChildren() {
        let b = bounds.size
        guard b.width > 0, b.height > 0 else { return }
        let statusH = Self.statusBarHeight

        // Determine sidebar offset
        let sidebarW: CGFloat = thumbnailSidebar != nil ? Self.sidebarWidth : 0
        let contentX = sidebarW
        let contentW = b.width - sidebarW

        // Thumbnail sidebar: full height on the left edge.
        if let thumbnailSidebar {
            thumbnailSidebar.frame = NSRect(x: 0, y: 0, width: sidebarW, height: b.height)
        }

        // Image area: everything above the status bar, offset by sidebar width.
        if let imageView {
            imageView.frame = NSRect(x: contentX, y: statusH, width: contentW, height: max(0, b.height - statusH))
        }

        // Status bar: along the bottom edge, offset by sidebar width.
        if let statusBar {
            statusBar.frame = NSRect(x: contentX, y: 0, width: contentW, height: statusH)
        }

        // Floating toolbar: horizontally centered in content area, fixed distance above the status bar.
        if let toolbar {
            let w = Self.toolbarWidth
            let h = AutoHideToolbar.toolbarHeight
            toolbar.frame = NSRect(x: contentX + (contentW - w) / 2, y: statusH + Self.toolbarBottomInset, width: w, height: h)
        }

        // Placeholder: centered in the image area.
        if let placeholder {
            let size = PlaceholderView.preferredSize
            let areaHeight = max(0, b.height - statusH)
            placeholder.frame = NSRect(
                x: contentX + (contentW - size.width) / 2,
                y: statusH + (areaHeight - size.height) / 2,
                width: size.width,
                height: size.height
            )
        }
        // Unsupported-format placeholder: centered in the image area, same size as placeholder.
        if let unsupportedView {
            let size = PlaceholderView.preferredSize
            let areaHeight = max(0, b.height - statusH)
            unsupportedView.frame = NSRect(
                x: contentX + (contentW - size.width) / 2,
                y: statusH + (areaHeight - size.height) / 2,
                width: size.width,
                height: size.height
            )
        }

        // Crop overlay: exactly over the image view.
        if let cropOverlay, let imageView {
            cropOverlay.frame = imageView.frame
        }

        // Keyboard handler: covers the whole content area (mouse passes through).
        if let keyboardHandler {
            keyboardHandler.frame = bounds
        }

        // Edge navigation buttons: full height, 120px wide, at left and right edges of content area.
        let navWidth: CGFloat = 120
        if let leftNavButton {
            leftNavButton.frame = NSRect(x: contentX, y: statusH, width: navWidth, height: max(0, b.height - statusH))
        }
        if let rightNavButton {
            rightNavButton.frame = NSRect(x: b.width - navWidth, y: statusH, width: navWidth, height: max(0, b.height - statusH))
        }
    }

    // MARK: - Drag and drop

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        return .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = DragDropHelper.extractURLs(from: sender.draggingPasteboard)
        if !urls.isEmpty {
            onDrop(urls)
            return true
        }
        return false
    }
}
