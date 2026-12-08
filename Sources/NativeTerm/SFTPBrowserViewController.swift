import AppKit
import UniformTypeIdentifiers

@MainActor
final class SFTPBrowserViewController: NSViewController {
    // MARK: - UI
    private let profilePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let connectButton = NSButton(title: "Connect", target: nil, action: nil)
    private let disconnectButton = NSButton(title: "Disconnect", target: nil, action: nil)
    private let statusLabel = NSTextField(labelWithString: "Not connected")

    private let localPathField = NSTextField(string: NSHomeDirectory())
    private let remotePathField = NSTextField(string: ".")
    private let localTable = NSTableView()
    private let remoteTable = NSTableView()
    private let localScroll = NSScrollView()
    private let remoteScroll = NSScrollView()
    private let messagesLog = NSTextView()
    private let messagesScroll = NSScrollView()
    private let transferLog = NSTextView()
    private let transferScroll = NSScrollView()

    private let showHiddenLocal = NSButton(checkboxWithTitle: "Show hidden", target: nil, action: nil)
    private let showHiddenRemote = NSButton(checkboxWithTitle: "Show hidden", target: nil, action: nil)

    // MARK: - State
    private var profiles: [SessionProfile] = []
    private var selectedProfile: SessionProfile?
    private var client: SFTPClient?
    private var localItems: [FileItem] = []
    private var remoteItems: [FileItem] = []
    private var localAllItems: [FileItem] = []
    private var remoteAllItems: [FileItem] = []
    private var localPath: URL = URL(fileURLWithPath: NSHomeDirectory())
    private var remotePath: String = "."
    private var remoteHomePath: String = "/"
    private var localSortKey: SortKey = .name
    private var remoteSortKey: SortKey = .name
    private var localSortAsc = true
    private var remoteSortAsc = true
    private var isConnected = false
    private var activeTransferCount = 0
    private var profileManager: ProfileManagerWindowController?

    private enum SortKey { case name, size, date }

    override func loadView() {
        let root = NSView()
        root.wantsLayer = true
        self.view = root
        buildUI(in: root)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        reloadProfiles()
        refreshLocal()
        updateUIState()
    }

    func disconnectOnClose() {
        client?.disconnect()
        client = nil
        isConnected = false
        updateUIState()
    }

    // MARK: - UI build

