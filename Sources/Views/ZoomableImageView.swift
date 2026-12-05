// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright © 2026 Jia Liu

import AppKit
import AVFoundation

/// A custom image view with full zoom/pan control (NSImageView has no built-in
/// zoom API — `imageScaling` only offers fixed scaling modes, so the image is
/// drawn manually here with an explicit transform).
///
/// Behavior (per spec):
///   - Mouse wheel: zoom centered on the cursor, 10% step per notch.
///   - Trackpad pinch: zoom centered on the pinch location. Per Apple's docs,
///     `NSEvent.magnification` is the fractional delta since the previous event,
///     so `1 + magnification` is the multiplicative factor for this event.
///   - Trackpad scroll: when zoomed in, scrolls the image naturally; horizontal
///     swipe navigates to previous/next image (left = previous, right = next).
///   - Double-click: toggle between "fit to window" and 100% — the first use
///     fits, the next switches to 100%, the next fits again, and so on.
///   - Drag: pan the view while zoomed in; clamped so the image always covers
///     the visible area (or stays centered when smaller than the view).
///   - Zoom range: 10% ~ 1000% of the original pixel size.
///
/// Drawing model (AppKit's default NON-flipped coordinates, origin bottom-left):
///   - `zoomScale`  : absolute scale, image pixels -> screen points (1.0 == 100%).
///   - `imageOrigin`: bottom-left corner of the drawn image rect in view coords.
/// Cursor-centered zoom keeps the image point under the cursor fixed:
///   origin' = cursor - ((cursor - origin) / oldScale) * newScale
class ZoomableImageView: NSView {
    // MARK: - State

    /// The displayed image. Setting it (including to nil) resets to fit mode.
    var image: NSImage? {
        didSet {
            guard oldValue !== image else { return }
            isFitMode = true
            nextToggleIsFit = true
            resetToFit()
            startFade(from: oldValue)
        }
    }

    /// Absolute scale of image pixels to screen points (1.0 == 100% == 1:1).
    private(set) var zoomScale: CGFloat = 1

    /// Bottom-left corner of the drawn image rect in view coordinates.
    private var imageOrigin: NSPoint = .zero

    /// True while in "fit to window" mode (initial state / after a fit toggle);
    /// the image re-fits automatically on every resize.
    private var isFitMode: Bool = true

    /// True while the next fit/100% toggle (double-click or toolbar button)
    /// will "fit to window"; false means it will switch to 100%. Starts true so
    /// the first double-click after loading fits, per spec. Any manual zoom
    /// (wheel / pinch / drag / zoom buttons) resets this back to true.
    private(set) var nextToggleIsFit: Bool = true

    /// Called after any zoom change so the status bar can refresh in real time.
    /// Parameter: isUserInitiated - true if the zoom was triggered by user action (scroll, pinch, button), false for programmatic changes.
    var onZoomChange: ((Bool) -> Void)?

    /// Called when a horizontal drag gesture is detected in fit mode.
    /// Positive deltaX = drag right (go to previous), negative = drag left (go to next).
    var onNavigateFromDrag: ((CGFloat) -> Void)?

    /// Called continuously during drag-to-navigate for visual feedback.
    var onNavigateDragProgress: ((CGFloat) -> Void)?
    /// Called when drag-to-navigate ends (delta = 0 means cancelled/reset).
    var onNavigateDragEnd: ((CGFloat) -> Void)?
    /// Called when navigation is triggered from zoomed-in state (should reset zoom).
    var onNavigateFromZoomed: (() -> Void)?

    // MARK: - Live Photo state

    /// The companion .MOV for the current image when it is a Live Photo pair
    /// (nil = plain still image). Setting it configures the badge and starts
    /// auto-playback when the "Auto-play Live Photos" setting is enabled.
    var livePhotoURL: URL? {
        didSet {
            guard oldValue != livePhotoURL else { return }
            configureLivePhoto()
        }
    }

    // MARK: - GIF animation state

    /// Animated GIF frames (empty for non-animated images). Setting this starts
    /// automatic playback when there are multiple frames.
    var gifFrames: [(cgImage: CGImage, delay: TimeInterval)] = [] {
        didSet {
            stopGifAnimation()
            guard !gifFrames.isEmpty else { return }
            if gifFrames.count > 1 {
                startGifAnimation()
            }
        }
    }

    private var gifAnimationTimer: Timer?
    private var gifCurrentFrame: Int = 0

    private var livePlayer: AVPlayer?
    /// The URL currently loaded into `livePlayer` (the player is recreated when
    /// the companion video changes).
    private var liveLoadedURL: URL?
    private let liveOverlay = LivePhotoOverlayView(frame: .zero)
    private let liveBadge = LivePhotoBadgeView(frame: NSRect(x: 0, y: 0, width: 28, height: 28))
    private let liveMuteBadge = LivePhotoMuteBadge(frame: NSRect(x: 0, y: 0, width: 28, height: 28))
    /// Tokens for the end/failure observers of the current AVPlayerItem.
    private var liveEventObservers: [NSObjectProtocol] = []
    private var configObserver: NSObjectProtocol?

    /// Fixed on-screen badge size and its inset from the drawn image corner.
    private static let liveBadgeSize: CGFloat = 28
    private static let liveBadgeInset: CGFloat = 10

