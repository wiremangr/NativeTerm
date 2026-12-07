import AppKit

@MainActor
final class ProfileManagerWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    var onChange: (() -> Void)?

    private let table = NSTableView()
    private var profiles: [SessionProfile] = []

    private let nameField = NSTextField()
    private let hostField = NSTextField()
    private let portField = NSTextField()
    private let userField = NSTextField()
    private let initialDirField = NSTextField()
    private let identityField = NSTextField()
    private let aliasField = NSTextField()
    private let useAliasCheckbox = NSButton(checkboxWithTitle: "Use SSH config alias", target: nil, action: nil)
    private let authPopup = NSPopUpButton()
    private let passwordStoragePopup = NSPopUpButton()
    private let compressionCheckbox = NSButton(checkboxWithTitle: "Compression", target: nil, action: nil)
    private let keepAliveCheckbox = NSButton(checkboxWithTitle: "Keep alive", target: nil, action: nil)
    private let sshAliasPopup = NSPopUpButton()
    private let useCustomCommandCheckbox = NSButton(checkboxWithTitle: "Use custom SSH command", target: nil, action: nil)
    private let customCommandField = NSTextField()
    private let antiIdleEnabledCheckbox = NSButton(checkboxWithTitle: "Enable Anti-Idle (send characters to keep session active)", target: nil, action: nil)
    private let antiIdleIntervalField = NSTextField()
    private let antiIdleStringField = NSTextField()
    private let statusLabel = NSTextField(labelWithString: "")

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 560),
                              styleMask: [.titled, .closable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "Connection Profiles"
        window.center()
        super.init(window: window)
        buildUI()
        reload()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func buildUI() {
        guard let content = window?.contentView else { return }

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        col.title = "Profiles"
        col.width = 220
        table.addTableColumn(col)
        table.headerView = nil
        table.delegate = self
        table.dataSource = self
        table.target = self
        table.action = #selector(selectionChanged(_:))
        scroll.documentView = table

        let newBtn = NSButton(title: "New", target: self, action: #selector(newProfile(_:)))
        let dupBtn = NSButton(title: "Duplicate", target: self, action: #selector(duplicateProfile(_:)))
        let delBtn = NSButton(title: "Delete", target: self, action: #selector(deleteProfile(_:)))
        let saveBtn = NSButton(title: "Save", target: self, action: #selector(saveProfile(_:)))
        for b in [newBtn, dupBtn, delBtn, saveBtn] { b.bezelStyle = .rounded }

        let leftButtons = NSStackView(views: [newBtn, dupBtn, delBtn])
        leftButtons.orientation = .horizontal
        leftButtons.spacing = 8
        leftButtons.translatesAutoresizingMaskIntoConstraints = false

        let left = NSStackView(views: [scroll, leftButtons])
        left.orientation = .vertical
        left.spacing = 8
        left.translatesAutoresizingMaskIntoConstraints = false

        // Form
        let form = NSGridView()
        form.translatesAutoresizingMaskIntoConstraints = false
        form.rowSpacing = 8
        form.columnSpacing = 10

        authPopup.addItems(withTitles: SessionProfile.AuthMethod.allCases.map { $0.label })
        passwordStoragePopup.addItems(withTitles: SessionProfile.PasswordStorage.allCases.map { $0.label })
        useAliasCheckbox.target = self
        useAliasCheckbox.action = #selector(aliasToggleChanged(_:))
        sshAliasPopup.target = self
        sshAliasPopup.action = #selector(aliasPicked(_:))
        useCustomCommandCheckbox.target = self
        useCustomCommandCheckbox.action = #selector(customCommandToggleChanged(_:))
        customCommandField.placeholderString = "ssh -p 22 user@host"
        antiIdleEnabledCheckbox.target = self
        antiIdleEnabledCheckbox.action = #selector(antiIdleToggleChanged(_:))
        antiIdleIntervalField.placeholderString = "180"
        antiIdleStringField.placeholderString = "Space (default)"

        let reloadAliasesBtn = NSButton(title: "Reload SSH Aliases", target: self, action: #selector(reloadAliases(_:)))
        reloadAliasesBtn.bezelStyle = .rounded

        func row(_ label: String, _ view: NSView) -> [NSView] {
            let l = NSTextField(labelWithString: label)
            l.alignment = .right
            return [l, view]
        }

        form.addRow(with: row("Name:", nameField))
        form.addRow(with: row("", useAliasCheckbox))
        form.addRow(with: row("SSH Alias:", sshAliasPopup))
        form.addRow(with: row("Alias (manual):", aliasField))
        form.addRow(with: row("", reloadAliasesBtn))
        form.addRow(with: row("Host:", hostField))
        form.addRow(with: row("Port:", portField))
        form.addRow(with: row("Username:", userField))
        form.addRow(with: row("Auth method:", authPopup))
        form.addRow(with: row("Identity file:", identityField))
        form.addRow(with: row("Password storage:", passwordStoragePopup))
        form.addRow(with: row("Initial remote dir:", initialDirField))
        form.addRow(with: row("", useCustomCommandCheckbox))
        form.addRow(with: row("Custom SSH command:", customCommandField))
        form.addRow(with: row("Options:", compressionCheckbox))
        form.addRow(with: [NSTextField(labelWithString: ""), keepAliveCheckbox])
        form.addRow(with: row("Anti-Idle:", antiIdleEnabledCheckbox))
        form.addRow(with: row("Anti-idle interval (s):", antiIdleIntervalField))
        form.addRow(with: row("Anti-idle send:", antiIdleStringField))

        for field in [nameField, hostField, portField, userField, initialDirField, identityField, aliasField, customCommandField, antiIdleIntervalField, antiIdleStringField] {
            field.translatesAutoresizingMaskIntoConstraints = false
            field.widthAnchor.constraint(greaterThanOrEqualToConstant: 320).isActive = true
        }

        let saveRow = NSStackView(views: [saveBtn])
        saveRow.orientation = .horizontal
        saveRow.translatesAutoresizingMaskIntoConstraints = false

        statusLabel.textColor = .secondaryLabelColor
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        let formWrapper = NSStackView(views: [form, saveRow, statusLabel])
        formWrapper.orientation = .vertical
        formWrapper.alignment = .leading
        formWrapper.spacing = 12
        formWrapper.translatesAutoresizingMaskIntoConstraints = false

        let split = NSSplitView()
        split.isVertical = true
        split.dividerStyle = .thin
        split.translatesAutoresizingMaskIntoConstraints = false
        split.addArrangedSubview(left)
        split.addArrangedSubview(formWrapper)
        content.addSubview(split)

        NSLayoutConstraint.activate([
            split.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
            split.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            split.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            split.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12),
            left.widthAnchor.constraint(greaterThanOrEqualToConstant: 220),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 300),
        ])

        reloadAliases(nil)
    }

    private func reload() {
        profiles = SessionStore.shared.loadProfiles()
        table.reloadData()
        if !profiles.isEmpty {
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            loadSelectedIntoForm()
        } else {
            clearForm()
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { profiles.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let tf = NSTextField(labelWithString: profiles[row].name)
        return tf
    }

    @objc private func selectionChanged(_ sender: Any?) { loadSelectedIntoForm() }

    private func selectedProfile() -> SessionProfile? {
        let row = table.selectedRow
        guard row >= 0, row < profiles.count else { return nil }
        return profiles[row]
    }

    private func loadSelectedIntoForm() {
        guard let p = selectedProfile() else { clearForm(); return }
        nameField.stringValue = p.name
        hostField.stringValue = p.host
        portField.stringValue = String(p.port)
        userField.stringValue = p.username
        initialDirField.stringValue = p.initialDirectory
        identityField.stringValue = p.identityFile
        aliasField.stringValue = p.sshAlias
        useAliasCheckbox.state = p.useSSHConfigAlias ? .on : .off
        compressionCheckbox.state = p.compression ? .on : .off
        keepAliveCheckbox.state = p.keepAlive ? .on : .off
        useCustomCommandCheckbox.state = p.useCustomCommand ? .on : .off
        customCommandField.stringValue = p.customCommand
        antiIdleEnabledCheckbox.state = p.antiIdleEnabled ? .on : .off
        antiIdleIntervalField.stringValue = String(p.antiIdleIntervalSeconds)
        antiIdleStringField.stringValue = p.antiIdleString
        if let idx = SessionProfile.AuthMethod.allCases.firstIndex(of: p.authMethod) { authPopup.selectItem(at: idx) }
        if let idx = SessionProfile.PasswordStorage.allCases.firstIndex(of: p.passwordStorage) { passwordStoragePopup.selectItem(at: idx) }
        syncAliasPopupSelection(with: p.sshAlias)
        updateAliasUI()
        statusLabel.stringValue = "File: \(SessionStore.shared.fileURL(for: p.fileName).path)"
    }

    private func clearForm() {
        nameField.stringValue = ""
        hostField.stringValue = ""
        portField.stringValue = "22"
        userField.stringValue = NSUserName()
        initialDirField.stringValue = "~"
        identityField.stringValue = "~/.ssh/id_ed25519"
        aliasField.stringValue = ""
        useAliasCheckbox.state = .off
        compressionCheckbox.state = .off
        keepAliveCheckbox.state = .on
        useCustomCommandCheckbox.state = .off
        customCommandField.stringValue = ""
        antiIdleEnabledCheckbox.state = .off
        antiIdleIntervalField.stringValue = "180"
        antiIdleStringField.stringValue = " "
        authPopup.selectItem(at: 0)
        passwordStoragePopup.selectItem(at: 0)
        updateAliasUI()
        statusLabel.stringValue = ""
    }

    private func formToProfile(base: SessionProfile?) -> SessionProfile {
        var p = base ?? SessionProfile.makeNew()
        p.name = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        p.host = hostField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        p.port = Int(portField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 22
        p.username = userField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        p.initialDirectory = initialDirField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        p.identityFile = identityField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        p.sshAlias = aliasField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        p.useSSHConfigAlias = useAliasCheckbox.state == .on
        p.compression = compressionCheckbox.state == .on
        p.keepAlive = keepAliveCheckbox.state == .on
        p.useCustomCommand = useCustomCommandCheckbox.state == .on
        p.customCommand = customCommandField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        p.antiIdleEnabled = antiIdleEnabledCheckbox.state == .on
        p.antiIdleIntervalSeconds = Int(antiIdleIntervalField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 180
        // Preserve the string exactly as typed (space is meaningful); only normalize empty to a single space default.
        let rawAntiIdle = antiIdleStringField.stringValue
        p.antiIdleString = rawAntiIdle.isEmpty ? " " : rawAntiIdle
        let authIdx = authPopup.indexOfSelectedItem
        if authIdx >= 0 && authIdx < SessionProfile.AuthMethod.allCases.count { p.authMethod = SessionProfile.AuthMethod.allCases[authIdx] }
        let psIdx = passwordStoragePopup.indexOfSelectedItem
        if psIdx >= 0 && psIdx < SessionProfile.PasswordStorage.allCases.count { p.passwordStorage = SessionProfile.PasswordStorage.allCases[psIdx] }
        return p
    }

    @objc private func newProfile(_ sender: Any?) {
        let p = SessionProfile.makeNew()
        do {
            let saved = try SessionStore.shared.save(p)
            reload()
            if let idx = profiles.firstIndex(where: { $0.fileName == saved.fileName }) {
                table.selectRowIndexes(IndexSet(integer: idx), byExtendingSelection: false)
                loadSelectedIntoForm()
            }
            onChange?()
        } catch {
            showAlert("Could not create profile", error.localizedDescription)
        }
    }

    @objc private func duplicateProfile(_ sender: Any?) {
        guard let p = selectedProfile() else { return }
        do {
            let saved = try SessionStore.shared.duplicate(p)
            reload()
            if let idx = profiles.firstIndex(where: { $0.fileName == saved.fileName }) {
                table.selectRowIndexes(IndexSet(integer: idx), byExtendingSelection: false)
                loadSelectedIntoForm()
            }
            onChange?()
        } catch {
            showAlert("Could not duplicate profile", error.localizedDescription)
        }
    }

    @objc private func deleteProfile(_ sender: Any?) {
        guard let p = selectedProfile() else { return }
        let alert = NSAlert()
        alert.messageText = "Delete profile \"\(p.name)\"?"
        alert.informativeText = "This removes the config file from ~/.config/NativeTerm/sessions/."
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            try SessionStore.shared.delete(p)
            KeychainHelper.deletePassword(service: "nativeterm-sftp", account: p.fileName)
            reload()
            onChange?()
        } catch {
            showAlert("Could not delete profile", error.localizedDescription)
        }
    }

    @objc private func saveProfile(_ sender: Any?) {
        let base = selectedProfile()
        let updated = formToProfile(base: base)
        let errors = updated.validate()
        if !errors.isEmpty {
            showAlert("Invalid profile", errors.joined(separator: "\n"))
            return
        }
        do {
            let old = base?.fileName
            let saved = try SessionStore.shared.save(updated)
            if let old, old != saved.fileName {
                // remove old file
                let oldURL = SessionStore.shared.fileURL(for: old)
                if FileManager.default.fileExists(atPath: oldURL.path) {
                    try? FileManager.default.removeItem(at: oldURL)
                }
                // move keychain password
                if let pw = KeychainHelper.loadPassword(service: "nativeterm-sftp", account: old) {
                    KeychainHelper.savePassword(service: "nativeterm-sftp", account: saved.fileName, password: pw)
                    KeychainHelper.deletePassword(service: "nativeterm-sftp", account: old)
                }
            }
            reload()
            if let idx = profiles.firstIndex(where: { $0.fileName == saved.fileName }) {
                table.selectRowIndexes(IndexSet(integer: idx), byExtendingSelection: false)
                loadSelectedIntoForm()
            }
            statusLabel.stringValue = "Saved: \(SessionStore.shared.fileURL(for: saved.fileName).path)"
            onChange?()
        } catch {
            showAlert("Could not save profile", error.localizedDescription)
        }
    }

    @objc private func reloadAliases(_ sender: Any?) {
        let aliases = SSHConfig.loadAliases()
        sshAliasPopup.removeAllItems()
        sshAliasPopup.addItem(withTitle: "(none)")
        for a in aliases {
            sshAliasPopup.addItem(withTitle: a.name)
        }
        if let p = selectedProfile() { syncAliasPopupSelection(with: p.sshAlias) }
    }

    @objc private func aliasPicked(_ sender: Any?) {
        let title = sshAliasPopup.titleOfSelectedItem ?? ""
        if title != "(none)" {
            aliasField.stringValue = title
            // fill known fields
            let aliases = SSHConfig.loadAliases()
            if let a = aliases.first(where: { $0.name == title }) {
                if let hn = a.hostName { hostField.stringValue = hn }
                if let u = a.user { userField.stringValue = u }
                if let p = a.port { portField.stringValue = String(p) }
                if let id = a.identityFile { identityField.stringValue = id }
            }
        }
    }

    @objc private func aliasToggleChanged(_ sender: Any?) { updateAliasUI() }
    @objc private func customCommandToggleChanged(_ sender: Any?) { updateAliasUI() }
    @objc private func antiIdleToggleChanged(_ sender: Any?) { updateAliasUI() }

    private func updateAliasUI() {
        let useCustom = useCustomCommandCheckbox.state == .on
        customCommandField.isEnabled = useCustom

        let useAlias = useAliasCheckbox.state == .on
        // When custom command is enabled, the normal SSH connection fields are not used.
        useAliasCheckbox.isEnabled = !useCustom
        aliasField.isEnabled = !useCustom && useAlias
        sshAliasPopup.isEnabled = !useCustom && useAlias
        hostField.isEnabled = !useCustom && !useAlias
        portField.isEnabled = !useCustom && !useAlias
        userField.isEnabled = !useCustom && !useAlias
        authPopup.isEnabled = !useCustom
        identityField.isEnabled = !useCustom
        passwordStoragePopup.isEnabled = !useCustom
        compressionCheckbox.isEnabled = !useCustom
        keepAliveCheckbox.isEnabled = !useCustom

        let antiIdleEnabled = antiIdleEnabledCheckbox.state == .on
        antiIdleIntervalField.isEnabled = antiIdleEnabled
        antiIdleStringField.isEnabled = antiIdleEnabled
    }

    private func syncAliasPopupSelection(with alias: String) {
        if alias.isEmpty { sshAliasPopup.selectItem(at: 0); return }
        if let item = sshAliasPopup.item(withTitle: alias) {
            sshAliasPopup.select(item)
        }
    }

    private func showAlert(_ title: String, _ message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.runModal()
    }
}