    private func buildUI(in root: NSView) {
        // Top bar
        let profileLabel = NSTextField(labelWithString: "Profile:")
        profileLabel.font = .systemFont(ofSize: 12)

        profilePopup.translatesAutoresizingMaskIntoConstraints = false
        profilePopup.target = self
        profilePopup.action = #selector(profileChanged(_:))

        connectButton.bezelStyle = .rounded
        connectButton.target = self
        connectButton.action = #selector(connectPressed(_:))
        connectButton.keyEquivalent = "\r"

        disconnectButton.bezelStyle = .rounded
        disconnectButton.target = self
        disconnectButton.action = #selector(disconnectPressed(_:))

        let refreshProfiles = NSButton(title: "Reload Profiles", target: self, action: #selector(reloadProfilesPressed(_:)))
        refreshProfiles.bezelStyle = .rounded

        let manageProfiles = NSButton(title: "Manage…", target: self, action: #selector(manageProfilesPressed(_:)))
        manageProfiles.bezelStyle = .rounded

        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail

        let topRow = NSStackView(views: [profileLabel, profilePopup, connectButton, disconnectButton, refreshProfiles, manageProfiles])
        topRow.orientation = .horizontal
        topRow.spacing = 8
        topRow.alignment = .centerY
        topRow.translatesAutoresizingMaskIntoConstraints = false
        profilePopup.widthAnchor.constraint(greaterThanOrEqualToConstant: 220).isActive = true

        let statusRow = NSStackView(views: [statusLabel])
        statusRow.orientation = .horizontal
        statusRow.alignment = .centerY
        statusRow.translatesAutoresizingMaskIntoConstraints = false

        let topStack = NSStackView(views: [topRow, statusRow])
        topStack.orientation = .vertical
        topStack.spacing = 6
        topStack.alignment = .leading
        topStack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(topStack)

        // Path bars
        localPathField.translatesAutoresizingMaskIntoConstraints = false
        localPathField.target = self
        localPathField.action = #selector(localPathEntered(_:))

        remotePathField.translatesAutoresizingMaskIntoConstraints = false
        remotePathField.target = self
        remotePathField.action = #selector(remotePathEntered(_:))

        let localUp = NSButton(title: "Up", target: self, action: #selector(localUpPressed(_:)))
        localUp.bezelStyle = .rounded
        let localRefresh = NSButton(title: "Refresh", target: self, action: #selector(localRefreshPressed(_:)))
        localRefresh.bezelStyle = .rounded
        let localNewFolder = NSButton(title: "New Folder", target: self, action: #selector(localNewFolderPressed(_:)))
        localNewFolder.bezelStyle = .rounded
        showHiddenLocal.target = self
        showHiddenLocal.action = #selector(localToggleHidden(_:))

        let remoteUp = NSButton(title: "Up", target: self, action: #selector(remoteUpPressed(_:)))
        remoteUp.bezelStyle = .rounded
        let remoteRefresh = NSButton(title: "Refresh", target: self, action: #selector(remoteRefreshPressed(_:)))
        remoteRefresh.bezelStyle = .rounded
        let remoteNewFolder = NSButton(title: "New Folder", target: self, action: #selector(remoteNewFolderPressed(_:)))
        remoteNewFolder.bezelStyle = .rounded
        let remoteDelete = NSButton(title: "Delete", target: self, action: #selector(remoteDeletePressed(_:)))
        remoteDelete.bezelStyle = .rounded
        let remoteRename = NSButton(title: "Rename", target: self, action: #selector(remoteRenamePressed(_:)))
        remoteRename.bezelStyle = .rounded
        let remoteDownload = NSButton(title: "Download", target: self, action: #selector(downloadPressed(_:)))
        remoteDownload.bezelStyle = .rounded
        let localUpload = NSButton(title: "Upload", target: self, action: #selector(uploadPressed(_:)))
        localUpload.bezelStyle = .rounded
        let localDelete = NSButton(title: "Delete", target: self, action: #selector(localDeletePressed(_:)))
        localDelete.bezelStyle = .rounded
        let localRename = NSButton(title: "Rename", target: self, action: #selector(localRenamePressed(_:)))
        localRename.bezelStyle = .rounded

        showHiddenRemote.target = self
        showHiddenRemote.action = #selector(remoteToggleHidden(_:))

        let localTitle = NSTextField(labelWithString: "Local")
        localTitle.font = .boldSystemFont(ofSize: 13)
        let remoteTitle = NSTextField(labelWithString: "Remote")
        remoteTitle.font = .boldSystemFont(ofSize: 13)

        let localControls = NSStackView(views: [localUp, localRefresh, localNewFolder, localRename, localDelete, localUpload, showHiddenLocal])
        localControls.orientation = .horizontal
        localControls.spacing = 6
        localControls.alignment = .centerY
        localControls.translatesAutoresizingMaskIntoConstraints = false

        let remoteControls = NSStackView(views: [remoteUp, remoteRefresh, remoteNewFolder, remoteRename, remoteDelete, remoteDownload, showHiddenRemote])
        remoteControls.orientation = .horizontal
        remoteControls.spacing = 6
        remoteControls.alignment = .centerY
        remoteControls.translatesAutoresizingMaskIntoConstraints = false

        configureTable(localTable, isLocal: true)
        configureTable(remoteTable, isLocal: false)

        localScroll.documentView = localTable
        localScroll.hasVerticalScroller = true
        localScroll.hasHorizontalScroller = true
        localScroll.autohidesScrollers = false
        localScroll.borderType = .bezelBorder
        localScroll.translatesAutoresizingMaskIntoConstraints = false

        remoteScroll.documentView = remoteTable
        remoteScroll.hasVerticalScroller = true
        remoteScroll.hasHorizontalScroller = true
        remoteScroll.autohidesScrollers = false
        remoteScroll.borderType = .bezelBorder
        remoteScroll.translatesAutoresizingMaskIntoConstraints = false

        let localPane = NSStackView(views: [localTitle, localPathField, localControls, localScroll])
        localPane.orientation = .vertical
        localPane.spacing = 6
        localPane.alignment = .leading
        localPane.distribution = .fill
        localPane.translatesAutoresizingMaskIntoConstraints = false
        localPathField.widthAnchor.constraint(equalTo: localPane.widthAnchor).isActive = true
        localScroll.widthAnchor.constraint(equalTo: localPane.widthAnchor).isActive = true
        localScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 220).isActive = true

        let remotePane = NSStackView(views: [remoteTitle, remotePathField, remoteControls, remoteScroll])
        remotePane.orientation = .vertical
        remotePane.spacing = 6
        remotePane.alignment = .leading
        remotePane.distribution = .fill
        remotePane.translatesAutoresizingMaskIntoConstraints = false
        remotePathField.widthAnchor.constraint(equalTo: remotePane.widthAnchor).isActive = true
        remoteScroll.widthAnchor.constraint(equalTo: remotePane.widthAnchor).isActive = true
        remoteScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 220).isActive = true

        let split = NSSplitView()
        split.isVertical = true
        split.dividerStyle = .thin
        split.translatesAutoresizingMaskIntoConstraints = false
        split.addArrangedSubview(localPane)
        split.addArrangedSubview(remotePane)
        root.addSubview(split)

        // Messages / Transfers logs (each ~4 lines by default, vertically resizable)
        let messagesLabel = NSTextField(labelWithString: "Messages")
        messagesLabel.font = .boldSystemFont(ofSize: 12)
        messagesLabel.translatesAutoresizingMaskIntoConstraints = false

        messagesLog.isEditable = false
        messagesLog.isSelectable = true
        messagesLog.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        messagesLog.string = ""
        messagesLog.textContainerInset = NSSize(width: 4, height: 4)
        messagesScroll.documentView = messagesLog
        messagesScroll.hasVerticalScroller = true
        messagesScroll.borderType = .bezelBorder
        messagesScroll.translatesAutoresizingMaskIntoConstraints = false

        let transfersLabel = NSTextField(labelWithString: "Transfers")
        transfersLabel.font = .boldSystemFont(ofSize: 12)
        transfersLabel.translatesAutoresizingMaskIntoConstraints = false

        transferLog.isEditable = false
        transferLog.isSelectable = true
        transferLog.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        transferLog.string = ""
        transferLog.textContainerInset = NSSize(width: 4, height: 4)
        transferScroll.documentView = transferLog
        transferScroll.hasVerticalScroller = true
        transferScroll.borderType = .bezelBorder
        transferScroll.translatesAutoresizingMaskIntoConstraints = false

        let messagesPane = NSStackView(views: [messagesLabel, messagesScroll])
        messagesPane.orientation = .vertical
        messagesPane.spacing = 4
        messagesPane.alignment = .leading
        messagesPane.translatesAutoresizingMaskIntoConstraints = false
        messagesScroll.widthAnchor.constraint(equalTo: messagesPane.widthAnchor).isActive = true

        let transfersPane = NSStackView(views: [transfersLabel, transferScroll])
        transfersPane.orientation = .vertical
        transfersPane.spacing = 4
        transfersPane.alignment = .leading
        transfersPane.translatesAutoresizingMaskIntoConstraints = false
        transferScroll.widthAnchor.constraint(equalTo: transfersPane.widthAnchor).isActive = true

        let logsSplit = NSSplitView()
        logsSplit.isVertical = false
        logsSplit.dividerStyle = .thin
        logsSplit.translatesAutoresizingMaskIntoConstraints = false
        logsSplit.addArrangedSubview(messagesPane)
        logsSplit.addArrangedSubview(transfersPane)

        root.addSubview(logsSplit)

        // ~4 lines of monospaced 11pt text + small padding.
        let fourLinesHeight: CGFloat = 72

        NSLayoutConstraint.activate([
            topStack.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            topStack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            topStack.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -12),

            split.topAnchor.constraint(equalTo: topStack.bottomAnchor, constant: 10),
            split.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            split.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            split.bottomAnchor.constraint(equalTo: logsSplit.topAnchor, constant: -8),

            logsSplit.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            logsSplit.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            logsSplit.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12),
            logsSplit.heightAnchor.constraint(equalToConstant: fourLinesHeight * 2 + 44),

            messagesScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: fourLinesHeight),
            transferScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: fourLinesHeight),
        ])

        // Drag and drop
        localTable.registerForDraggedTypes([.fileURL])
        remoteTable.registerForDraggedTypes([.fileURL])
        localTable.setDraggingSourceOperationMask(.copy, forLocal: false)
        remoteTable.setDraggingSourceOperationMask(.copy, forLocal: false)
    }

    private func configureTable(_ table: NSTableView, isLocal: Bool) {
        table.delegate = self
        table.dataSource = self
        table.usesAlternatingRowBackgroundColors = true
        table.allowsMultipleSelection = true
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.doubleAction = #selector(tableDoubleClicked(_:))
        table.target = self
        table.tag = isLocal ? 1 : 2

        let name = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        name.title = "Name"
        name.width = 260
        name.sortDescriptorPrototype = NSSortDescriptor(key: "name", ascending: true)
        table.addTableColumn(name)

        let type = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("type"))
        type.title = "Type"
        type.width = 90
        table.addTableColumn(type)

        let size = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("size"))
        size.title = "Size"
        size.width = 90
        size.sortDescriptorPrototype = NSSortDescriptor(key: "size", ascending: true)
        table.addTableColumn(size)

        let modified = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("modified"))
        modified.title = "Modified"
        modified.width = 150
        modified.sortDescriptorPrototype = NSSortDescriptor(key: "date", ascending: true)
        table.addTableColumn(modified)

        let perms = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("perms"))
        perms.title = "Permissions"
        perms.width = 100
        table.addTableColumn(perms)
    }

    // MARK: - Profiles

    func selectProfile(_ profile: SessionProfile) {
        reloadProfiles()
        if let idx = profiles.firstIndex(where: { $0.fileName == profile.fileName }) {
            profilePopup.selectItem(at: idx)
            selectedProfile = profiles[idx]
            updateUIState()
        }
    }

    func selectAndConnect(profile: SessionProfile) {
        selectProfile(profile)
        guard let selected = selectedProfile else { return }
        if isConnected {
            // Already connected to the requested profile.
            if client != nil, selected.fileName == profile.fileName {
                status("Connected to \(selected.name)")
                return
            }
            disconnectPressed(self)
            selectProfile(profile)
        }
        guard let target = selectedProfile else { return }
        Task { await connect(profile: target) }
    }

    private func reloadProfiles() {
        profiles = SessionStore.shared.loadProfiles()
        profilePopup.removeAllItems()
        if profiles.isEmpty {
            profilePopup.addItem(withTitle: "No profiles (Manage…)")
            selectedProfile = nil
        } else {
            for p in profiles {
                profilePopup.addItem(withTitle: p.name)
            }
            if let selectedProfile, let idx = profiles.firstIndex(where: { $0.fileName == selectedProfile.fileName }) {
                profilePopup.selectItem(at: idx)
                self.selectedProfile = profiles[idx]
            } else {
                profilePopup.selectItem(at: 0)
                selectedProfile = profiles[0]
            }
        }
        updateUIState()
    }

    @objc private func reloadProfilesPressed(_ sender: Any?) {
        reloadProfiles()
    }

    @objc private func profileChanged(_ sender: Any?) {
        let idx = profilePopup.indexOfSelectedItem
        guard idx >= 0, idx < profiles.count else { selectedProfile = nil; return }
        selectedProfile = profiles[idx]
        updateUIState()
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
        self.profileManager = manager
        manager.showWindow(nil)
        manager.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: - Connection

    @objc private func connectPressed(_ sender: Any?) {
        guard let profile = selectedProfile else {
            showAlert("No profile selected", "Create or select a profile in Manage…")
            return
        }
        if isConnected { return }

        Task {
            await connect(profile: profile)
        }
    }

    private func connect(profile: SessionProfile) async {
        clearMessages()
        status("Connecting to \(profile.name)…")
        log("Connecting to \(profile.name)…")

        var password: String? = nil
        if profile.authMethod == .password || profile.authMethod == .sshpass {
            if profile.passwordStorage == .keychain {
                password = KeychainHelper.loadPassword(service: "nativeterm-sftp", account: profile.fileName)
            }
            if password == nil || password?.isEmpty == true {
                password = promptForPassword(profile: profile)
            }
            if (password == nil || password?.isEmpty == true) {
                status("Password required.")
                return
            }
            if profile.passwordStorage == .keychain, let password {
                KeychainHelper.savePassword(service: "nativeterm-sftp", account: profile.fileName, password: password)
            }
        }

        let info = SFTPConnectionInfo(profile: profile, password: password)
        let newClient = SFTPClient(info: info)
        self.client = newClient
        self.connectButton.isEnabled = false

        do {
            try await newClient.connect()
            self.isConnected = true
            self.client = newClient
            status("Connected to \(profile.name)")
            log("Connected to \(profile.name)")

            // Resolve actual remote home/working directory (SFTP does not expand ~).
            let resolvedPwd: String
            do {
                resolvedPwd = try await newClient.remoteWorkingDirectory()
                log("Remote working directory: \(resolvedPwd)")
            } catch {
                resolvedPwd = "."
                log("Could not resolve remote working directory (pwd): \(error.localizedDescription). Falling back to '.'")
            }
            if resolvedPwd.hasPrefix("/") {
                self.remoteHomePath = resolvedPwd
            }

            let initial = profile.initialDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
            if initial.isEmpty || initial == "~" || initial == "." {
                self.remotePath = resolvedPwd
            } else if initial == "~/" {
                self.remotePath = resolvedPwd
            } else if initial.hasPrefix("~/") {
                let suffix = String(initial.dropFirst(2))
                self.remotePath = resolvedPwd.hasSuffix("/") ? (resolvedPwd + suffix) : (resolvedPwd + "/" + suffix)
            } else if initial.hasPrefix("/") {
                self.remotePath = initial
            } else {
                // Relative path: resolve against remote working directory.
                self.remotePath = resolvedPwd.hasSuffix("/") ? (resolvedPwd + initial) : (resolvedPwd + "/" + initial)
            }
            self.remotePathField.stringValue = self.remotePath
            await refreshRemote()
        } catch {
            self.isConnected = false
            self.client = nil
            status("Connection failed: \(error.localizedDescription)")
            log("Connection failed: \(error.localizedDescription)")
            showAlert("Connection failed", error.localizedDescription)
        }
        updateUIState()
    }

    @objc private func disconnectPressed(_ sender: Any?) {
        client?.disconnect()
        client = nil
        isConnected = false
        remoteItems = []
        remoteAllItems = []
        remoteTable.reloadData()
        status("Disconnected")
        log("Disconnected")
        updateUIState()
    }

    // MARK: - Local browser

    private func refreshLocal() {
        localPathField.stringValue = localPath.path
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey, .isSymbolicLinkKey, .isHiddenKey]
        guard let urls = try? fm.contentsOfDirectory(at: localPath, includingPropertiesForKeys: keys, options: []) else {
            localAllItems = []
            localItems = []
            localTable.reloadData()
            status("Cannot read local directory: \(localPath.path)")
            return
        }
        localAllItems = urls.map { url in
            let rv = try? url.resourceValues(forKeys: Set(keys))
            let isDir = rv?.isDirectory ?? false
            let isSymlink = rv?.isSymbolicLink ?? false
            return FileItem(
                name: url.lastPathComponent,
                path: url.path,
                isDirectory: isDir,
                size: Int64(rv?.fileSize ?? 0),
                modified: rv?.contentModificationDate,
                permissions: nil,
                isSymlink: isSymlink
            )
        }
        applyLocalFilterSort()
    }

    private func applyLocalFilterSort() {
        let showHidden = showHiddenLocal.state == .on
        localItems = localAllItems.filter { showHidden || !$0.name.hasPrefix(".") }
        sortItems(&localItems, key: localSortKey, asc: localSortAsc)
        localTable.reloadData()
    }

    @objc private func localPathEntered(_ sender: Any?) {
        let p = NSString(string: localPathField.stringValue).expandingTildeInPath
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: p, isDirectory: &isDir), isDir.boolValue {
            localPath = URL(fileURLWithPath: p)
            refreshLocal()
        } else {
            showAlert("Invalid path", "Local path does not exist: \(p)")
        }
    }

    @objc private func localUpPressed(_ sender: Any?) {
        localPath = localPath.deletingLastPathComponent()
        refreshLocal()
    }

    @objc private func localRefreshPressed(_ sender: Any?) { refreshLocal() }

    @objc private func localToggleHidden(_ sender: Any?) { applyLocalFilterSort() }

    @objc private func localNewFolderPressed(_ sender: Any?) {
        guard let name = promptText(title: "New Folder", message: "Folder name:", defaultValue: "New Folder") else { return }
        let url = localPath.appendingPathComponent(name)
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            refreshLocal()
        } catch {
            showAlert("Create folder failed", error.localizedDescription)
        }
    }

    @objc private func localDeletePressed(_ sender: Any?) {
        let items = selectedLocalItems()
        guard !items.isEmpty else { return }
        if !confirm("Delete \(items.count) local item(s)?", "This cannot be undone.") { return }
        for item in items {
            do { try FileManager.default.removeItem(atPath: item.path) }
            catch { showAlert("Delete failed", "\(item.name): \(error.localizedDescription)") }
        }
        refreshLocal()
    }

    @objc private func localRenamePressed(_ sender: Any?) {
        guard let item = selectedLocalItems().first else { return }
        guard let newName = promptText(title: "Rename", message: "New name:", defaultValue: item.name) else { return }
        let dest = (item.path as NSString).deletingLastPathComponent + "/" + newName
        do {
            try FileManager.default.moveItem(atPath: item.path, toPath: dest)
            refreshLocal()
        } catch {
            showAlert("Rename failed", error.localizedDescription)
        }
    }

    // MARK: - Remote browser

    private func refreshRemote() async {
        guard let client, isConnected else { return }
        remotePathField.stringValue = remotePath
        status("Listing \(remotePath)…")
        do {
            let items = try await client.listDirectory(path: remotePath)
            let diag = client.lastListingDiagnostics
            log("SFTP ls exit=\(diag?.exitCode ?? -1) rawBytes=\(diag?.rawStdout.utf8.count ?? 0) parsed=\(items.count) rejected=\(diag?.rejected.count ?? 0)")
            if let rejected = diag?.rejected, !rejected.isEmpty {
                for r in rejected.prefix(20) {
                    log("REJECTED: \(r.line)  [\(r.reason)]")
                }
            }
            remoteAllItems = items
            applyRemoteFilterSort()
            NSLog("[SFTP][UI] remoteAllItems=%d remoteItems(filtered)=%d tableRows=%d",
                  remoteAllItems.count, remoteItems.count, remoteTable.numberOfRows)
            log("UI received \(items.count) items (filtered shown: \(remoteItems.count))")
            status("Connected — \(remotePath) (\(remoteItems.count) items)")
        } catch {
            status("List failed: \(error.localizedDescription)")
            log("List failed: \(error.localizedDescription)")
            if let diag = client.lastListingDiagnostics {
                log("SFTP ls exit=\(diag.exitCode) rawBytes=\(diag.rawStdout.utf8.count) parsed=\(diag.parsedCount) rejected=\(diag.rejected.count)")
            }
            showAlert("Remote list failed", error.localizedDescription)
        }
    }

    private func applyRemoteFilterSort() {
        let showHidden = showHiddenRemote.state == .on
        remoteItems = remoteAllItems.filter { item in
            if item.name == "." || item.name == ".." { return false }
            return showHidden || !item.name.hasPrefix(".")
        }
        sortItems(&remoteItems, key: remoteSortKey, asc: remoteSortAsc)
        remoteTable.reloadData()
    }

    @objc private func remotePathEntered(_ sender: Any?) {
        var entered = remotePathField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if entered == "~" || entered == "~/" {
            entered = remoteHomePath
        } else if entered.hasPrefix("~/") {
            let suffix = String(entered.dropFirst(2))
            entered = remoteHomePath.hasSuffix("/") ? (remoteHomePath + suffix) : (remoteHomePath + "/" + suffix)
        }
        remotePath = normalizeRemotePathString(entered)
        remotePathField.stringValue = remotePath
        Task { await refreshRemote() }
    }

    @objc private func remoteUpPressed(_ sender: Any?) {
        let current = normalizeRemotePathString(remotePath)
        if current == "/" { return }
        let p = current as NSString
        let parent = p.deletingLastPathComponent
        remotePath = normalizeRemotePathString(parent.isEmpty ? "/" : parent)
        remotePathField.stringValue = remotePath
        Task { await refreshRemote() }
    }

    @objc private func remoteRefreshPressed(_ sender: Any?) { Task { await refreshRemote() } }
    @objc private func remoteToggleHidden(_ sender: Any?) { applyRemoteFilterSort() }

    @objc private func remoteNewFolderPressed(_ sender: Any?) {
        guard isConnected, let client else { showAlert("Not connected", "Connect first."); return }
        guard let name = promptText(title: "New Remote Folder", message: "Folder name:", defaultValue: "New Folder") else { return }
        let path = joinRemote(remotePath, name)
        Task {
            do {
                try await client.makeDirectory(path: path)
                log("Created remote folder: \(path)")
                await refreshRemote()
            } catch {
                showAlert("Create folder failed", error.localizedDescription)
            }
        }
    }

    @objc private func remoteDeletePressed(_ sender: Any?) {
        guard isConnected, let client else { return }
        let items = selectedRemoteItems()
        guard !items.isEmpty else { return }
        if !confirm("Delete \(items.count) remote item(s)?", "This cannot be undone.") { return }
        let protected = [remoteHomePath, "/"].filter { $0.hasPrefix("/") }
        status("Deleting \(items.count) item(s)...")
        log("Delete requested: \(items.map { $0.path }.joined(separator: ", "))")
        Task {
            var hadError = false
            for item in items {
                do {
                    let normalized = normalizeRemotePathString(item.path)
                    let normalizedHome = normalizeRemotePathString(remoteHomePath)
                    if normalized == "/" || (!normalizedHome.isEmpty && normalizedHome != "." && normalized == normalizedHome) {
                        throw NSError(domain: "SFTP", code: 1, userInfo: [NSLocalizedDescriptionKey: "Refusing to delete protected remote path: \(normalized)"])
                    }
                    if item.isDirectory {
                        // Do not follow symlinked directories; delete the link itself.
                        if item.isSymlink {
                            log("[SFTP][DELETE] Deleting symlink: \(item.path)")
                            try await client.removeFile(path: item.path)
                            log("[SFTP][DELETE] Deleted symlink: \(item.path)")
                        } else {
                            try await client.removeDirectory(path: item.path, protectedPaths: protected) { [weak self] message in
                                Task { @MainActor in
                                    self?.log(message)
                                    self?.status(message)
                                }
                            }
                        }
                    } else {
                        log("[SFTP][DELETE] Deleting file: \(item.path)")
                        try await client.removeFile(path: item.path)
                        log("[SFTP][DELETE] Deleted file: \(item.path)")
                    }
                } catch {
                    hadError = true
                    let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                    log("Delete failed: \(item.path): \(message)")
                    status("Delete failed")
                    showAlert("Delete failed", "\(item.name): \(message)")
                }
            }
            await refreshRemote()
            if !hadError {
                status("Deleted \(items.count) item(s)")
            }
        }
    }

    @objc private func remoteRenamePressed(_ sender: Any?) {
        guard isConnected, let client else { return }
        guard let item = selectedRemoteItems().first else { return }
        guard let newName = promptText(title: "Rename Remote Item", message: "New name:", defaultValue: item.name) else { return }
        let dest = joinRemote((item.path as NSString).deletingLastPathComponent, newName)
        Task {
            do {
                try await client.rename(from: item.path, to: dest)
                log("Renamed \(item.path) -> \(dest)")
                await refreshRemote()
            } catch {
                showAlert("Rename failed", error.localizedDescription)
            }
        }
    }

    // MARK: - Transfers

    @objc private func uploadPressed(_ sender: Any?) {
        guard isConnected, let client else { showAlert("Not connected", "Connect first."); return }
        let items = selectedLocalItems()
        guard !items.isEmpty else { return }
        Task {
            for item in items {
                let remoteDest = joinRemote(remotePath, item.name)
                if fileExistsRemote(remoteDest) {
                    if !confirm("Overwrite remote file?", "\(remoteDest) already exists. Overwrite?") { continue }
                }
                await performUpload(local: item, remotePath: remoteDest, client: client)
            }
            await refreshRemote()
        }
    }

    @objc private func downloadPressed(_ sender: Any?) {
        guard isConnected, let client else { showAlert("Not connected", "Connect first."); return }
        let items = selectedRemoteItems()
        guard !items.isEmpty else { return }
        Task {
            for item in items {
                let localDest = localPath.appendingPathComponent(item.name).path
                if FileManager.default.fileExists(atPath: localDest) {
                    if !confirm("Overwrite local file?", "\(localDest) already exists. Overwrite?") { continue }
                }
                await performDownload(remote: item, localPath: localDest, client: client)
            }
            refreshLocal()
        }
    }

    private func performUpload(local item: FileItem, remotePath: String, client: SFTPClient) async {
        activeTransferCount += 1
        updateUIState()
        status("Uploading \(item.name)…")
        logTransfer("Uploading \(item.name) -> \(remotePath)")
        do {
            try await client.upload(localPath: item.path, remotePath: remotePath, isDirectory: item.isDirectory) { [weak self] text in
                Task { @MainActor in self?.logTransferChunk(text) }
            }
            logTransfer("Upload complete: \(item.name)")
            status("Upload complete: \(item.name)")
        } catch {
            logTransfer("Upload failed: \(item.name): \(error.localizedDescription)")
            showAlert("Upload failed", "\(item.name): \(error.localizedDescription)")
        }
        activeTransferCount -= 1
        updateUIState()
    }

    private func performDownload(remote item: FileItem, localPath: String, client: SFTPClient) async {
        activeTransferCount += 1
        updateUIState()
        status("Downloading \(item.name)…")
        logTransfer("Downloading \(item.name) -> \(localPath)")
        do {
            try await client.download(remotePath: item.path, localPath: localPath, isDirectory: item.isDirectory) { [weak self] text in
                Task { @MainActor in self?.logTransferChunk(text) }
            }
            logTransfer("Download complete: \(item.name)")
            status("Download complete: \(item.name)")
        } catch {
            logTransfer("Download failed: \(item.name): \(error.localizedDescription)")
            showAlert("Download failed", "\(item.name): \(error.localizedDescription)")
        }
        activeTransferCount -= 1
        updateUIState()
    }

    private func fileExistsRemote(_ path: String) -> Bool {
        // Best-effort: check cached listing
        let name = (path as NSString).lastPathComponent
        return remoteAllItems.contains(where: { $0.name == name })
    }

    // MARK: - Table actions

    @objc private func tableDoubleClicked(_ sender: Any?) {
        guard let table = sender as? NSTableView else { return }
        let row = table.clickedRow
        guard row >= 0 else { return }
        if table.tag == 1 {
            guard row < localItems.count else { return }
            let item = localItems[row]
            if item.isDirectory {
                localPath = URL(fileURLWithPath: item.path)
                refreshLocal()
            }
        } else {
            guard row < remoteItems.count else { return }
            let item = remoteItems[row]
            if item.isDirectory {
                remotePath = normalizeRemotePathString(item.path)
                remotePathField.stringValue = remotePath
                Task { await refreshRemote() }
            }
        }
    }

    private func selectedLocalItems() -> [FileItem] {
        localTable.selectedRowIndexes.compactMap { $0 < localItems.count ? localItems[$0] : nil }
    }

    private func selectedRemoteItems() -> [FileItem] {
        remoteTable.selectedRowIndexes.compactMap { $0 < remoteItems.count ? remoteItems[$0] : nil }
    }

    // MARK: - Helpers

    private func sortItems(_ items: inout [FileItem], key: SortKey, asc: Bool) {
        items.sort { a, b in
            if a.isDirectory != b.isDirectory { return a.isDirectory && !b.isDirectory }
            let result: ComparisonResult
            switch key {
            case .name:
                result = a.name.localizedCaseInsensitiveCompare(b.name)
            case .size:
                result = a.size == b.size ? .orderedSame : (a.size < b.size ? .orderedAscending : .orderedDescending)
            case .date:
                let da = a.modified ?? .distantPast
                let db = b.modified ?? .distantPast
                result = da == db ? .orderedSame : (da < db ? .orderedAscending : .orderedDescending)
            }
            return asc ? (result == .orderedAscending) : (result == .orderedDescending)
        }
    }

    private func normalizeRemotePathString(_ path: String) -> String {
        guard !path.isEmpty else { return "." }
        let isAbsolute = path.hasPrefix("/")
        let parts = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        var cleaned: [String] = []
        for p in parts {
            if p == "." { continue }
            if p == ".." {
                if !cleaned.isEmpty && cleaned.last != ".." { cleaned.removeLast() }
                continue
            }
            cleaned.append(p)
        }
        let joined = cleaned.joined(separator: "/")
        if isAbsolute { return "/" + joined }
        return joined.isEmpty ? "." : joined
    }

    private func joinRemote(_ base: String, _ name: String) -> String {
        if name.hasPrefix("/") { return normalizeRemotePathString(name) }
        if base == "." || base.isEmpty { return normalizeRemotePathString(name) }
        let baseClean = base.hasSuffix("/") ? String(base.dropLast()) : base
        return normalizeRemotePathString(baseClean + "/" + name)
    }

    private func status(_ text: String) {
        statusLabel.stringValue = text
    }

    private func log(_ text: String) {
        appendLog(text, to: messagesLog)
    }

    private func logTransfer(_ text: String) {
        appendLog(text, to: transferLog)
    }

    private func appendLog(_ text: String, to view: NSTextView) {
        let ts = ISO8601DateFormatter().string(from: Date())
        let line = "[\(ts)] \(text)\n"
        view.string += line
        view.scrollToEndOfDocument(nil)
    }

    private func clearMessages() {
        messagesLog.string = ""
    }

    private func logTransferChunk(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        // avoid spamming UI with too much
        guard trimmed.count < 500 else { return }
        logTransfer(trimmed)
    }

    private func updateUIState() {
        connectButton.isEnabled = !isConnected && selectedProfile != nil
        disconnectButton.isEnabled = isConnected
        remotePathField.isEnabled = isConnected
    }

    private func showAlert(_ title: String, _ message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    private func confirm(_ title: String, _ message: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func promptText(title: String, message: String, defaultValue: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(string: defaultValue)
        field.frame = NSRect(x: 0, y: 0, width: 320, height: 24)
        alert.accessoryView = field
        let resp = alert.runModal()
        guard resp == .alertFirstButtonReturn else { return nil }
        let value = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    private func promptForPassword(profile: SessionProfile) -> String? {
        let alert = NSAlert()
        alert.messageText = "Password required"
        alert.informativeText = "Enter password for \(profile.username)@\(profile.host.isEmpty ? profile.sshAlias : profile.host)"
        alert.addButton(withTitle: "Connect")
        alert.addButton(withTitle: "Cancel")
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        alert.accessoryView = field
        let resp = alert.runModal()
        guard resp == .alertFirstButtonReturn else { return nil }
        let value = field.stringValue
        return value.isEmpty ? nil : value
    }
}

// MARK: - TableView

extension SFTPBrowserViewController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int {
        tableView.tag == 1 ? localItems.count : remoteItems.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let items = tableView.tag == 1 ? localItems : remoteItems
        guard row < items.count else { return nil }
        let item = items[row]
        let id = tableColumn?.identifier ?? NSUserInterfaceItemIdentifier("name")
        let text: String
        switch id.rawValue {
        case "name": text = item.name
        case "type": text = item.displayType
        case "size": text = item.isDirectory ? "—" : ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file)
        case "modified":
            if let d = item.modified {
                let df = DateFormatter()
                df.dateStyle = .medium
                df.timeStyle = .short
                text = df.string(from: d)
            } else { text = "—" }
        case "perms": text = item.permissions ?? "—"
        default: text = item.name
        }

        let cellID = NSUserInterfaceItemIdentifier("Cell-\(id.rawValue)")
        if let cell = tableView.makeView(withIdentifier: cellID, owner: nil) as? NSTableCellView {
            cell.textField?.stringValue = text
            if id.rawValue == "name" {
                cell.imageView?.image = NSWorkspace.shared.icon(for: item.isDirectory ? UTType.folder : UTType.data)
            }
            return cell
        }

        let cell = NSTableCellView()
        cell.identifier = cellID
        let tf = NSTextField(labelWithString: text)
        tf.translatesAutoresizingMaskIntoConstraints = false
        tf.lineBreakMode = .byTruncatingTail
        cell.addSubview(tf)
        cell.textField = tf

        if id.rawValue == "name" {
            let img = NSImageView()
            img.translatesAutoresizingMaskIntoConstraints = false
            img.image = NSWorkspace.shared.icon(for: item.isDirectory ? UTType.folder : UTType.data)
            img.symbolConfiguration = nil
            cell.addSubview(img)
            cell.imageView = img
            NSLayoutConstraint.activate([
                img.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                img.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                img.widthAnchor.constraint(equalToConstant: 16),
                img.heightAnchor.constraint(equalToConstant: 16),
                tf.leadingAnchor.constraint(equalTo: img.trailingAnchor, constant: 4),
                tf.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
                tf.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
        } else {
            NSLayoutConstraint.activate([
                tf.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                tf.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
                tf.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
        }
        return cell
    }
}

extension SFTPBrowserViewController {
    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        if tableView.tag == 1 {
            guard row < localItems.count else { return nil }
            return URL(fileURLWithPath: localItems[row].path) as NSURL
        }
        // Remote: provide a string payload; actual download happens on drop into local pane.
        guard row < remoteItems.count else { return nil }
        let pb = NSPasteboardItem()
        pb.setString(remoteItems[row].path, forType: NSPasteboard.PasteboardType("dev.nativeterm.remote-path"))
        return pb
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int, proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
        if tableView.tag == 2 {
            // dropping onto remote: accept local file URLs
            if info.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) {
                tableView.setDropRow(-1, dropOperation: .on)
                return .copy
            }
        } else {
            // dropping onto local: accept remote-path items
            if info.draggingPasteboard.types?.contains(NSPasteboard.PasteboardType("dev.nativeterm.remote-path")) == true {
                tableView.setDropRow(-1, dropOperation: .on)
                return .copy
            }
        }
        return []
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        if tableView.tag == 2 {
            // Upload local files
            guard isConnected, let client else { return false }
            guard let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] else { return false }
            Task {
                for url in urls {
                    let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                    let remoteDest = joinRemote(remotePath, url.lastPathComponent)
                    if fileExistsRemote(remoteDest) {
                        if !confirm("Overwrite remote file?", "\(remoteDest) already exists. Overwrite?") { continue }
                    }
                    let item = FileItem(name: url.lastPathComponent, path: url.path, isDirectory: isDir, size: 0, modified: nil, permissions: nil, isSymlink: false)
                    await performUpload(local: item, remotePath: remoteDest, client: client)
                }
                await refreshRemote()
            }
            return true
        } else {
            // Download remote files dropped onto local
            guard isConnected, let client else { return false }
            let pb = info.draggingPasteboard
            guard let paths = pb.pasteboardItems?.compactMap({ $0.string(forType: NSPasteboard.PasteboardType("dev.nativeterm.remote-path")) }), !paths.isEmpty else { return false }
            Task {
                for path in paths {
                    // find item
                    let name = (path as NSString).lastPathComponent
                    let item = remoteAllItems.first(where: { $0.path == path }) ?? FileItem(name: name, path: path, isDirectory: false, size: 0, modified: nil, permissions: nil, isSymlink: false)
                    let localDest = localPath.appendingPathComponent(name).path
                    if FileManager.default.fileExists(atPath: localDest) {
                        if !confirm("Overwrite local file?", "\(localDest) already exists. Overwrite?") { continue }
                    }
                    await performDownload(remote: item, localPath: localDest, client: client)
                }
                refreshLocal()
            }
            return true
        }
    }
}

extension SFTPBrowserViewController {
    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard let desc = tableView.sortDescriptors.first else { return }
        let asc = desc.ascending
        let key: SortKey
        switch desc.key {
        case "size": key = .size
        case "date": key = .date
        default: key = .name
        }
        if tableView.tag == 1 {
            localSortKey = key; localSortAsc = asc; applyLocalFilterSort()
        } else {
            remoteSortKey = key; remoteSortAsc = asc; applyRemoteFilterSort()
        }
    }
}