    // MARK: - Limits (spec: 10% ~ 1000%, wheel step 10%)

    static let minZoom: CGFloat = 0.10
    static let maxZoom: CGFloat = 10.0
    /// Multiplicative factor per wheel notch (10% step).
    static let zoomStepFactor: CGFloat = 1.1

    // MARK: - Crossfade transition (config: imageTransitionDuration; 0 = off)

    /// The previously displayed image while a fade-in of the new one runs.
    private var fadePreviousImage: NSImage?
    /// 0 → old image fully visible, 1 → new image fully visible (no fade).
    private var fadeProgress: CGFloat = 1
    private var fadeTimer: Timer?

    /// Begin fading the old image out / the new one in over the configured
    /// duration. No animation when the setting is 0 or there is nothing to
    /// fade from (first load, cleared image).
    private func startFade(from old: NSImage?) {
        fadeTimer?.invalidate()
        fadeTimer = nil
        guard let old, image != nil else {
            fadePreviousImage = nil
            fadeProgress = 1
            return
        }
        let duration = AppConfig.shared.imageTransitionDuration
        guard duration > 0 else {
            fadePreviousImage = nil
            fadeProgress = 1
            return
        }
        fadePreviousImage = old
        fadeProgress = 0
        let step = 1.0 / 60.0
        fadeTimer = Timer.scheduledTimer(withTimeInterval: step, repeats: true) { [weak self] timer in
            guard let self = self else { timer.invalidate(); return }
            self.fadeProgress += CGFloat(step) / CGFloat(duration)
            if self.fadeProgress >= 1 {
                self.fadeProgress = 1
                self.fadePreviousImage = nil
                timer.invalidate()
                self.fadeTimer = nil
            }
            self.needsDisplay = true
        }
    }

    /// Draw `img` proportionally fitted (centered) inside `containerRect`
    /// with the given alpha — used for the outgoing image of a crossfade.
    private func drawFitted(_ img: NSImage, in containerRect: NSRect, fraction: CGFloat) {
        guard fraction > 0 else { return }
        var size = NSSize(width: 0, height: 0)
        if let rep = img.representations.first, rep.pixelsWide > 0, rep.pixelsHigh > 0 {
            size = NSSize(width: rep.pixelsWide, height: rep.pixelsHigh)
        } else {
            size = img.size
        }
        guard size.width > 0, size.height > 0 else { return }
        let scale = min(containerRect.width / size.width, containerRect.height / size.height)
        let w = size.width * scale
        let h = size.height * scale
        let r = NSRect(x: containerRect.midX - w / 2, y: containerRect.midY - h / 2, width: w, height: h)
        img.draw(in: r, from: .zero, operation: .sourceOver, fraction: fraction,
                 respectFlipped: false, hints: [.interpolation: NSImageInterpolation.high])
    }

    private var isPanning = false
    private var panStartPoint: NSPoint = .zero
    private var panStartOrigin: NSPoint = .zero

    /// Drag-to-navigate state (horizontal drag in fit mode).
    private var isNavigateDragging = false
    private var navigateDragStartX: CGFloat = 0
    /// Visual offset for navigation drag feedback.
    private var navigateDragVisualOffset: CGFloat = 0
    /// Accumulated scroll X for trackpad navigation (in fit mode, non-zoomed).
    private var scrollAccumulatedX: CGFloat = 0
    /// Timer to detect scroll end (macOS doesn't always send .ended phase).
    private var scrollEndTimer: Timer?

    /// "Hit wall" state for zoomed-in images: accumulated X when dragging past edge.
    private var hitWallAccumulatedX: CGFloat = 0
    /// Whether currently in "hit wall" mode (at edge, trying to navigate).
    private var isHitWallMode: Bool = false
    /// Threshold for "breaking through" the wall to trigger navigation.
    private let hitWallThreshold: CGFloat = 100
    /// Reference point when entering hit-wall mode (to track accumulated distance).
    private var hitWallStartX: CGFloat = 0

    private var trackingArea: NSTrackingArea?

    // MARK: - Init

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true

        // Live Photo chrome: the video overlay sits directly above the drawn
        // image, and the badge (bottom-left corner of the image) above that.
        liveOverlay.isHidden = true
        addSubview(liveOverlay)
        liveBadge.isHidden = true
        liveBadge.onTap = { [weak self] in
            self?.toggleLivePlayback()
        }
        addSubview(liveBadge)
        liveMuteBadge.isHidden = true
        liveMuteBadge.onTap = { [weak self] in
            self?.toggleLiveMute()
        }
        addSubview(liveMuteBadge)

