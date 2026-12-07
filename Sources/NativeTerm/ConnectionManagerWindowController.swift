import AppKit

@MainActor
final class ConnectionManagerWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate, NSControlTextEditingDelegate {
    static let shared = ConnectionManagerWindowController()

    private let searchField = NSSearchField()
    private let tableView = NSTableView()
    private let sshButton = NSButton(title: "SSH", target: nil, action: nil)
    private let sftpButton = NSButton(title: "SFTP", target: nil, action: nil)
    private let statusLabel = NSTextField(labelWithString: "")
    private let countLabel = NSTextField(labelWithString: "")

    private var allProfiles: [SessionProfile] = []
    private var filteredProfiles: [SessionProfile] = []
    private var profileManager: ProfileManagerWindowController?

    private init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 420),
                              styleMask: [.titled, .closable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "Connections"
        window.center()
        window.minSize = NSSize(width: 560, height: 320)
        super.init(window: window)
        buildUI()
        reloadProfiles()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func showAndActivate() {
        reloadProfiles()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeFirstResponder(searchField)
        applyFilter()
    }

    private func buildUI() {
        guard let content = window?.contentView else { return }

        let title = NSTextField(labelWithString: "Connection Manager")
        title.font = .boldSystemFont(ofSize: 15)
        title.translatesAutoresizingMaskIntoConstraints = false

        let subtitle = NSTextField(labelWithString: "Search saved profiles, then launch SSH (Enter) or SFTP.")
        subtitle.textColor = .secondaryLabelColor
        subtitle.font = .systemFont(ofSize: 12)
        subtitle.translatesAutoresizingMaskIntoConstraints = false

        searchField.placeholderString = "Search profiles (e.g. bsd)"
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.delegate = self
        searchField.target = self
        searchField.action = #selector(searchChanged(_:))

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let nameCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        nameCol.title = "Name"
        nameCol.width = 220
        let userCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("user"))
        userCol.title = "User"
        userCol.width = 120
        let hostCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("host"))
        hostCol.title = "Host"
        hostCol.width = 200
        let portCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("port"))
        portCol.title = "Port"
        portCol.width = 60
        tableView.addTableColumn(nameCol)
        tableView.addTableColumn(userCol)
        tableView.addTableColumn(hostCol)
        tableView.addTableColumn(portCol)
        tableView.delegate = self
        tableView.dataSource = self
        tableView.allowsMultipleSelection = true
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.doubleAction = #selector(doubleClickedRow(_:))
        tableView.target = self
        scroll.documentView = tableView

        sshButton.bezelStyle = .rounded
        sshButton.keyEquivalent = "\r"
        sshButton.target = self
        sshButton.action = #selector(sshPressed(_:))
        // Make SSH visually emphasized/default.
        if #available(macOS 11.0, *) {
            sshButton.bezelColor = .controlAccentColor
            sshButton.hasDestructiveAction = false
        }

        sftpButton.bezelStyle = .rounded
        sftpButton.target = self
        sftpButton.action = #selector(sftpPressed(_:))

        let manageButton = NSButton(title: "Manage Profiles…", target: self, action: #selector(manageProfilesPressed(_:)))
        manageButton.bezelStyle = .rounded

        statusLabel.textColor = .secondaryLabelColor
        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        countLabel.textColor = .secondaryLabelColor
        countLabel.font = .systemFont(ofSize: 11)
        countLabel.alignment = .right
        countLabel.translatesAutoresizingMaskIntoConstraints = false

        let buttons = NSStackView(views: [sshButton, sftpButton, manageButton])
        buttons.orientation = .horizontal
        buttons.spacing = 8
        buttons.translatesAutoresizingMaskIntoConstraints = false

        let bottom = NSStackView(views: [statusLabel, countLabel])
        bottom.orientation = .horizontal
        bottom.distribution = .fill
        bottom.spacing = 8
        bottom.translatesAutoresizingMaskIntoConstraints = false

        content.addSubview(title)
        content.addSubview(subtitle)
        content.addSubview(searchField)
        content.addSubview(scroll)
        content.addSubview(buttons)
        content.addSubview(bottom)

        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: content.topAnchor, constant: 14),
            title.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),

            subtitle.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 4),
            subtitle.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            subtitle.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -14),

            searchField.topAnchor.constraint(equalTo: subtitle.bottomAnchor, constant: 10),
            searchField.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            searchField.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),

            scroll.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 10),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            scroll.bottomAnchor.constraint(equalTo: buttons.topAnchor, constant: -10),

            buttons.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            buttons.bottomAnchor.constraint(equalTo: bottom.topAnchor, constant: -8),

            bottom.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            bottom.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            bottom.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -10),

            countLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 120),
        ])
    }

    // MARK: - Data

    private func reloadProfiles() {
        allProfiles = SessionStore.shared.loadProfiles()
        applyFilter()
    }

    private func applyFilter() {
        let q = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty {
            filteredProfiles = allProfiles
        } else {
            filteredProfiles = allProfiles.filter { $0.name.lowercased().contains(q) }
        }
        // Preserve selection by fileName when possible.
        let selected = selectedProfiles().map { $0.fileName }
        tableView.reloadData()
        if !selected.isEmpty {
            var indexes = IndexSet()
            for (i, p) in filteredProfiles.enumerated() where selected.contains(p.fileName) {
                indexes.insert(i)
            }
            if !indexes.isEmpty {
                tableView.selectRowIndexes(indexes, byExtendingSelection: false)
            } else if !filteredProfiles.isEmpty {
                tableView.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            }
        } else if !filteredProfiles.isEmpty {
            tableView.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        }
        updateStatus()
    }

    private func selectedProfiles() -> [SessionProfile] {
        tableView.selectedRowIndexes.compactMap { idx in
            guard idx >= 0, idx < filteredProfiles.count else { return nil }
            return filteredProfiles[idx]
        }
    }

    // MARK: - Actions

    @objc private func searchChanged(_ sender: Any?) {
        applyFilter()
    }

    func controlTextDidChange(_ obj: Notification) {
        if (obj.object as AnyObject?) === searchField {
            applyFilter()
        }
    }

    // Cmd+A in search field selects all visible/filtered rows (not search text).
    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.selectAll(_:)) {
            selectAllVisibleRows()
            return true
        }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            launchSSHSelected()
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            window?.close()
            return true
        }
        return false
    }

    private func selectAllVisibleRows() {
        guard !filteredProfiles.isEmpty else {
            tableView.deselectAll(nil)
            updateStatus()
            return
        }
        tableView.selectRowIndexes(IndexSet(integersIn: 0..<filteredProfiles.count), byExtendingSelection: false)
        // Keep focus in search field so user can continue typing.
        window?.makeFirstResponder(searchField)
        updateStatus()
    }

    @objc private func sshPressed(_ sender: Any?) {
        launchSSHSelected()
    }

    @objc private func doubleClickedRow(_ sender: Any?) {
        let row = tableView.clickedRow
        guard row >= 0, row < filteredProfiles.count else { return }
        tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        launchSSHSelected()
    }

    private func launchSSHSelected() {
        let selected = selectedProfiles()
        guard !selected.isEmpty else {
            NSSound.beep()
            updateStatus()
            return
        }
        // Open one terminal tab per selected profile.
        for profile in selected {
            TerminalWindowController.openSSHSession(profile: profile)
        }
        // Predictable behavior: close manager after launching.
        window?.close()
    }

    @objc private func sftpPressed(_ sender: Any?) {
        let selected = selectedProfiles()
        guard selected.count == 1, let profile = selected.first else {
            updateStatus()
            return
        }
        SFTPWindowController.shared.showAndActivate(profile: profile)
        window?.close()
    }

    @objc private func manageProfilesPressed(_ sender: Any?) {
        if let profileManager {
            profileManager.showWindow(nil)
            profileManager.window?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let manager = ProfileManagerWindowController()
        manager.onChange = { [weak self] in
            self?.reloadProfiles()
        }
        profileManager = manager
        manager.showWindow(nil)
        manager.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    override func cancelOperation(_ sender: Any?) {
        window?.close()
    }

    private func updateStatus() {
        let count = selectedProfiles().count
        if count == 0 {
            countLabel.stringValue = filteredProfiles.isEmpty ? "No matches" : "No selection"
        } else {
            countLabel.stringValue = "\(count) selected"
        }
        sshButton.title = count > 1 ? "SSH (\(count))" : "SSH"
        sshButton.isEnabled = count > 0
        sftpButton.isEnabled = count == 1
        if count > 1 {
            statusLabel.stringValue = "Select one connection for SFTP."
        } else if filteredProfiles.isEmpty {
            statusLabel.stringValue = "No matching profiles."
        } else {
            statusLabel.stringValue = "Enter = SSH, double-click = SSH, SFTP = one profile."
        }
    }

    // MARK: - Table

    func numberOfRows(in tableView: NSTableView) -> Int { filteredProfiles.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row < filteredProfiles.count else { return nil }
        let p = filteredProfiles[row]
        let id = tableColumn?.identifier.rawValue ?? "name"
        let text: String
        switch id {
        case "name": text = p.name
        case "user": text = p.useSSHConfigAlias ? (SSHConfig.loadAliases().first(where: { $0.name == p.sshAlias })?.user ?? p.username) : p.username
        case "host": text = p.useSSHConfigAlias ? (p.sshAlias + (SSHConfig.loadAliases().first(where: { $0.name == p.sshAlias })?.hostName.map { " (\($0))" } ?? "")) : p.host
        case "port":
            if p.useSSHConfigAlias {
                let alias = SSHConfig.loadAliases().first(where: { $0.name == p.sshAlias })
                text = alias?.port.map(String.init) ?? "22"
            } else {
                text = String(p.port)
            }
        default: text = p.name
        }

        let cellID = NSUserInterfaceItemIdentifier("cm-\(id)")
        if let cell = tableView.makeView(withIdentifier: cellID, owner: nil) as? NSTableCellView {
            cell.textField?.stringValue = text
            return cell
        }
        let cell = NSTableCellView()
        cell.identifier = cellID
        let tf = NSTextField(labelWithString: text)
        tf.translatesAutoresizingMaskIntoConstraints = false
        tf.lineBreakMode = .byTruncatingTail
        cell.addSubview(tf)
        cell.textField = tf
        NSLayoutConstraint.activate([
            tf.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
            tf.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
            tf.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        updateStatus()
    }
}
