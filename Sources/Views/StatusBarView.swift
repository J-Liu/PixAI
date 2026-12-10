// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright © 2026 Jia Liu

import AppKit

/// Bottom status bar with left-to-right layout: filename | gap | file size | gap | resolution | gap | zoom controls | gap | index
class StatusBarView: NSView {
    let filenameLabel: NSTextField
    let fileSizeLabel: NSTextField
    let resolutionLabel: NSTextField
    let zoomOutButton: NSButton
    let zoomField: NSTextField
    let zoomInButton: NSButton
    let fitButton: NSButton
    let indexLabel: NSTextField
    let aiMarkLabel: NSTextField

    private let onZoomIn: () -> Void
    private let onZoomOut: () -> Void
    private let onFitToggle: () -> Void
    var onZoomValueChange: ((Int) -> Void)?
    var onResignFocus: (() -> Void)?
    var onInvalidZoomInput: (() -> Void)?

    // Character widths (monospaced font, ~7px per char)
    private static let charWidth: CGFloat = 7
    private static let filenameChars: CGFloat = 30
    private static let gapChars: CGFloat = 5
    private static let fileSizeChars: CGFloat = 10
    private static let resolutionChars: CGFloat = 18
    private static let zoomGroupChars: CGFloat = 17  // [-] [100%] [+] [fit]
    private static let indexChars: CGFloat = 12  // Enough for "9999 / 9999"
    private static let aiMarkChars: CGFloat = 15

    init(onZoomIn: @escaping () -> Void,
         onZoomOut: @escaping () -> Void,
         onFitToggle: @escaping () -> Void) {
        self.onZoomIn = onZoomIn
        self.onZoomOut = onZoomOut
        self.onFitToggle = onFitToggle

        // Create all labels with monospaced font
        filenameLabel = Self.createLabel()
        fileSizeLabel = Self.createLabel()
        resolutionLabel = Self.createLabel()
        zoomField = Self.createEditableField(width: 50, alignment: .center)
        indexLabel = Self.createLabel(alignment: .right)
        aiMarkLabel = Self.createLabel()

        zoomOutButton = NSButton()
        zoomInButton = NSButton()
        fitButton = NSButton()

        super.init(frame: .zero)

        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 0.15, alpha: 0.9).cgColor

        configureButton(zoomOutButton, symbolName: "minus")
        configureButton(zoomInButton, symbolName: "plus")
        configureButton(fitButton, symbolName: "arrow.down.left.and.arrow.up.right")

        // Set up zoom field delegate and change notification
        zoomField.delegate = self
        NotificationCenter.default.addObserver(self, selector: #selector(zoomFieldTextChanged(_:)), name: NSControl.textDidChangeNotification, object: zoomField)

        addSubview(filenameLabel)
        addSubview(fileSizeLabel)
        addSubview(resolutionLabel)
        addSubview(zoomOutButton)
        addSubview(zoomField)
        addSubview(zoomInButton)
        addSubview(fitButton)
        addSubview(indexLabel)
        addSubview(aiMarkLabel)
    }

    private static func createLabel(width: CGFloat? = nil, alignment: NSTextAlignment = .left) -> NSTextField {
        let label = NSTextField(labelWithString: "")
        label.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        label.textColor = NSColor(white: 0.92, alpha: 1)
        label.alignment = alignment
        label.lineBreakMode = .byTruncatingTail
        label.isEditable = false
        label.isBezeled = false
        label.isBordered = false
        return label
    }