        // Keep a running Live Photo's mute state in sync with the setting.
        configObserver = NotificationCenter.default.addObserver(
            forName: AppConfig.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self = self else { return }
            self.livePlayer?.isMuted = AppConfig.shared.livePhotoMuted
            self.liveMuteBadge.isMuted = AppConfig.shared.livePhotoMuted
            self.liveMuteBadge.needsDisplay = true
        }
    }

    deinit {
        for observer in liveEventObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        fadeTimer?.invalidate()
        gifAnimationTimer?.invalidate()
        if let observer = configObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Let a click in the image area start panning even when activating the window.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        return true
    }

    // MARK: - Geometry helpers

    /// Pixel dimensions of the current image (first rep's pixelsWide/High preferred,
    /// falling back to NSImage.size).
    private func imagePixelSize() -> NSSize? {
        guard let image else { return nil }
        if let rep = image.representations.first, rep.pixelsWide > 0, rep.pixelsHigh > 0 {
            return NSSize(width: rep.pixelsWide, height: rep.pixelsHigh)
        }
        if image.size.width > 0, image.size.height > 0 {
            return image.size
        }
        return nil
    }

    /// Size of the image at the current `zoomScale`.
    private func drawnSize() -> NSSize? {
        guard let size = imagePixelSize() else { return nil }
        return NSSize(width: size.width * zoomScale, height: size.height * zoomScale)
    }

    /// Scale that fits the entire image inside the view, preserving aspect ratio.
    func fitScale() -> CGFloat {
        guard let size = imagePixelSize(), bounds.width > 0, bounds.height > 0 else { return 1 }
        return min(bounds.width / size.width, bounds.height / size.height)
    }

    /// True when the image is larger than its fit size (panning is meaningful).
    var isZoomedIn: Bool {
        guard image != nil else { return false }
        return zoomScale > fitScale() * 1.001
    }

    /// True while in "fit to window" mode (initial state / after double-click).
    var isInFitMode: Bool {
        return isFitMode
    }

    // MARK: - Zoom / pan actions

    /// Return to "fit to window" mode: proportional fit, centered.
    func resetToFit() {
        guard image != nil else { return }
        isFitMode = true
        zoomScale = fitScale()
        centerImage()
        needsDisplay = true
        layoutLivePhotoChrome()
        onZoomChange?(false)
    }

    /// Zoom by a multiplicative factor, keeping the image point under `cursor` fixed.
    func zoom(by factor: CGFloat, centeredOn cursor: NSPoint) {
        guard image != nil, factor > 0 else { return }
        setZoom(to: zoomScale * factor, centeredOn: cursor)
    }

    /// Set an absolute scale (clamped to 10%~1000%), keeping the image point under
    /// `cursor` fixed. Used by the toolbar buttons (centered on the view midpoint).
    func setZoom(to newScale: CGFloat, centeredOn cursor: NSPoint) {
        guard image != nil else { return }
        let clamped = min(Self.maxZoom, max(Self.minZoom, newScale))
        guard abs(clamped - zoomScale) > .ulpOfOne else { return }

        // Image-space point under the cursor — it must stay under the cursor.
        let qx = (cursor.x - imageOrigin.x) / zoomScale
        let qy = (cursor.y - imageOrigin.y) / zoomScale

        zoomScale = clamped
        isFitMode = false
        // Any manual zoom leaves the toggle alternation back at "fit": the next
        // double-click / toolbar click will fit to window.
        nextToggleIsFit = true
        imageOrigin = NSPoint(x: cursor.x - qx * zoomScale, y: cursor.y - qy * zoomScale)
        clampOrigin()
        needsDisplay = true
        layoutLivePhotoChrome()
        onZoomChange?(true)
    }

    /// Zoom in by one 10% step (same factor as the wheel), centered on the view.
    func zoomIn() {
        setZoom(to: zoomScale * Self.zoomStepFactor, centeredOn: NSPoint(x: bounds.midX, y: bounds.midY))
    }

    /// Zoom out by one 10% step (same factor as the wheel), centered on the view.
    func zoomOut() {
        setZoom(to: zoomScale / Self.zoomStepFactor, centeredOn: NSPoint(x: bounds.midX, y: bounds.midY))
    }

    /// Switch to exactly 100% (1:1 pixels), keeping the view center fixed.
    func zoomTo100Percent() {
        setZoom(to: 1.0, centeredOn: NSPoint(x: bounds.midX, y: bounds.midY))
    }

    /// Toggle between "fit to window" and 100% (double-click or toolbar button).
    /// The action ALTERNATES regardless of the current mode: the first use fits,
    /// the next switches to 100%, the next fits again, and so on. Any manual
    /// zoom resets the alternation back to "fit".
    func toggleFitOr100Percent() {
        guard image != nil else { return }
        let willFit = nextToggleIsFit
        nextToggleIsFit = !willFit
        if willFit {
            resetToFit()
        } else {
            zoomTo100Percent()
        }
        // zoomTo100Percent is a no-op when already at exactly 100% (no callback),
        // so report the state change explicitly to keep the toolbar icon in sync.
        onZoomChange?(true)
    }

    private func centerImage() {
        guard let size = drawnSize() else { return }
        imageOrigin = NSPoint(
            x: (bounds.width - size.width) / 2,
            y: (bounds.height - size.height) / 2
        )
    }

    /// Constrain the pan so the image covers the view when larger than it,
    /// and stays centered when smaller.
    private func clampOrigin() {
        guard let size = drawnSize(), bounds.width > 0, bounds.height > 0 else { return }
        var x = imageOrigin.x
        var y = imageOrigin.y
        if size.width >= bounds.width {
            x = min(0, max(bounds.width - size.width, x))
        } else {
            x = (bounds.width - size.width) / 2
        }
        if size.height >= bounds.height {
            y = min(0, max(bounds.height - size.height, y))
        } else {
            y = (bounds.height - size.height) / 2
        }
        imageOrigin = NSPoint(x: x, y: y)
    }

    // MARK: - Resize

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        guard image != nil else { return }
        if isFitMode {
            // "Fit to window" mode: recompute the fit on every resize.
            zoomScale = fitScale()
            centerImage()
        } else {
            clampOrigin()
        }
        needsDisplay = true
        layoutLivePhotoChrome()
        onZoomChange?(false)
    }

    // MARK: - Mouse / wheel / pinch events

    /// Trackpad pinch: zoom centered on the pinch location. Per Apple's docs,
    /// `event.magnification` is the fractional delta since the previous event,
    /// so `1 + magnification` is the multiplicative factor for this event.
    override func magnify(with event: NSEvent) {
        guard image != nil else { return }
        let factor = 1.0 + event.magnification
        let cursor = convert(event.locationInWindow, from: nil)
        zoom(by: factor, centeredOn: cursor)
    }

    override func scrollWheel(with event: NSEvent) {
        guard image != nil else { return }

        // Check if image is larger than view (zoomed in)
        let imageSize = imagePixelSize() ?? image?.size ?? .zero
        let scaledSize = NSSize(width: imageSize.width * zoomScale, height: imageSize.height * zoomScale)
        let isImageLargerThanView = scaledSize.width > bounds.width + 1 || scaledSize.height > bounds.height + 1

        Logger.shared.log("[SCROLL] event - deltaX: \(event.scrollingDeltaX), deltaY: \(event.scrollingDeltaY), isImageLargerThanView: \(isImageLargerThanView), scaledSize: \(scaledSize), bounds: \(bounds.size)")

        // Handle precise trackpad scrolling
        if event.hasPreciseScrollingDeltas {
            let deltaX = event.scrollingDeltaX
            let deltaY = event.scrollingDeltaY
            let isHorizontalSwipe = abs(deltaX) >= abs(deltaY)

            // Image smaller than view: horizontal swipe for navigation
            if !isImageLargerThanView && isHorizontalSwipe {
                handleNavigationScroll(deltaX: deltaX, event: event)
                return
            }

            // Image larger than view: handle panning + hit-wall navigation
            if isImageLargerThanView {
                // Check if at horizontal edge and swiping towards it
                let atLeftEdge = imageOrigin.x >= -1 // Allow small tolerance
                let atRightEdge = imageOrigin.x <= bounds.width - scaledSize.width + 1
                let swipingRight = deltaX > 0
                let swipingLeft = deltaX < 0

                Logger.shared.log("[SCROLL] edge - atLeft: \(atLeftEdge), atRight: \(atRightEdge), originX: \(imageOrigin.x), threshold: \(bounds.width - scaledSize.width)")

                // If horizontal swipe at edge, enter hit-wall mode
                // atRightEdge + swipingRight: at right edge, swipe left (want to see more right) → go to next
                // atLeftEdge + swipingLeft: at left edge, swipe right (want to see more left) → go to previous
                if isHorizontalSwipe && ((atRightEdge && swipingRight) || (atLeftEdge && swipingLeft)) {
                    handleHitWallScroll(deltaX: deltaX, event: event)
                    return
                }

                // Exit hit-wall mode if swiping away from edge
                if isHitWallMode && isHorizontalSwipe {
                    if (atLeftEdge && swipingRight) || (atRightEdge && swipingLeft) {
                        isHitWallMode = false
                        hitWallAccumulatedX = 0
                        onNavigateDragEnd?(0)
                    }
                }

                // Normal panning (not at edge or vertical swipe)
                if !isHitWallMode {
                    var newOrigin = imageOrigin
                    newOrigin.x -= deltaX
                    newOrigin.y -= deltaY

                    // Clamp origin
                    let clampedX: CGFloat
                    let clampedY: CGFloat

                    if scaledSize.width > bounds.width {
                        clampedX = max(bounds.width - scaledSize.width, min(0, newOrigin.x))
                    } else {
                        clampedX = (bounds.width - scaledSize.width) / 2
                    }

                    if scaledSize.height > bounds.height {
                        clampedY = max(bounds.height - scaledSize.height, min(0, newOrigin.y))
                    } else {
                        clampedY = (bounds.height - scaledSize.height) / 2
                    }

                    imageOrigin = NSPoint(x: clampedX, y: clampedY)
                    needsDisplay = true
                    layoutLivePhotoChrome()
                }
                return
            }
        }

        // For non-precise (mouse wheel) scrolling, do zoom
        if !event.hasPreciseScrollingDeltas {
            let cursor = convert(event.locationInWindow, from: nil)
            let steps = event.scrollingDeltaY > 0 ? 1 : (event.scrollingDeltaY < 0 ? -1 : 0)
            if steps != 0 {
                zoom(by: pow(Self.zoomStepFactor, CGFloat(steps)), centeredOn: cursor)
            }
        }
    }

    /// Handle navigation scroll for images smaller than view.
    private func handleNavigationScroll(deltaX: CGFloat, event: NSEvent) {
        Logger.shared.log("[SCROLL] nav - deltaX: \(deltaX), phase: \(event.phase.rawValue), momentumPhase: \(event.momentumPhase.rawValue)")

        let isFingerOnScreen = event.phase == .began || (event.phase == .changed && event.momentumPhase.rawValue == 0)
        if isFingerOnScreen && !isNavigateDragging {
            scrollAccumulatedX = 0
            beginNavigateDrag(startX: 0)
        }

        if isNavigateDragging {
            // Negate scroll delta to match mouse drag direction
            // Scroll: left swipe = +deltaX, but mouse drag: left swipe = -deltaX
            scrollAccumulatedX -= deltaX
            _ = updateNavigateDrag(currentX: scrollAccumulatedX)

            if event.momentumPhase == .began || event.phase == .ended {
                endNavigateDrag(currentX: scrollAccumulatedX)
                scrollAccumulatedX = 0
            }
        }
    }

    /// Handle "hit wall" scroll for zoomed-in images at edge.
    private func handleHitWallScroll(deltaX: CGFloat, event: NSEvent) {
        let isFingerOnScreen = event.phase == .began || (event.phase == .changed && event.momentumPhase.rawValue == 0)

        // Start hit-wall mode on finger touch
        if isFingerOnScreen && !isHitWallMode {
            isHitWallMode = true
            hitWallAccumulatedX = 0
            Logger.shared.log("[HITWALL] enter hit-wall mode")
        }

        if isHitWallMode {
            // Accumulate scroll delta
            hitWallAccumulatedX -= deltaX

            // Elastic resistance: visual offset has diminishing returns
            // The closer to threshold, the harder to move (rubber band effect)
            let progress = min(1.0, abs(hitWallAccumulatedX) / hitWallThreshold) // 0 to 1
            let maxVisualOffset: CGFloat = 150 // Maximum visual displacement

            // Exponential decay: harder to move as you approach threshold
            // At 25%: offset = 47, at 50%: offset = 75, at 75%: offset = 97, at 100%: offset = 118
            let visualProgress = 1.0 - exp(-progress * 2.5) // Exponential curve
            let sign: CGFloat = hitWallAccumulatedX >= 0 ? 1 : -1
            let dampedOffset = sign * visualProgress * maxVisualOffset

            onNavigateDragProgress?(dampedOffset)

            Logger.shared.log("[HITWALL] accumulated: \(hitWallAccumulatedX), progress: \(progress), visual: \(visualProgress), damped: \(dampedOffset)")

            // Check for break-through
            if abs(hitWallAccumulatedX) > hitWallThreshold {
                Logger.shared.log("[HITWALL] break through! navigating...")
                // Trigger navigation
                onNavigateFromDrag?(hitWallAccumulatedX)
                onNavigateFromZoomed?()
                onNavigateDragEnd?(hitWallAccumulatedX)

                // Reset state
                isHitWallMode = false
                hitWallAccumulatedX = 0
                return
            }

            // End on finger lift
            if event.momentumPhase == .began || event.phase == .ended {
                Logger.shared.log("[HITWALL] finger lifted, accumulated: \(hitWallAccumulatedX)")
                // If didn't break through, snap back
                if abs(hitWallAccumulatedX) <= hitWallThreshold {
                    onNavigateDragEnd?(0)
                }
                isHitWallMode = false
                hitWallAccumulatedX = 0
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard image != nil else { return }

        // Selection mode: forward to callback
        if isSelectionMode {
            let point = convert(event.locationInWindow, from: nil)
            onSelectionMouseDown?(point)
            return
        }

        // Double-click: toggle between "fit to window" and 100% (first use fits,
        // next switches to 100%, alternating).
        if event.clickCount == 2 {
            toggleFitOr100Percent()
            updateCursor()
            return
        }

        // Check if image is larger than view
        let imageSize = image?.size ?? .zero
        let scaledSize = NSSize(width: imageSize.width * zoomScale, height: imageSize.height * zoomScale)
        let isImageLargerThanView = scaledSize.width > bounds.width || scaledSize.height > bounds.height

        // For images smaller than view, start navigation drag
        if !isImageLargerThanView {
            Logger.shared.log("[MOUSE] mouseDown (small image) - startX: \(event.locationInWindow.x)")
            beginNavigateDrag(startX: event.locationInWindow.x)
        }

        // Begin panning
        isPanning = true
        panStartPoint = convert(event.locationInWindow, from: nil)
        panStartOrigin = imageOrigin
        updateCursor()
    }

    override func mouseDragged(with event: NSEvent) {
        // Selection mode: forward to callback
        if isSelectionMode {
            let point = convert(event.locationInWindow, from: nil)
            onSelectionMouseDragged?(point)
            return
        }

        // Check if image is larger than view
        let imageSize = image?.size ?? .zero
        let scaledSize = NSSize(width: imageSize.width * zoomScale, height: imageSize.height * zoomScale)
        let isImageLargerThanView = scaledSize.width > bounds.width || scaledSize.height > bounds.height

        // For images smaller than view: navigation drag
        if !isImageLargerThanView && isNavigateDragging {
            let deltaX = updateNavigateDrag(currentX: event.locationInWindow.x)
            Logger.shared.log("[MOUSE] mouseDragged (small image) - currentX: \(event.locationInWindow.x), deltaX: \(deltaX)")
            if abs(deltaX) > 10 {
                isPanning = false
            }
            return
        }

        // For images larger than view: panning with potential hit-wall
        guard isPanning else { return }
        let point = convert(event.locationInWindow, from: nil)
        let dragDeltaX = point.x - panStartPoint.x
        let dragDeltaY = point.y - panStartPoint.y

        // Check if at edge after panning
        let atLeftEdge = imageOrigin.x >= -1
        let atRightEdge = imageOrigin.x <= bounds.width - scaledSize.width + 1

        // Detect horizontal drag at edge (hit-wall condition)
        if isImageLargerThanView {
            let horizontalDominant = abs(dragDeltaX) > abs(dragDeltaY) * 1.5
            let draggingRight = dragDeltaX > 0
            let draggingLeft = dragDeltaX < 0

            // Enter hit-wall mode: at edge and dragging further into the edge
            if horizontalDominant && ((atLeftEdge && draggingRight) || (atRightEdge && draggingLeft)) {
                if !isHitWallMode {
                    isHitWallMode = true
                    hitWallStartX = point.x
                    hitWallAccumulatedX = 0
                    Logger.shared.log("[MOUSE] enter hit-wall mode at \(atLeftEdge ? "left" : "right") edge, startX: \(hitWallStartX)")
                }

                // Accumulate hit-wall distance from when we entered hit-wall mode
                hitWallAccumulatedX = point.x - hitWallStartX

                // Elastic resistance: visual offset has diminishing returns
                let progress = min(1.0, abs(hitWallAccumulatedX) / hitWallThreshold)
                let maxVisualOffset: CGFloat = 150
                let visualProgress = 1.0 - exp(-progress * 2.5)
                let sign: CGFloat = hitWallAccumulatedX >= 0 ? 1 : -1
                let dampedOffset = sign * visualProgress * maxVisualOffset
                onNavigateDragProgress?(dampedOffset)

                Logger.shared.log("[MOUSE] hit-wall accumulated: \(hitWallAccumulatedX), progress: \(progress), damped: \(dampedOffset)")

                // Check for break-through
                if abs(hitWallAccumulatedX) > hitWallThreshold {
                    Logger.shared.log("[MOUSE] break through!")
                    onNavigateFromDrag?(hitWallAccumulatedX)
                    onNavigateFromZoomed?()
                    onNavigateDragEnd?(hitWallAccumulatedX)
                    isHitWallMode = false
                    hitWallAccumulatedX = 0
                    isPanning = false
                }
                return
            }

            // Exit hit-wall mode if dragging away from edge
            if isHitWallMode && horizontalDominant {
                if (atLeftEdge && draggingLeft) || (atRightEdge && draggingRight) {
                    Logger.shared.log("[MOUSE] exit hit-wall mode")
                    isHitWallMode = false
                    hitWallAccumulatedX = 0
                    onNavigateDragEnd?(0)
                    panStartPoint = point
                    panStartOrigin = imageOrigin
                }
            }
        }

        // Normal panning
        imageOrigin = NSPoint(
            x: panStartOrigin.x + dragDeltaX,
            y: panStartOrigin.y + dragDeltaY
        )
        clampOrigin()
        needsDisplay = true
        layoutLivePhotoChrome()
    }

    override func mouseUp(with event: NSEvent) {
        // Selection mode: forward to callback
        if isSelectionMode {
            onSelectionMouseUp?()
            return
        }

        // Handle hit-wall mode end
        if isHitWallMode {
            Logger.shared.log("[MOUSE] mouseUp - hit-wall end, accumulated: \(hitWallAccumulatedX)")
            // Snap back if didn't break through
            onNavigateDragEnd?(0)
            isHitWallMode = false
            hitWallAccumulatedX = 0
        }

        // Handle navigation drag end
        if isNavigateDragging {
            Logger.shared.log("[MOUSE] mouseUp - currentX: \(event.locationInWindow.x)")
            endNavigateDrag(currentX: event.locationInWindow.x)
        }

        if isPanning {
            isPanning = false
            updateCursor()
        }
    }

    // MARK: - Navigation drag helpers (shared by mouse drag and trackpad scroll)

    /// Begin a navigation drag from the given start X position.
    func beginNavigateDrag(startX: CGFloat) {
        Logger.shared.log("[NAV] begin - startX: \(startX)")
        navigateDragStartX = startX
        isNavigateDragging = true
    }

    /// Update navigation drag with current X position. Returns the delta from start.
    func updateNavigateDrag(currentX: CGFloat) -> CGFloat {
        let deltaX = currentX - navigateDragStartX
        Logger.shared.log("[NAV] update - currentX: \(currentX), startX: \(navigateDragStartX), deltaX: \(deltaX)")
        if abs(deltaX) > 10 {
            onNavigateDragProgress?(deltaX)
        }
        return deltaX
    }

    /// End navigation drag with current X position. Triggers navigation if threshold exceeded.
    func endNavigateDrag(currentX: CGFloat) {
        let deltaX = currentX - navigateDragStartX
        Logger.shared.log("[NAV] end - currentX: \(currentX), startX: \(navigateDragStartX), deltaX: \(deltaX), willNavigate: \(abs(deltaX) > 50)")
        if abs(deltaX) > 50 {
            onNavigateFromDrag?(deltaX)
        }
        onNavigateDragEnd?(deltaX)
        isNavigateDragging = false
    }

    /// Whether a navigation drag is currently in progress.
    var navigateDragging: Bool { isNavigateDragging }

    // MARK: - Cursor feedback (hand when zoomed in, closed hand while dragging)

    // MARK: - Selection mode (for manual watermark removal)

    /// When true, mouse events are used for selection instead of panning.
    var isSelectionMode: Bool = false

    /// Callbacks for selection mode events.
    var onSelectionMouseDown: ((NSPoint) -> Void)?
    var onSelectionMouseDragged: ((NSPoint) -> Void)?
    var onSelectionMouseUp: (() -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refreshTrackingArea()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshTrackingArea()
    }

    private func refreshTrackingArea() {
        if let area = trackingArea {
            removeTrackingArea(area)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        updateCursor()
    }

    override func mouseExited(with event: NSEvent) {
        NSCursor.arrow.set()
    }

    private func updateCursor() {
        if isPanning {
            NSCursor.closedHand.set()
        } else if isZoomedIn {
            NSCursor.openHand.set()
        } else {
            NSCursor.arrow.set()
        }
    }

    /// Apply a visual offset for navigation drag feedback.
    func setNavigateDragOffset(_ offset: CGFloat) {
        navigateDragVisualOffset = offset
        needsDisplay = true
        layoutLivePhotoChrome()
    }

    // MARK: - Live Photo playback

    /// The drawn image rect in this view's coordinates (what `draw(_:)` paints).
    private func drawnImageRect() -> NSRect? {
        guard let size = drawnSize() else { return nil }
        return NSRect(origin: imageOrigin, size: size)
    }

    /// Called when `livePhotoURL` changes: stop any running playback, show or
    /// hide the badge, and auto-play when the setting is enabled.
    private func configureLivePhoto() {
        stopLivePlayback()
        guard livePhotoURL != nil else {
            liveBadge.isHidden = true
            liveMuteBadge.isHidden = true
            return
        }
        liveBadge.isHidden = false
        liveMuteBadge.isHidden = false
        liveMuteBadge.isMuted = AppConfig.shared.livePhotoMuted
        layoutLivePhotoChrome()
        if AppConfig.shared.livePhotoAutoPlay {
            startLivePlayback()
        }
    }

    /// Start (or restart) playback of the companion video: muted per the
    /// current setting, playing once over the still image.
    private func startLivePlayback() {
        guard let url = livePhotoURL, image != nil else { return }
        if livePlayer == nil || liveLoadedURL != url {
            let player = AVPlayer(url: url)
            player.isMuted = AppConfig.shared.livePhotoMuted
            player.volume = 1.0
            player.actionAtItemEnd = .none
            observeLivePlaybackEvents(for: player.currentItem)
            livePlayer = player
            liveLoadedURL = url
            liveOverlay.player = player
        }
        // Seek to zero first; AVFoundation delays `play()` until the seek finishes.
        livePlayer?.seek(to: .zero)
        livePlayer?.play()
        layoutLivePhotoChrome()
        liveOverlay.isHidden = false
    }

    /// Stop playback and fall back to the still image (navigation, rotation
    /// changes, window close, and the end of a play-through all call this).
    func stopLivePlayback() {
        livePlayer?.pause()
        liveOverlay.isHidden = true
    }

    /// Pause Live Photo playback (for context menu), can be resumed.
    func pauseLivePlayback() {
        livePlayer?.pause()
    }

    /// Resume Live Photo playback after pause.
    func resumeLivePlayback() {
        guard livePhotoURL != nil, livePlayer != nil else { return }
        livePlayer?.play()
    }

    /// Check if Live Photo is currently playing.
    var isLivePhotoPlaying: Bool {
        return livePlayer?.timeControlStatus == .playing
    }

    /// Badge click: play when idle, stop while playing. Mute follows the
    /// current setting at playback time.
    private func toggleLivePlayback() {
        guard livePhotoURL != nil else { return }
        if livePlayer?.timeControlStatus == .playing {
            stopLivePlayback()
        } else {
            startLivePlayback()
        }
    }

    /// Mute badge click: toggle mute state for Live Photo playback.
    private func toggleLiveMute() {
        let newMuted = !AppConfig.shared.livePhotoMuted
        AppConfig.shared.livePhotoMuted = newMuted
        livePlayer?.isMuted = newMuted
        liveMuteBadge.isMuted = newMuted
        liveMuteBadge.needsDisplay = true
    }

    /// Reposition the video overlay (exactly over the drawn image) and the badge
    /// (bottom-left corner of the drawn image). Called on every zoom/pan/resize.
    private func layoutLivePhotoChrome() {
        guard livePhotoURL != nil, let rect = drawnImageRect() else { return }
        liveOverlay.frame = rect
        let side = Self.liveBadgeSize
        let inset = Self.liveBadgeInset
        liveBadge.frame = NSRect(
            x: rect.minX + inset,
            y: rect.maxY - side - inset,
            width: side,
            height: side
        )
        // Mute badge to the right of live badge
        liveMuteBadge.frame = NSRect(
            x: rect.minX + inset + side + 8,
            y: rect.maxY - side - inset,
            width: side,
            height: side
        )
    }

    // MARK: - GIF animation

    /// Start GIF animation playback.
    private func startGifAnimation() {
        guard gifFrames.count > 1 else { return }
        gifCurrentFrame = 0
        scheduleNextGifFrame()
    }

    /// Schedule the next GIF frame after the current frame's delay.
    private func scheduleNextGifFrame() {
        guard gifFrames.count > 1, gifCurrentFrame < gifFrames.count else { return }
        let delay = gifFrames[gifCurrentFrame].delay
        gifAnimationTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            self?.advanceGifFrame()
        }
    }

    /// Advance to the next GIF frame and redisplay.
    private func advanceGifFrame() {
        guard gifFrames.count > 1 else { return }
        gifCurrentFrame = (gifCurrentFrame + 1) % gifFrames.count
        // Update the image from the current frame
        let cgImage = gifFrames[gifCurrentFrame].cgImage
        image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        needsDisplay = true
        scheduleNextGifFrame()
    }

    /// Stop GIF animation playback.
    private func stopGifAnimation() {
        gifAnimationTimer?.invalidate()
        gifAnimationTimer = nil
        gifCurrentFrame = 0
    }

    /// Observe the end (and failure) of the current item so playback falls back
    /// to the still image when it finishes or cannot play.
    private func observeLivePlaybackEvents(for item: AVPlayerItem?) {
        for old in liveEventObservers {
            NotificationCenter.default.removeObserver(old)
        }
        liveEventObservers.removeAll()
        guard let item else { return }
        liveEventObservers.append(NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification,
            object: item,
            queue: .main
        ) { [weak self] _ in
            self?.stopLivePlayback()
        })
        liveEventObservers.append(NotificationCenter.default.addObserver(
            forName: AVPlayerItem.failedToPlayToEndTimeNotification,
            object: item,
            queue: .main
        ) { [weak self] _ in
            self?.stopLivePlayback()
        })
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let image else { return }

        // Light-gray background (matches the container).
        NSColor(white: 0.92, alpha: 1).setFill()
        bounds.fill()

        guard let size = drawnSize(), let context = NSGraphicsContext.current else { return }
        // Apply navigation drag visual offset
        var drawOrigin = imageOrigin
        if navigateDragVisualOffset != 0 {
            drawOrigin.x += navigateDragVisualOffset
        }
        let rect = NSRect(origin: drawOrigin, size: size)

        // Clip to the view so a zoomed/panned image never overdraws the status bar.
        context.saveGraphicsState()
        bounds.clip()

        // Nearest-neighbor at ~1:1 and above (crisp pixels), smooth when downscaled.
        let hints: [NSImageRep.HintKey: Any] = [
            .interpolation: zoomScale >= 0.95 ? NSImageInterpolation.none : NSImageInterpolation.high
        ]

        // Crossfade: the outgoing image fades out while the new one fades in.
        if let previous = fadePreviousImage {
            drawFitted(previous, in: rect, fraction: max(0, 1 - fadeProgress))
            image.draw(in: rect, from: .zero, operation: .sourceOver,
                       fraction: min(1, fadeProgress), respectFlipped: false, hints: hints)
        } else {
            image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1.0, respectFlipped: false, hints: hints)
        }

        context.restoreGraphicsState()
    }

    // MARK: - Coordinate mapping (used by the crop overlay)

    /// Pixel dimensions of the current image in CGImage conventions
    /// (origin top-left, y down) — same space as `CGImage.cropping(to:)`.
    var cgPixelSize: NSSize? {
        return imagePixelSize()
    }

    /// Convert an image-pixel rect (CG coords, y from the TOP) to this view's
    /// coordinates (non-flipped, y up).
    func viewRect(forPixelRect r: CGRect) -> NSRect {
        guard let psize = cgPixelSize else { return .zero }
        let x = imageOrigin.x + r.minX * zoomScale
        // r.maxY is the distance of the rect's BOTTOM edge from the image top;
        // the view-space y of that edge is measured from the image bottom.
        let yView = imageOrigin.y + (psize.height - r.maxY) * zoomScale
        return NSRect(x: x, y: yView, width: r.width * zoomScale, height: r.height * zoomScale)
    }

    /// Convert a point in this view's coordinates to an image-pixel point
    /// (CG coords, y from the TOP).
    func pixelPoint(forViewPoint p: NSPoint) -> CGPoint {
        guard let psize = cgPixelSize else { return .zero }
        let x = (p.x - imageOrigin.x) / zoomScale
        let yTop = psize.height - (p.y - imageOrigin.y) / zoomScale
        return CGPoint(x: x, y: yTop)
    }

    /// Convert a rect in this view's coordinates to an image-pixel rect
    /// (CG coords, y from the TOP).
    func pixelRect(forViewRect r: NSRect) -> CGRect {
        let topLeft = pixelPoint(forViewPoint: NSPoint(x: r.minX, y: r.maxY))
        let bottomRight = pixelPoint(forViewPoint: NSPoint(x: r.maxX, y: r.minY))
        return CGRect(x: topLeft.x, y: topLeft.y, width: bottomRight.x - topLeft.x, height: bottomRight.y - topLeft.y)
    }

    // MARK: - Context menu (right-click)

    /// Set by the host to supply the right-click context menu.
    var contextMenuProvider: (() -> NSMenu?)?

    override func menu(for event: NSEvent) -> NSMenu? {
        return contextMenuProvider?()
    }
}
