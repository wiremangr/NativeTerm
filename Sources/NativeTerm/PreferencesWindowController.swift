import AppKit

@MainActor
final class PreferencesWindowController: NSWindowController, NSFontChanging {
    static let shared = PreferencesWindowController()

    private var fontLabel: NSTextField!
    private var fgWell: NSColorWell!
    private var bgWell: NSColorWell!
    private var cursorWell: NSColorWell!
    private var selectionWell: NSColorWell!
    private var ansiWells: [NSColorWell] = []
    private var alwaysShowVerticalScrollbarCheckbox: NSButton!
    private var alwaysShowHorizontalScrollbarCheckbox: NSButton!

    private init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 500),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "Settings"
        window.center()
        super.init(window: window)
        buildUI()
        loadFromPreferences()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func showWindow(_ sender: Any?) {
        // Pick up manual edits from the config file.
        Preferences.shared.reloadFromDisk()
        loadFromPreferences()
        super.showWindow(sender)
    }

    private func buildUI() {
        guard let window else { return }
        let content = NSView()
        content.translatesAutoresizingMaskIntoConstraints = false
        window.contentView = content

        let title = NSTextField(labelWithString: "Terminal Appearance")
        title.font = NSFont.boldSystemFont(ofSize: 15)
        title.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(title)

        // Font row
        let fontRowLabel = NSTextField(labelWithString: "Font:")
        fontRowLabel.translatesAutoresizingMaskIntoConstraints = false
        fontLabel = NSTextField(labelWithString: "")
        fontLabel.translatesAutoresizingMaskIntoConstraints = false
        fontLabel.textColor = .secondaryLabelColor
        let chooseFontButton = NSButton(title: "Choose…", target: self, action: #selector(chooseFont(_:)))
        chooseFontButton.translatesAutoresizingMaskIntoConstraints = false

        let fontStack = NSStackView(views: [fontRowLabel, fontLabel, chooseFontButton])
        fontStack.orientation = .horizontal
        fontStack.alignment = .firstBaseline
        fontStack.spacing = 8
        fontStack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(fontStack)

        // Color wells
        fgWell = makeColorWell(action: #selector(colorChanged(_:)))
        bgWell = makeColorWell(action: #selector(colorChanged(_:)))
        cursorWell = makeColorWell(action: #selector(colorChanged(_:)))
        selectionWell = makeColorWell(action: #selector(colorChanged(_:)))

        let colorsGrid = NSGridView(views: [
            [NSTextField(labelWithString: "Foreground:"), fgWell],
            [NSTextField(labelWithString: "Background:"), bgWell],
            [NSTextField(labelWithString: "Cursor:"), cursorWell],
            [NSTextField(labelWithString: "Selection:"), selectionWell]
        ])
        colorsGrid.rowSpacing = 8
        colorsGrid.columnSpacing = 12
        colorsGrid.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(colorsGrid)

        // ANSI colors
        let ansiLabel = NSTextField(labelWithString: "ANSI Colors:")
        ansiLabel.font = NSFont.boldSystemFont(ofSize: 12)
        ansiLabel.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(ansiLabel)

        let ansiNames = ["Black", "Red", "Green", "Yellow", "Blue", "Magenta", "Cyan", "White",
                         "Bright Black", "Bright Red", "Bright Green", "Bright Yellow",
                         "Bright Blue", "Bright Magenta", "Bright Cyan", "Bright White"]

        let normalRow = NSStackView()
        normalRow.orientation = .horizontal
        normalRow.spacing = 6
        normalRow.translatesAutoresizingMaskIntoConstraints = false
        let brightRow = NSStackView()
        brightRow.orientation = .horizontal
        brightRow.spacing = 6
        brightRow.translatesAutoresizingMaskIntoConstraints = false

        ansiWells = []
        for i in 0..<16 {
            let well = makeColorWell(action: #selector(colorChanged(_:)))
            well.toolTip = ansiNames[i]
            ansiWells.append(well)
            if i < 8 {
                normalRow.addArrangedSubview(well)
            } else {
                brightRow.addArrangedSubview(well)
            }
        }

        let normalLabel = NSTextField(labelWithString: "Normal")
        normalLabel.textColor = .secondaryLabelColor
        normalLabel.font = NSFont.systemFont(ofSize: 11)
        normalLabel.translatesAutoresizingMaskIntoConstraints = false
        let brightLabel = NSTextField(labelWithString: "Bright")
        brightLabel.textColor = .secondaryLabelColor
        brightLabel.font = NSFont.systemFont(ofSize: 11)
        brightLabel.translatesAutoresizingMaskIntoConstraints = false

        content.addSubview(normalLabel)
        content.addSubview(normalRow)
        content.addSubview(brightLabel)
        content.addSubview(brightRow)

        alwaysShowVerticalScrollbarCheckbox = NSButton(checkboxWithTitle: "Always show vertical scrollbar", target: self, action: #selector(scrollbarOptionChanged(_:)))
        alwaysShowVerticalScrollbarCheckbox.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(alwaysShowVerticalScrollbarCheckbox)

        alwaysShowHorizontalScrollbarCheckbox = NSButton(checkboxWithTitle: "Always show horizontal scrollbar", target: self, action: #selector(scrollbarOptionChanged(_:)))
        alwaysShowHorizontalScrollbarCheckbox.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(alwaysShowHorizontalScrollbarCheckbox)

        let scrollbarNote = NSTextField(wrappingLabelWithString: "Vertical scrollbar is supported. Horizontal scrollbar is saved as an option but not applicable to the terminal grid (terminals reflow by width).")
        scrollbarNote.textColor = .secondaryLabelColor
        scrollbarNote.font = NSFont.systemFont(ofSize: 11)
        scrollbarNote.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(scrollbarNote)

        let resetButton = NSButton(title: "Reset Defaults", target: self, action: #selector(resetDefaults(_:)))
        resetButton.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(resetButton)

        let configPath = Preferences.shared.configFilePath
        let hint = NSTextField(wrappingLabelWithString: "Settings are saved to \(configPath). You can also edit that file manually.")
        hint.textColor = .secondaryLabelColor
        hint.font = NSFont.systemFont(ofSize: 11)
        hint.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(hint)

        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
            title.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),

            fontStack.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 16),
            fontStack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            fontStack.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -20),

            colorsGrid.topAnchor.constraint(equalTo: fontStack.bottomAnchor, constant: 20),
            colorsGrid.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),

            ansiLabel.topAnchor.constraint(equalTo: colorsGrid.bottomAnchor, constant: 20),
            ansiLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),

            normalLabel.topAnchor.constraint(equalTo: ansiLabel.bottomAnchor, constant: 10),
            normalLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),

            normalRow.centerYAnchor.constraint(equalTo: normalLabel.centerYAnchor),
            normalRow.leadingAnchor.constraint(equalTo: normalLabel.trailingAnchor, constant: 12),

            brightLabel.topAnchor.constraint(equalTo: normalLabel.bottomAnchor, constant: 14),
            brightLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),

            brightRow.centerYAnchor.constraint(equalTo: brightLabel.centerYAnchor),
            brightRow.leadingAnchor.constraint(equalTo: normalRow.leadingAnchor),

            alwaysShowVerticalScrollbarCheckbox.topAnchor.constraint(equalTo: brightRow.bottomAnchor, constant: 20),
            alwaysShowVerticalScrollbarCheckbox.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),

            alwaysShowHorizontalScrollbarCheckbox.topAnchor.constraint(equalTo: alwaysShowVerticalScrollbarCheckbox.bottomAnchor, constant: 8),
            alwaysShowHorizontalScrollbarCheckbox.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),

            scrollbarNote.topAnchor.constraint(equalTo: alwaysShowHorizontalScrollbarCheckbox.bottomAnchor, constant: 6),
            scrollbarNote.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            scrollbarNote.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),

            resetButton.topAnchor.constraint(equalTo: scrollbarNote.bottomAnchor, constant: 20),
            resetButton.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),

            hint.topAnchor.constraint(equalTo: resetButton.bottomAnchor, constant: 16),
            hint.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            hint.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            hint.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -20)
        ])
    }

    private func makeColorWell(action: Selector) -> NSColorWell {
        let well = NSColorWell()
        well.controlSize = .small
        well.translatesAutoresizingMaskIntoConstraints = false
        well.widthAnchor.constraint(equalToConstant: 44).isActive = true
        well.heightAnchor.constraint(equalToConstant: 24).isActive = true
        well.target = self
        well.action = action
        return well
    }

    private func loadFromPreferences() {
        let prefs = Preferences.shared
        fontLabel.stringValue = "\(prefs.fontName) \(Int(prefs.fontSize)) pt"
        fgWell.color = prefs.foregroundNSColor
        bgWell.color = prefs.backgroundNSColor
        cursorWell.color = prefs.cursorNSColor
        selectionWell.color = prefs.selectionNSColor
        alwaysShowVerticalScrollbarCheckbox.state = prefs.alwaysShowVerticalScrollbar ? .on : .off
        alwaysShowHorizontalScrollbarCheckbox.state = prefs.alwaysShowHorizontalScrollbar ? .on : .off
        for (i, well) in ansiWells.enumerated() {
            let hex = prefs.ansiHex.indices.contains(i) ? prefs.ansiHex[i] : Preferences.defaultANSI[i]
            well.color = NSColor(hex: hex) ?? .white
        }
    }

    // MARK: - Actions

    @objc private func chooseFont(_ sender: Any?) {
        let fontManager = NSFontManager.shared
        fontManager.target = self
        fontManager.setSelectedFont(Preferences.shared.terminalFont, isMultiple: false)
        fontManager.orderFrontFontPanel(self)
    }

    @objc func changeFont(_ sender: NSFontManager?) {
        guard let sender else { return }
        let newFont = sender.convert(Preferences.shared.terminalFont)
        Preferences.shared.fontName = newFont.fontName
        Preferences.shared.fontSize = newFont.pointSize
        fontLabel.stringValue = "\(newFont.displayName ?? newFont.fontName) \(Int(newFont.pointSize)) pt"
    }

    @objc private func scrollbarOptionChanged(_ sender: NSButton) {
        let prefs = Preferences.shared
        prefs.updateWithoutNotify { p in
            p.alwaysShowVerticalScrollbar = (self.alwaysShowVerticalScrollbarCheckbox.state == .on)
            p.alwaysShowHorizontalScrollbar = (self.alwaysShowHorizontalScrollbarCheckbox.state == .on)
        }
    }

    @objc private func colorChanged(_ sender: NSColorWell) {
        let prefs = Preferences.shared
        switch sender {
        case fgWell:
            prefs.foregroundHex = sender.color.toHexString()
        case bgWell:
            prefs.backgroundHex = sender.color.toHexString()
        case cursorWell:
            prefs.cursorHex = sender.color.toHexString()
        case selectionWell:
            prefs.selectionHex = sender.color.toHexString()
        default:
            if let idx = ansiWells.firstIndex(of: sender) {
                var colors = prefs.ansiHex
                if colors.count != 16 { colors = Preferences.defaultANSI }
                colors[idx] = sender.color.toHexString()
                prefs.ansiHex = colors
            }
        }
    }

    @objc private func resetDefaults(_ sender: Any?) {
        let prefs = Preferences.shared
        prefs.updateWithoutNotify { p in
            p.fontName = Preferences.defaultFontName
            p.fontSize = Preferences.defaultFontSize
            p.foregroundHex = Preferences.defaultForeground
            p.backgroundHex = Preferences.defaultBackground
            p.cursorHex = Preferences.defaultCursor
            p.selectionHex = Preferences.defaultSelection
            p.ansiHex = Preferences.defaultANSI
            p.alwaysShowVerticalScrollbar = false
            p.alwaysShowHorizontalScrollbar = false
        }
        loadFromPreferences()
    }
}