    private static func createEditableField(width: CGFloat, alignment: NSTextAlignment = .center) -> NSTextField {
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: width, height: 20))
        field.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        field.textColor = NSColor(white: 0.92, alpha: 1)
        field.alignment = alignment
        field.isEditable = true
        field.isBezeled = false
        field.isBordered = false
        field.drawsBackground = false
        field.stringValue = "100%"
        return field
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func configureButton(_ button: NSButton, symbolName: String) {
        button.isBordered = false
        button.bezelStyle = .regularSquare
        button.imagePosition = .imageOnly
        button.title = ""

        let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular)
        if let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?.withSymbolConfiguration(config) {
            image.isTemplate = true
            button.image = image
        }
        button.contentTintColor = AutoHideToolbar.buttonColor

        button.target = self
        button.action = #selector(buttonTapped(_:))
    }

    @objc private func buttonTapped(_ sender: NSButton) {
        // Make zoom field resign first responder when any button is tapped
        if zoomField == window?.firstResponder {
            onResignFocus?()
        }

        if sender == zoomInButton {
            onZoomIn()
        } else if sender == zoomOutButton {
            onZoomOut()
        } else if sender == fitButton {
            onFitToggle()
        }
    }

    @objc private func zoomFieldTextChanged(_ notification: Notification) {
        guard let field = notification.object as? NSTextField, field == zoomField else { return }

        // Get the current text and filter it
        let currentText = field.stringValue

        // Remove any non-digit characters
        let digits = currentText.unicodeScalars.filter { CharacterSet.decimalDigits.contains($0) }
        var filtered = String(String.UnicodeScalarView(digits))

        // Remove leading zeros (unless it's just "0")
        while filtered.hasPrefix("0") && filtered.count > 1 {
            filtered.removeFirst()
        }

        // Update the field if it changed
        if filtered != currentText {
            // Preserve cursor position
            let editor = window?.fieldEditor(false, for: field)
            let selectedRange = editor?.selectedRange ?? NSRange(location: 0, length: 0)

            field.stringValue = filtered

            // Restore cursor position (adjusted for length change)
            let newLocation = min(selectedRange.location, filtered.count)
            editor?.selectedRange = NSRange(location: newLocation, length: 0)
        }
    }

    override func layout() {
        super.layout()

        let buttonSize: CGFloat = 24
        let y = (bounds.height - 16) / 2
        let buttonY = (bounds.height - buttonSize) / 2
        let gap = Self.gapChars * Self.charWidth
        let startX: CGFloat = 12

        var x = startX

        // Filename (30 chars)
        let filenameWidth = Self.filenameChars * Self.charWidth
        filenameLabel.frame = NSRect(x: x, y: y, width: filenameWidth, height: 16)
        x += filenameWidth + gap

        // File size (10 chars)
        let fileSizeWidth = Self.fileSizeChars * Self.charWidth
        fileSizeLabel.frame = NSRect(x: x, y: y, width: fileSizeWidth, height: 16)
        x += fileSizeWidth + gap

        // Resolution (18 chars)
        let resolutionWidth = Self.resolutionChars * Self.charWidth
        resolutionLabel.frame = NSRect(x: x, y: y, width: resolutionWidth, height: 16)
        x += resolutionWidth + gap

        // Zoom controls: [-] [100%] [+] [fit]
        let zoomGap: CGFloat = 4
        zoomOutButton.frame = NSRect(x: x, y: buttonY, width: buttonSize, height: buttonSize)
        x += buttonSize + zoomGap
        zoomField.frame = NSRect(x: x, y: (bounds.height - 20) / 2, width: 50, height: 20)
        x += 50 + zoomGap
        zoomInButton.frame = NSRect(x: x, y: buttonY, width: buttonSize, height: buttonSize)
        x += buttonSize + zoomGap
        fitButton.frame = NSRect(x: x, y: buttonY, width: buttonSize, height: buttonSize)
        x += buttonSize + gap

        // AI mark (optional, 15 chars)
        if !aiMarkLabel.stringValue.isEmpty {
            let aiWidth = Self.aiMarkChars * Self.charWidth
            aiMarkLabel.frame = NSRect(x: x, y: y, width: aiWidth, height: 16)
            x += aiWidth + gap
        } else {
            aiMarkLabel.frame = .zero
        }

        // Index (10 chars)
        let indexWidth = Self.indexChars * Self.charWidth
        indexLabel.frame = NSRect(x: x, y: y, width: indexWidth, height: 16)
    }

    /// Update the fit button icon (fit vs 100%).
    func setFitButtonShowsFitIcon(_ showsFit: Bool) {
        let name = showsFit ? "arrow.down.left.and.arrow.up.right" : "1.square"
        let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular)
        if let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config) {
            image.isTemplate = true
            fitButton.image = image
        }
    }

    /// Update the zoom percentage display.
    func setZoomPercentage(_ percent: Int) {
        zoomField.stringValue = "\(percent)%"
    }
}

