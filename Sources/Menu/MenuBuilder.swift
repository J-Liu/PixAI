// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright © 2026 Jia Liu

import AppKit

/// Builds the complete application menu bar.
///
/// Every custom action item targets `MenuActions.shared` (an
/// NSMenuItemValidation conformer) so AppKit can enable/disable items from the
/// key window's state. All titles go through L10n; PixAIApp rebuilds the whole
/// bar when the UI language changes.
class MenuBuilder {
    /// Optional callbacks (set by PixAIApp).
    static var openFileCallback: (() -> Void)?

    /// Optional callback for opening a recent file (set by PixAIApp).
    static var openRecentCallback: ((URL) -> Void)?

    /// Optional callback for the New Window action (set by PixAIApp).
    static var newWindowCallback: (() -> Void)?

    /// Optional callback for the Preferences action (set by PixAIApp).
    static var preferencesCallback: (() -> Void)?

    /// Optional callback for the Check for Updates action (set by PixAIApp).
    static var checkForUpdatesCallback: (() -> Void)?

    /// Provides the active viewer window for validation + routing (set by PixAIApp).
    static var activeWindowProvider: (() -> ImageWindow?)?

    static func build() -> NSMenu {
        let t = L10n.shared.t
        let actions = MenuActions.shared
        let mainMenu = NSMenu(title: "PixAI")

        /// Add an item that routes through `MenuActions` (validated per window).
        func actionItem(_ menu: NSMenu, _ title: String, _ selector: Selector,
                        key: String = "", mask: NSEvent.ModifierFlags = .command) {
            let item = NSMenuItem(title: title, action: selector, keyEquivalent: key)
            if !key.isEmpty { item.keyEquivalentModifierMask = mask }
            item.target = actions
            menu.addItem(item)
        }

        // ─── PixAI Menu ──────────────────────────────────────────────
        let pixaiMenu = NSMenu(title: "PixAI")

        let aboutItem = NSMenuItem(title: t("About PixAI"), action: #selector(MenuActions.showAbout(_:)), keyEquivalent: "")
        aboutItem.target = actions
        pixaiMenu.addItem(aboutItem)

        let updatesItem = NSMenuItem(title: t("Check for Updates..."), action: #selector(MenuActions.checkForUpdates(_:)), keyEquivalent: "")
        updatesItem.target = actions
        pixaiMenu.addItem(updatesItem)

        pixaiMenu.addItem(NSMenuItem.separator())

        let prefsItem = NSMenuItem(title: t("Preferences..."), action: #selector(MenuActions.showPreferences(_:)), keyEquivalent: ",")
        prefsItem.target = actions
        pixaiMenu.addItem(prefsItem)

        pixaiMenu.addItem(NSMenuItem.separator())

        let servicesItem = NSMenuItem(title: t("Services"), action: nil, keyEquivalent: "")
        let servicesMenu = NSMenu(title: "Services")
        servicesItem.submenu = servicesMenu
        NSApplication.shared.servicesMenu = servicesMenu
        pixaiMenu.addItem(servicesItem)

        pixaiMenu.addItem(NSMenuItem.separator())

        pixaiMenu.addItem(withTitle: t("Hide PixAI"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthersItem = NSMenuItem(title: t("Hide Others"), action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthersItem.keyEquivalentModifierMask = [.command, .option]
        pixaiMenu.addItem(hideOthersItem)
        pixaiMenu.addItem(withTitle: t("Show All"), action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")

        pixaiMenu.addItem(NSMenuItem.separator())
        pixaiMenu.addItem(withTitle: t("Quit PixAI"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let pixaiMenuItem = NSMenuItem()
        pixaiMenuItem.title = "PixAI"
        pixaiMenuItem.submenu = pixaiMenu
        mainMenu.addItem(pixaiMenuItem)

        // ─── File Menu ───────────────────────────────────────────────
        let fileMenu = NSMenu(title: t("File"))

        actionItem(fileMenu, t("Open..."), #selector(MenuActions.openFile(_:)), key: "o")

        // Open Recent submenu
        let openRecentItem = NSMenuItem(title: t("Open Recent"), action: nil, keyEquivalent: "")
        let openRecentMenu = NSMenu(title: t("Open Recent"))
        openRecentMenu.autoenablesItems = false
        openRecentMenu.delegate = OpenRecentMenuDelegate.shared
        buildOpenRecentMenu(openRecentMenu)
        openRecentItem.submenu = openRecentMenu
        fileMenu.addItem(openRecentItem)

        actionItem(fileMenu, t("New Window"), #selector(MenuActions.newWindow(_:)), key: "n")
        fileMenu.addItem(NSMenuItem.separator())
        actionItem(fileMenu, t("Save"), #selector(MenuActions.save(_:)), key: "s")
        actionItem(fileMenu, t("Save As..."), #selector(MenuActions.saveAs(_:)), key: "s", mask: [.command, .shift])
        actionItem(fileMenu, t("Rename..."), #selector(MenuActions.rename(_:)))
        actionItem(fileMenu, t("Delete"), #selector(MenuActions.delete(_:)), key: "\u{7F}")
        actionItem(fileMenu, t("Set as Wallpaper"), #selector(MenuActions.setAsWallpaper(_:)))
        fileMenu.addItem(NSMenuItem.separator())

        // Standard close: goes through the responder chain to the key window.
        let closeWindowItem = NSMenuItem(title: t("Close Window"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        closeWindowItem.target = nil
        fileMenu.addItem(closeWindowItem)

        let fileMenuItem = NSMenuItem()
        fileMenuItem.title = t("File")
        fileMenuItem.submenu = fileMenu
        mainMenu.addItem(fileMenuItem)

        // ─── Edit Menu ───────────────────────────────────────────────
        let editMenu = NSMenu(title: t("Edit"))
        actionItem(editMenu, t("Copy"), #selector(MenuActions.copy(_:)), key: "c")
        actionItem(editMenu, t("Paste"), #selector(MenuActions.paste(_:)), key: "v")

        let editMenuItem = NSMenuItem()
        editMenuItem.title = t("Edit")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        // ─── View Menu ───────────────────────────────────────────────
        let viewMenu = NSMenu(title: t("View"))

        actionItem(viewMenu, t("Zoom In"), #selector(MenuActions.zoomIn(_:)))
        actionItem(viewMenu, t("Zoom Out"), #selector(MenuActions.zoomOut(_:)))
        actionItem(viewMenu, t("Fit / 100%"), #selector(MenuActions.fitToggle(_:)))
        actionItem(viewMenu, t("Crop"), #selector(MenuActions.crop(_:)))
        viewMenu.addItem(NSMenuItem.separator())
        // Bare-R rotation is handled by the window's keyboard handler; only
        // the ⌘R (counterclockwise) binding lives in the menu.
        actionItem(viewMenu, t("Rotate Clockwise"), #selector(MenuActions.rotateClockwiseAction(_:)))
        actionItem(viewMenu, t("Rotate Counterclockwise"), #selector(MenuActions.rotateCounterclockwiseAction(_:)), key: "r")
        viewMenu.addItem(NSMenuItem.separator())
        actionItem(viewMenu, t("Flip Horizontal"), #selector(MenuActions.flipHorizontalAction(_:)))
        actionItem(viewMenu, t("Flip Vertical"), #selector(MenuActions.flipVerticalAction(_:)))
        viewMenu.addItem(NSMenuItem.separator())
        actionItem(viewMenu, t("Play/Pause"), #selector(MenuActions.playPause(_:)))
        actionItem(viewMenu, t("Start/Stop Slideshow"), #selector(MenuActions.startStopSlideshow(_:)))
        viewMenu.addItem(NSMenuItem.separator())
        // Thumbnail sidebar toggle - title changes based on state
        let thumbnailItem = NSMenuItem(title: t("Show Thumbnails"), action: #selector(MenuActions.toggleThumbnails(_:)), keyEquivalent: "t")
        thumbnailItem.target = actions
        viewMenu.addItem(thumbnailItem)
        viewMenu.addItem(NSMenuItem.separator())

        let enterFullScreenItem = NSMenuItem(title: t("Enter Full Screen"), action: #selector(MenuActions.toggleFullScreenAction(_:)), keyEquivalent: "")
        enterFullScreenItem.target = actions
        viewMenu.addItem(enterFullScreenItem)
        // Standard ⌃⌘F binding through the responder chain (key window).
        let toggleFullScreenItem = NSMenuItem(title: t("Toggle Full Screen"), action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
        toggleFullScreenItem.keyEquivalentModifierMask = [.command, .control]
        toggleFullScreenItem.target = nil
        viewMenu.addItem(toggleFullScreenItem)

        let viewMenuItem = NSMenuItem()
        viewMenuItem.title = t("View")
        viewMenuItem.submenu = viewMenu
        mainMenu.addItem(viewMenuItem)

        // ─── AI Menu (between View and Window) ───────────────────────
        let aiMenu = NSMenu(title: "AI")

        actionItem(aiMenu, t("AI Super-Resolution"), #selector(MenuActions.aiUpscale(_:)))
        actionItem(aiMenu, t("AI Watermark Removal"), #selector(MenuActions.aiDewatermark(_:)))
        actionItem(aiMenu, t("AI Manual Watermark Removal"), #selector(MenuActions.aiManualDewatermark(_:)))
        actionItem(aiMenu, t("AI Quality Enhance"), #selector(MenuActions.aiEnhance(_:)))
        actionItem(aiMenu, t("AI Dedup"), #selector(MenuActions.aiDedup(_:)))
        aiMenu.addItem(NSMenuItem.separator())
        actionItem(aiMenu, t("One-Click AI Auto-Enhance"), #selector(MenuActions.aiOneClick(_:)))

        let aiMenuItem = NSMenuItem()
        aiMenuItem.title = "AI"
        aiMenuItem.submenu = aiMenu
        mainMenu.addItem(aiMenuItem)

        // ─── Window Menu ─────────────────────────────────────────────
        let windowMenu = NSMenu(title: t("Window"))

        let minimizeItem = NSMenuItem(title: t("Minimize"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        minimizeItem.target = nil
        windowMenu.addItem(minimizeItem)

        let zoomItem = NSMenuItem(title: t("Zoom"), action: #selector(NSWindow.zoom(_:)), keyEquivalent: "")
        zoomItem.target = nil
        windowMenu.addItem(zoomItem)

        // Standard close: goes through the responder chain to the key window.
        let closeItem = NSMenuItem(title: t("Close Window"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        closeItem.target = nil
        windowMenu.addItem(closeItem)

        // AppKit appends the open-window list to the designated windows menu.
        NSApplication.shared.windowsMenu = windowMenu

        let windowMenuItem = NSMenuItem()
        windowMenuItem.title = t("Window")
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        // ─── Help Menu ───────────────────────────────────────────────
        let helpMenu = NSMenu(title: t("Help"))

        let shortcutsItem = NSMenuItem(title: t("Shortcuts"), action: #selector(MenuActions.showShortcuts(_:)), keyEquivalent: "?")
        shortcutsItem.target = actions
        helpMenu.addItem(shortcutsItem)

        let helpMenuItem = NSMenuItem()
        helpMenuItem.title = t("Help")
        helpMenuItem.submenu = helpMenu
        mainMenu.addItem(helpMenuItem)

        return mainMenu
    }

    /// Build the Open Recent submenu with recent files list and Clear menu item.
    static func buildOpenRecentMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        let t = L10n.shared.t
        let actions = MenuActions.shared

        let recentFiles = AppConfig.shared.recentFiles
        let maxItems = AppConfig.shared.maxRecentFiles

        // Add recent files
        for path in recentFiles.prefix(maxItems) {
            let url = URL(fileURLWithPath: path)
            let item = NSMenuItem(title: url.lastPathComponent, action: #selector(MenuActions.openRecentFile(_:)), keyEquivalent: "")
            item.target = actions
            item.representedObject = url
            item.toolTip = path
            menu.addItem(item)
        }

        // Add separator and Clear item if there are recent files
        if !recentFiles.isEmpty {
            menu.addItem(NSMenuItem.separator())
            let clearItem = NSMenuItem(title: t("Clear Menu"), action: #selector(MenuActions.clearRecentFiles(_:)), keyEquivalent: "")
            clearItem.target = actions
            menu.addItem(clearItem)
        } else {
            // No recent files - show placeholder
            let emptyItem = NSMenuItem(title: t("No Recent Files"), action: nil, keyEquivalent: "")
            emptyItem.isEnabled = false
            menu.addItem(emptyItem)
        }
    }
}

/// Target for all custom menu items. Implements `NSMenuItemValidation` so
/// AppKit can enable/disable items from the key window's state (has image /
/// batch running / model availability).
final class MenuActions: NSObject, NSMenuItemValidation {
    static let shared = MenuActions()
    private override init() {}

    // MARK: - Always-available actions

    @objc func showAbout(_ sender: Any?) {
        PreferencesWindow.shared.showAboutTab()
    }

    @objc func checkForUpdates(_ sender: Any?) {
        MenuBuilder.checkForUpdatesCallback?()
    }

    @objc func showPreferences(_ sender: Any?) {
        MenuBuilder.preferencesCallback?()
    }

    @objc func openFile(_ sender: Any?) {
        MenuBuilder.openFileCallback?()
    }

    @objc func openRecentFile(_ sender: Any?) {
        guard let menuItem = sender as? NSMenuItem,
              let url = menuItem.representedObject as? URL else { return }
        MenuBuilder.openRecentCallback?(url)
    }

    @objc func clearRecentFiles(_ sender: Any?) {
        AppConfig.shared.clearRecentFiles()
        // Rebuild the menu
        if let menu = (sender as? NSMenuItem)?.menu {
            MenuBuilder.buildOpenRecentMenu(menu)
        }
    }

    @objc func newWindow(_ sender: Any?) {
        MenuBuilder.newWindowCallback?()
    }

    @objc func showShortcuts(_ sender: Any?) {
        ShortcutsHelpWindow.shared.show()
    }

    // MARK: - Window-scoped actions (routed to the active window)

    @objc func save(_ sender: Any?) { MenuBuilder.activeWindowProvider?()?.saveCurrentRotation() }
    @objc func saveAs(_ sender: Any?) { MenuBuilder.activeWindowProvider?()?.saveAsImage() }
    @objc func rename(_ sender: Any?) { MenuBuilder.activeWindowProvider?()?.renameCurrentImage() }
    @objc func delete(_ sender: Any?) { MenuBuilder.activeWindowProvider?()?.deleteCurrentImage() }
    @objc func crop(_ sender: Any?) { MenuBuilder.activeWindowProvider?()?.toggleCropMode() }
    @objc func rotateClockwiseAction(_ sender: Any?) { MenuBuilder.activeWindowProvider?()?.rotateClockwise() }
    @objc func rotateCounterclockwiseAction(_ sender: Any?) { MenuBuilder.activeWindowProvider?()?.rotateCounterclockwise() }
    @objc func flipHorizontalAction(_ sender: Any?) { MenuBuilder.activeWindowProvider?()?.flipHorizontalAction() }
    @objc func flipVerticalAction(_ sender: Any?) { MenuBuilder.activeWindowProvider?()?.flipVerticalAction() }
    @objc func zoomIn(_ sender: Any?) { MenuBuilder.activeWindowProvider?()?.zoomIn() }
    @objc func zoomOut(_ sender: Any?) { MenuBuilder.activeWindowProvider?()?.zoomOut() }
    @objc func fitToggle(_ sender: Any?) { MenuBuilder.activeWindowProvider?()?.toggleFitOr100Percent() }
    @objc func playPause(_ sender: Any?) { MenuBuilder.activeWindowProvider?()?.togglePlayPause() }
    @objc func startStopSlideshow(_ sender: Any?) { MenuBuilder.activeWindowProvider?()?.startOrStopSlideshow() }
    @objc func toggleFullScreenAction(_ sender: Any?) { MenuBuilder.activeWindowProvider?()?.toggleFullScreen() }
    @objc func aiUpscale(_ sender: Any?) { MenuBuilder.activeWindowProvider?()?.toggleAIUpscale() }
    @objc func aiDewatermark(_ sender: Any?) { MenuBuilder.activeWindowProvider?()?.toggleAIDewatermark() }
    @objc func aiManualDewatermark(_ sender: Any?) { MenuBuilder.activeWindowProvider?()?.startManualWatermarkRemoval() }
    @objc func aiEnhance(_ sender: Any?) { MenuBuilder.activeWindowProvider?()?.toggleAIEnhance() }
    @objc func aiDedup(_ sender: Any?) { MenuBuilder.activeWindowProvider?()?.runAIDedup() }
    @objc func aiOneClick(_ sender: Any?) { MenuBuilder.activeWindowProvider?()?.runAIOneClickEnhance() }
    @objc func copy(_ sender: Any?) { MenuBuilder.activeWindowProvider?()?.copyImage() }
    @objc func paste(_ sender: Any?) { MenuBuilder.activeWindowProvider?()?.pasteImage() }
    @objc func setAsWallpaper(_ sender: Any?) { MenuBuilder.activeWindowProvider?()?.setAsWallpaper() }
    @objc func toggleThumbnails(_ sender: Any?) { MenuBuilder.activeWindowProvider?()?.toggleThumbnailSidebar() }

    /// Notify menu to update (call after thumbnail sidebar state changes)
    func notifyMenuUpdate() {
        // Force menu validation by posting a notification
        NotificationCenter.default.post(name: NSNotification.Name("MenuNeedsUpdate"), object: nil)
    }

    // MARK: - NSMenuItemValidation

    /// Enable state: items acting on the current image require a window with an
    /// image loaded and no running batch; model-backed AI items additionally
    /// require the model to be downloaded.
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard let action = menuItem.action else { return false }
        switch action {
        case #selector(showAbout(_:)), #selector(checkForUpdates(_:)), #selector(showPreferences(_:)),
             #selector(openFile(_:)), #selector(newWindow(_:)), #selector(showShortcuts(_:)):
            return true
        default:
            break
        }
        guard let provider = MenuBuilder.activeWindowProvider,
              let win = provider() else { return false }
        switch action {
        case #selector(aiUpscale(_:)):
            return win.hasCurrentImage && !win.isBatchRunning && !win.isCurrentImageAnimated && RealESRGANEngine.shared.isAvailable
        case #selector(aiDewatermark(_:)), #selector(aiManualDewatermark(_:)):
            return win.hasCurrentImage && !win.isBatchRunning && !win.isCurrentImageAnimated && U2NetEngine.shared.isAvailable
        case #selector(aiEnhance(_:)):
            return win.hasCurrentImage && !win.isBatchRunning && !win.isCurrentImageAnimated
        case #selector(aiOneClick(_:)):
            return win.hasCurrentImage && !win.isBatchRunning && !win.isCurrentImageAnimated
        case #selector(aiDedup(_:)):
            return win.hasCurrentImage && !win.isBatchRunning && !win.isCurrentImageAnimated && win.imageCount > 1
        case #selector(crop(_:)):
            return win.hasCurrentImage && !win.isBatchRunning && !win.isCurrentImageAnimated
        case #selector(toggleThumbnails(_:)):
            // Update title based on current state
            let t = L10n.shared.t
            if win.isThumbnailSidebarVisible {
                menuItem.title = t("Hide Thumbnails")
            } else {
                menuItem.title = t("Show Thumbnails")
            }
            return win.imageCount > 0
        default:
            break
        }
        return win.hasCurrentImage && !win.isBatchRunning
    }
}

/// Menu delegate that rebuilds the Open Recent menu when it's about to be displayed.
private class OpenRecentMenuDelegate: NSObject, NSMenuDelegate {
    static let shared = OpenRecentMenuDelegate()

    func menuNeedsUpdate(_ menu: NSMenu) {
        MenuBuilder.buildOpenRecentMenu(menu)
    }
}