// MARK: - NSTextFieldDelegate for zoom field

extension StatusBarView: NSTextFieldDelegate {
    func controlTextDidBeginEditing(_ obj: Notification) {
        guard obj.object as? NSTextField == zoomField else { return }
        // Remove % when editing starts, keep only digits
        // Need to also update the field editor's text
        if let fieldEditor = window?.fieldEditor(false, for: zoomField) {
            let currentText = fieldEditor.string
            let digits = currentText.unicodeScalars.filter { CharacterSet.decimalDigits.contains($0) }
            fieldEditor.string = String(String.UnicodeScalarView(digits))
        }
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard obj.object as? NSTextField == zoomField else { return }
        parseAndApplyZoom()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(insertNewline(_:)) {
            // Enter key: apply zoom and end editing
            parseAndApplyZoom()
            onResignFocus?()
            return true
        }
        if commandSelector == #selector(cancelOperation(_:)) {
            // Escape key: cancel editing and restore value
            onResignFocus?()
            return true
        }
        return false
    }

    // Filter input: only allow digits, no leading zeros
    func control(_ control: NSControl, textView: NSTextView, shouldChangeCharactersIn affectedCharRange: NSRange, replacementString: String) -> Bool {
        // Only allow digits in replacement
        if !replacementString.isEmpty {
            let digits = CharacterSet.decimalDigits
            for char in replacementString.unicodeScalars {
                if !digits.contains(char) {
                    return false
                }
            }
        }

        // Get the current text and remove any non-digits first (handles % that might be there)
        let currentText = textView.string
        let currentDigits = currentText.unicodeScalars.filter { CharacterSet.decimalDigits.contains($0) }
        let cleanCurrent = String(String.UnicodeScalarView(currentDigits))

        // Calculate what the new text would be after the replacement
        let newCleanText: String
        if replacementString.isEmpty {
            // Deletion: remove characters at affectedCharRange from clean text
            let nsClean = cleanCurrent as NSString
            if affectedCharRange.location < nsClean.length {
                newCleanText = nsClean.replacingCharacters(in: affectedCharRange, with: "")
            } else {
                newCleanText = cleanCurrent
            }
        } else {
            // Insertion: the clean text plus the replacement
            let nsClean = cleanCurrent as NSString
            let safeRange = NSRange(location: min(affectedCharRange.location, nsClean.length),
                                    length: min(affectedCharRange.length, max(0, nsClean.length - affectedCharRange.location)))
            newCleanText = nsClean.replacingCharacters(in: safeRange, with: replacementString)
        }

        // Don't allow leading zero (unless it's just "0")
        if newCleanText.hasPrefix("0") && newCleanText.count > 1 {
            return false
        }

        return true
    }

    private func parseAndApplyZoom() {
        let text = zoomField.stringValue

        // Remove % if present and parse number
        let cleaned = text.replacingOccurrences(of: "%", with: "").trimmingCharacters(in: .whitespaces)
        guard let percent = Int(cleaned), percent > 0, percent <= 1000 else {
            // Invalid input (0, empty, or > 1000), restore previous value
            onInvalidZoomInput?()
            return
        }

        onZoomValueChange?(percent)
    }
}
