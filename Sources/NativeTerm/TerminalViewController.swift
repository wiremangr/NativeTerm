import AppKit
import SwiftTerm

private extension NSEvent {
    func withModifierFlags(_ flags: NSEvent.ModifierFlags) -> NSEvent? {
        guard let cg = self.cgEvent?.copy() else { return nil }
        var cgFlags: CGEventFlags = []
        if flags.contains(.shift) { cgFlags.insert(.maskShift) }
        if flags.contains(.command) { cgFlags.insert(.maskCommand) }
        if flags.contains(.option) { cgFlags.insert(.maskAlternate) }
        if flags.contains(.control) { cgFlags.insert(.maskControl) }
        if flags.contains(.capsLock) { cgFlags.insert(.maskAlphaShift) }
        cg.flags = cgFlags
        return NSEvent(cgEvent: cg)
    }
}

/// LocalProcessTerminalView subclass that supports Cmd+Shift columnar selection.
@MainActor
final class NativeTerminalView: LocalProcessTerminalView {
    private var forcingBlockSelection = false

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command) && event.modifierFlags.contains(.shift) {
            forcingBlockSelection = true
            let modifiedFlags = event.modifierFlags.union(.option).subtracting(.command).subtracting(.shift)
            if let modified = event.withModifierFlags(modifiedFlags) {
                super.mouseDown(with: modified)
                return
            }
        }
        forcingBlockSelection = false
        super.mouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        if forcingBlockSelection {
            let modifiedFlags = event.modifierFlags.union(.option).subtracting(.command).subtracting(.shift)
            if let modified = event.withModifierFlags(modifiedFlags) {
                super.mouseDragged(with: modified)
                return
            }
        }
        super.mouseDragged(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        if forcingBlockSelection {
            let modifiedFlags = event.modifierFlags.union(.option).subtracting(.command).subtracting(.shift)
            forcingBlockSelection = false
            if let modified = event.withModifierFlags(modifiedFlags) {
                super.mouseUp(with: modified)
                return
            }
        }
        super.mouseUp(with: event)
    }
}

struct TerminalLaunchConfig {
    let executable: String
    let args: [String]
    let environment: [String]?
    let title: String
    let fixedTitle: Bool
    let antiIdleEnabled: Bool
    let antiIdleIntervalSeconds: Int
    let antiIdleString: String
    let originProfile: SessionProfile?

    static func ssh(profile: SessionProfile) -> TerminalLaunchConfig {
        if profile.useCustomCommand {
            let cmd = profile.customCommand.trimmingCharacters(in: .whitespacesAndNewlines)
            return TerminalLaunchConfig(
                executable: "/bin/sh",
                args: ["-lc", cmd],
                environment: nil,
                title: profile.name,
                fixedTitle: true,
                antiIdleEnabled: profile.antiIdleEnabled,
                antiIdleIntervalSeconds: max(1, profile.antiIdleIntervalSeconds),
                antiIdleString: profile.antiIdleString.isEmpty ? " " : profile.antiIdleString,
                originProfile: profile
            )
        }

        var args: [String] = []

        if profile.compression { args.append("-C") }
        if profile.keepAlive {
            args += ["-o", "ServerAliveInterval=30"]
            args += ["-o", "ServerAliveCountMax=3"]
        }

        switch profile.authMethod {
        case .agent:
            args += ["-o", "PreferredAuthentications=publickey"]
        case .privateKey:
            let key = NSString(string: profile.identityFile).expandingTildeInPath
            args += ["-i", key]
            args += ["-o", "IdentitiesOnly=yes"]
            args += ["-o", "PreferredAuthentications=publickey"]
            args += ["-o", "IdentityAgent=none"]
        case .password:
            args += ["-o", "PreferredAuthentications=password,keyboard-interactive"]
            args += ["-o", "PubkeyAuthentication=no"]
        case .sshpass:
            // For interactive terminal sessions use normal ssh password prompt.
            args += ["-o", "PreferredAuthentications=password,keyboard-interactive"]
            args += ["-o", "PubkeyAuthentication=no"]
        }

        if profile.useSSHConfigAlias {
            args.append(profile.sshAlias)
        } else {
            args += ["-p", String(profile.port)]
            let user = profile.username.trimmingCharacters(in: .whitespacesAndNewlines)
            let host = profile.host.trimmingCharacters(in: .whitespacesAndNewlines)
            args.append("\(user)@\(host)")
        }

        return TerminalLaunchConfig(
            executable: "/usr/bin/ssh",
            args: args,
            environment: nil,
            title: profile.name,
            fixedTitle: true,
            antiIdleEnabled: profile.antiIdleEnabled,
            antiIdleIntervalSeconds: max(1, profile.antiIdleIntervalSeconds),
            antiIdleString: profile.antiIdleString.isEmpty ? " " : profile.antiIdleString,
            originProfile: profile
        )
    }
}

@MainActor
final class TerminalViewController: NSViewController, LocalProcessTerminalViewDelegate, NSTextFieldDelegate, NSMenuItemValidation {
    private let terminalView: NativeTerminalView
    private var processStarted = false
    private var processRunning = false
    private let launchConfig: TerminalLaunchConfig?
    nonisolated(unsafe) private var antiIdleTimer: DispatchSourceTimer?
    private var hasUnreadOutput = false
    private var suppressUnreadUntil: Date?
    private var lastKnownTitle: String = "Terminal"

    // Find bar
    private let findBar = NSView()
    private let findField = NSTextField()
    private let findCountLabel = NSTextField(labelWithString: "")
    private var findBarHeightConstraint: NSLayoutConstraint?
    private var findVisible = false

    init(launchConfig: TerminalLaunchConfig? = nil) {
        let options = TerminalOptions(cursorStyle: .steadyUnderline, scrollback: Preferences.shared.scrollbackLines)
        self.terminalView = NativeTerminalView(frame: .zero, options: options)
        self.launchConfig = launchConfig
        super.init(nibName: nil, bundle: nil)
    }

    override convenience init(nibName nibNameOrNil: NSNib.Name?, bundle nibBundleOrNil: Bundle?) {
        self.init(launchConfig: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        let container = NSView()
        container.wantsLayer = true
        self.view = container

        buildFindBar()

        terminalView.translatesAutoresizingMaskIntoConstraints = false
        findBar.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(findBar)
        container.addSubview(terminalView)

        let findHeight = findBar.heightAnchor.constraint(equalToConstant: 0)
        findHeight.isActive = true
        findBarHeightConstraint = findHeight

        NSLayoutConstraint.activate([
            findBar.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            findBar.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            findBar.topAnchor.constraint(equalTo: container.topAnchor),

            terminalView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            terminalView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            terminalView.topAnchor.constraint(equalTo: findBar.bottomAnchor),
            terminalView.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        terminalView.processDelegate = self
        applyPreferences()
        setupContextMenu()
        terminalView.setProcessOutputHandler { [weak self] in
            DispatchQueue.main.async {
                self?.handleTerminalOutputBatch()
            }
        }

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(preferencesDidChange(_:)),
            name: .preferencesDidChange,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowDidBecomeKey(_:)),
            name: NSWindow.didBecomeKeyNotification,
            object: nil
        )
    }

    private func buildFindBar() {
        findBar.wantsLayer = true
        findBar.layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.96).cgColor
        findBar.isHidden = true

        let label = NSTextField(labelWithString: "Find:")
        label.font = .systemFont(ofSize: 12)
        label.textColor = .secondaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false

        findField.placeholderString = "Search"
        findField.font = .systemFont(ofSize: 12)
        findField.delegate = self
        findField.target = self
        findField.action = #selector(findNextAction(_:))
        findField.translatesAutoresizingMaskIntoConstraints = false
        findField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let prev = NSButton(title: "Previous", target: self, action: #selector(findPreviousAction(_:)))
        prev.bezelStyle = .rounded
        prev.controlSize = .small
        prev.translatesAutoresizingMaskIntoConstraints = false

        let next = NSButton(title: "Next", target: self, action: #selector(findNextAction(_:)))
        next.bezelStyle = .rounded
        next.controlSize = .small
        next.translatesAutoresizingMaskIntoConstraints = false

        let fromBeginning = NSButton(title: "From Beginning", target: self, action: #selector(findFromBeginningAction(_:)))
        fromBeginning.bezelStyle = .rounded
        fromBeginning.controlSize = .small
        fromBeginning.translatesAutoresizingMaskIntoConstraints = false

        let close = NSButton(title: "Done", target: self, action: #selector(closeFindBar(_:)))
        close.bezelStyle = .rounded
        close.controlSize = .small
        close.translatesAutoresizingMaskIntoConstraints = false

        findCountLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        findCountLabel.textColor = .secondaryLabelColor
        findCountLabel.stringValue = ""
        findCountLabel.translatesAutoresizingMaskIntoConstraints = false
        findCountLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let sep = NSBox()
        sep.boxType = .separator
        sep.translatesAutoresizingMaskIntoConstraints = false

        for v in [label, findField, prev, next, fromBeginning, findCountLabel, close, sep] {
            findBar.addSubview(v)
        }

        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: findBar.leadingAnchor, constant: 10),
            label.centerYAnchor.constraint(equalTo: findBar.centerYAnchor),

            findField.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 6),
            findField.centerYAnchor.constraint(equalTo: findBar.centerYAnchor),
            findField.widthAnchor.constraint(greaterThanOrEqualToConstant: 180),
            findField.widthAnchor.constraint(lessThanOrEqualToConstant: 360),

            prev.leadingAnchor.constraint(equalTo: findField.trailingAnchor, constant: 8),
            prev.centerYAnchor.constraint(equalTo: findBar.centerYAnchor),

            next.leadingAnchor.constraint(equalTo: prev.trailingAnchor, constant: 4),
            next.centerYAnchor.constraint(equalTo: findBar.centerYAnchor),

            fromBeginning.leadingAnchor.constraint(equalTo: next.trailingAnchor, constant: 4),
            fromBeginning.centerYAnchor.constraint(equalTo: findBar.centerYAnchor),

            findCountLabel.leadingAnchor.constraint(equalTo: fromBeginning.trailingAnchor, constant: 10),
            findCountLabel.centerYAnchor.constraint(equalTo: findBar.centerYAnchor),

            close.leadingAnchor.constraint(greaterThanOrEqualTo: findCountLabel.trailingAnchor, constant: 10),
            close.trailingAnchor.constraint(equalTo: findBar.trailingAnchor, constant: -10),
            close.centerYAnchor.constraint(equalTo: findBar.centerYAnchor),

            sep.leadingAnchor.constraint(equalTo: findBar.leadingAnchor),
            sep.trailingAnchor.constraint(equalTo: findBar.trailingAnchor),
            sep.bottomAnchor.constraint(equalTo: findBar.bottomAnchor),
        ])
    }

    private func setupContextMenu() {
        let menu = NSMenu()
        let copyItem = NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "")
        menu.addItem(copyItem)
        let pasteItem = NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "")
        menu.addItem(pasteItem)
        menu.addItem(.separator())
        let selectAllItem = NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "")
        menu.addItem(selectAllItem)
        menu.addItem(.separator())
        let openSFTPItem = NSMenuItem(title: "Open SFTP for This SSH Session", action: #selector(openSFTPForCurrentSession(_:)), keyEquivalent: "")
        openSFTPItem.target = self
        menu.addItem(openSFTPItem)
        let cloneItem = NSMenuItem(title: "Clone This Session", action: #selector(cloneCurrentSession(_:)), keyEquivalent: "")
        cloneItem.target = self
        menu.addItem(cloneItem)
        terminalView.menu = menu
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        startShellIfNeeded()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        // Apply background to window as well for a seamless look.
        view.window?.backgroundColor = Preferences.shared.backgroundNSColor
        applyPreferences()
        if let launchConfig {
            applyTabTitle(launchConfig.title)
        } else {
            applyTabTitle(lastKnownTitle)
        }
        startShellIfNeeded()
        view.window?.makeFirstResponder(terminalView)
        if isSelectedTab() {
            clearUnread()
        }
    }

    private func startShellIfNeeded() {
        guard !processStarted else { return }
        guard view.window != nil else { return }
        guard view.bounds.width > 100, view.bounds.height > 100 else { return }
        // Defer one runloop tick so Auto Layout and SwiftTerm's internal sizing settle.
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.processStarted else { return }
            guard self.view.window != nil else { return }
            guard self.view.bounds.width > 100, self.view.bounds.height > 100 else { return }
            self.processStarted = true
            self.launchShell()
        }
    }

    private func launchShell() {
        if let launchConfig {
            let env = launchConfig.environment ?? Self.makeEnvironment(shell: Preferences.shared.shellPath)
            let execName = (launchConfig.executable as NSString).lastPathComponent
            terminalView.startProcess(
                executable: launchConfig.executable,
                args: launchConfig.args,
                environment: env,
                execName: execName
            )
            applyTabTitle(launchConfig.title)
        } else {
            let shell = Preferences.shared.shellPath
            let shellName = "-" + (URL(fileURLWithPath: shell).lastPathComponent)
            let env = Self.makeEnvironment(shell: shell)

            terminalView.startProcess(
                executable: shell,
                args: ["-l"],
                environment: env,
                execName: shellName
            )
        }
        processRunning = true
        startAntiIdleTimerIfNeeded()

        // Work around initial viewport mismatch where the prompt is rendered above
        // the visible area until user input causes a scroll.
        for delay in [0.05, 0.15, 0.35, 0.8] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self else { return }
                self.terminalView.scroll(toPosition: 1.0)
            }
        }
    }

    private static func isLocaleAvailable(_ name: String) -> Bool {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/locale")
        proc.arguments = ["-a"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let out = String(decoding: data, as: UTF8.self).lowercased()
            let needle = name.lowercased().replacingOccurrences(of: "-", with: "")
            return out.split(whereSeparator: \.isNewline).contains {
                $0.lowercased().replacingOccurrences(of: "-", with: "") == needle
            }
        } catch {
            return false
        }
    }

    private static func preferredUTF8Locale() -> String {
        let localeID = Locale.current.identifier.replacingOccurrences(of: "-", with: "_")
        if !localeID.isEmpty {
            let candidate = "\(localeID).UTF-8"
            if isLocaleAvailable(candidate) { return candidate }
        }
        if isLocaleAvailable("en_US.UTF-8") { return "en_US.UTF-8" }
        if isLocaleAvailable("C.UTF-8") { return "C.UTF-8" }
        return "en_US.UTF-8"
    }

    private static func makeEnvironment(shell: String) -> [String] {
        var env = ProcessInfo.processInfo.environment
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["SHELL"] = shell
        env["TERM_PROGRAM"] = "NativeTerm"

        // Ensure a UTF-8 locale so Unicode input/output works.
        // Important: prefer an installed locale (e.g. en_US.UTF-8). An unavailable
        // locale like en_GR.UTF-8 causes macOS locale(1) to fall back to C.
        let currentLang = env["LANG"] ?? ""
        let isUTF8 = currentLang.lowercased().contains("utf-8") || currentLang.lowercased().contains("utf8")
        let safeLocale = preferredUTF8Locale()
        if !isUTF8 || !isLocaleAvailable(currentLang) {
            env["LANG"] = safeLocale
        }
        let ctype = env["LC_CTYPE"] ?? ""
        let ctypeIsUTF8 = ctype.lowercased().contains("utf-8") || ctype.lowercased().contains("utf8")
        if ctype.isEmpty || ctype == "C" || ctype == "POSIX" || !ctypeIsUTF8 {
            env["LC_CTYPE"] = env["LANG"] ?? safeLocale
        }
        let lcAll = env["LC_ALL"] ?? ""
        if lcAll == "C" || lcAll == "POSIX" {
            env.removeValue(forKey: "LC_ALL")
        }

        return env.map { "\($0.key)=\($0.value)" }.sorted()
    }

    func applyPreferences() {
        let prefs = Preferences.shared
        terminalView.font = prefs.terminalFont
        terminalView.nativeForegroundColor = prefs.foregroundNSColor
        terminalView.nativeBackgroundColor = prefs.backgroundNSColor
        terminalView.caretColor = prefs.cursorNSColor
        terminalView.selectedTextBackgroundColor = prefs.selectionNSColor
        terminalView.installColors(prefs.ansiColors)
        terminalView.scrollerStyle = prefs.alwaysShowVerticalScrollbar ? .legacy : .overlay
        view.window?.backgroundColor = prefs.backgroundNSColor
    }

    @objc private func preferencesDidChange(_ notification: Notification) {
        applyPreferences()
        // Redraw with new colors/font.
        terminalView.needsDisplay = true
    }


    // MARK: - Find

    @objc func performFind(_ sender: Any?) {
        showFindBar()
    }

    @objc func findNextAction(_ sender: Any?) {
        let term = findField.stringValue
        guard !term.isEmpty else { updateFindStatus(found: false, term: "") ; return }
        let found = terminalView.findNext(term, options: findOptions(), scrollToResult: true)
        updateFindStatus(found: found, term: term)
        if !found { NSSound.beep() }
    }

    @objc func findPreviousAction(_ sender: Any?) {
        let term = findField.stringValue
        guard !term.isEmpty else { updateFindStatus(found: false, term: "") ; return }
        let found = terminalView.findPrevious(term, options: findOptions(), scrollToResult: true)
        updateFindStatus(found: found, term: term)
        if !found { NSSound.beep() }
    }

    @objc func findFromBeginningAction(_ sender: Any?) {
        let term = findField.stringValue
        guard !term.isEmpty else { updateFindStatus(found: false, term: ""); return }
        terminalView.clearSearch()
        let found = terminalView.findNext(term, options: findOptions(), scrollToResult: true)
        updateFindStatus(found: found, term: term)
        if !found { NSSound.beep() }
    }

    @objc func closeFindBar(_ sender: Any?) {
        hideFindBar()
    }

    override func cancelOperation(_ sender: Any?) {
        if findVisible {
            hideFindBar()
        } else {
            super.cancelOperation(sender)
        }
    }

    private func showFindBar() {
        findVisible = true
        findBar.isHidden = false
        findBarHeightConstraint?.constant = 36
        view.layoutSubtreeIfNeeded()
        view.window?.makeFirstResponder(findField)
        // If there's existing text, select it for quick replacement and refresh status.
        if !findField.stringValue.isEmpty {
            findField.currentEditor()?.selectAll(nil)
            updateFindStatusForCurrentTerm()
        } else {
            findCountLabel.stringValue = ""
        }
    }

    private func hideFindBar() {
        findVisible = false
        terminalView.clearSearch()
        findBar.isHidden = true
        findBarHeightConstraint?.constant = 0
        view.layoutSubtreeIfNeeded()
        focusTerminal()
    }

    private func findOptions() -> SearchOptions {
        SearchOptions(caseSensitive: false, regex: false, wholeWord: false)
    }

    private func updateFindStatus(found: Bool, term: String) {
        guard !term.isEmpty else {
            findCountLabel.stringValue = ""
            findCountLabel.textColor = .secondaryLabelColor
            return
        }
        let summary = terminalView.searchMatchSummary(term, options: findOptions(), limit: 10000)
        if summary.total == 0 || !found {
            findCountLabel.stringValue = "No matches"
            findCountLabel.textColor = .systemRed
        } else {
            let capped = summary.total >= 10000 ? "\(summary.total)+" : "\(summary.total)"
            let idx = max(summary.index, 1)
            findCountLabel.stringValue = "\(idx) of \(capped)"
            findCountLabel.textColor = .secondaryLabelColor
        }
    }

    private func updateFindStatusForCurrentTerm() {
        let term = findField.stringValue
        guard !term.isEmpty else {
            terminalView.clearSearch()
            findCountLabel.stringValue = ""
            findCountLabel.textColor = .secondaryLabelColor
            return
        }
        // When typing, jump to next match from current position/selection.
        let found = terminalView.findNext(term, options: findOptions(), scrollToResult: true)
        updateFindStatus(found: found, term: term)
    }

    func controlTextDidChange(_ obj: Notification) {
        guard (obj.object as AnyObject?) === findField else { return }
        let term = findField.stringValue
        if term.isEmpty {
            terminalView.clearSearch()
            findCountLabel.stringValue = ""
            findCountLabel.textColor = .secondaryLabelColor
            return
        }
        // Reset search state so typing a new query starts fresh, then find first match.
        terminalView.clearSearch()
        let found = terminalView.findNext(term, options: findOptions(), scrollToResult: true)
        updateFindStatus(found: found, term: term)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard control === findField else { return false }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            hideFindBar()
            return true
        }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
                findPreviousAction(self)
            } else {
                findNextAction(self)
            }
            return true
        }
        return false
    }

    private func isSelectedTab() -> Bool {
        guard let window = view.window else { return true }
        if let group = window.tabGroup {
            return group.selectedWindow === window
        }
        return window.isKeyWindow || window.isMainWindow
    }

    private func applyTabTitle(_ title: String? = nil) {
        let resolved = (title ?? lastKnownTitle).trimmingCharacters(in: .whitespacesAndNewlines)
        let finalTitle = resolved.isEmpty ? "Terminal" : resolved
        lastKnownTitle = finalTitle
        guard let window = view.window else { return }
        window.title = finalTitle
        if hasUnreadOutput {
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.boldSystemFont(ofSize: NSFont.systemFontSize)]
            window.tab.attributedTitle = NSAttributedString(string: finalTitle, attributes: attrs)
        } else {
            window.tab.attributedTitle = nil
        }
    }

    private func markUnreadIfNeeded() {
        guard !hasUnreadOutput else { return }
        guard !isSelectedTab() else { return }
        hasUnreadOutput = true
        applyTabTitle()
    }

    private func clearUnread() {
        guard hasUnreadOutput else { return }
        hasUnreadOutput = false
        applyTabTitle()
    }

    private func handleTerminalOutputBatch() {
        guard processRunning else { return }
        if let until = suppressUnreadUntil, Date() < until { return }
        markUnreadIfNeeded()
    }

    @objc private func windowDidBecomeKey(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === view.window else { return }
        clearUnread()
    }

    private func startAntiIdleTimerIfNeeded() {
        guard let launchConfig, launchConfig.antiIdleEnabled else { return }
        let interval = max(1, launchConfig.antiIdleIntervalSeconds)
        let text = launchConfig.antiIdleString.isEmpty ? " " : launchConfig.antiIdleString
        let bytes = Array(text.utf8)
        guard !bytes.isEmpty else { return }

        stopAntiIdleTimer()
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.main)
        timer.schedule(deadline: .now() + .seconds(interval), repeating: .seconds(interval))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            Task { @MainActor in
                self.sendAntiIdle(bytes: bytes)
            }
        }
        antiIdleTimer = timer
        timer.resume()
    }

    private func stopAntiIdleTimer() {
        antiIdleTimer?.setEventHandler {}
        antiIdleTimer?.cancel()
        antiIdleTimer = nil
    }

    private func sendAntiIdle(bytes: [UInt8]) {
        guard processRunning, processStarted else { return }
        // Suppress unread marking for anti-idle generated input/echo output.
        suppressUnreadUntil = Date().addingTimeInterval(2.0)
        // Send as actual PTY input so the remote side sees terminal activity.
        terminalView.send(bytes)
    }

    var originSSHProfile: SessionProfile? {
        launchConfig?.originProfile
    }

    @objc func openSFTPForCurrentSession(_ sender: Any?) {
        guard let profile = originSSHProfile else { return }
        let latest = SessionStore.shared.loadProfiles().first(where: { $0.fileName == profile.fileName }) ?? profile
        SFTPWindowController.shared.showAndConnect(profile: latest)
    }

    @objc func cloneCurrentSession(_ sender: Any?) {
        guard let profile = originSSHProfile else { return }
        let latest = SessionStore.shared.loadProfiles().first(where: { $0.fileName == profile.fileName }) ?? profile
        TerminalWindowController.openSSHSession(profile: latest)
    }

    func terminateProcess() {
        // Only terminate if we started one.
        processRunning = false
        stopAntiIdleTimer()
        if processStarted {
            terminalView.terminate()
        }
    }

    func focusTerminal() {
        guard terminalView.window != nil else { return }
        terminalView.window?.makeFirstResponder(terminalView)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(openSFTPForCurrentSession(_:)), #selector(cloneCurrentSession(_:)):
            return originSSHProfile != nil
        default:
            return true
        }
    }

    @objc func clearBuffer(_ sender: Any?) {
        terminalView.clearScrollback()
        terminalView.send([0x0c]) // Ctrl-L: ask shell to redraw prompt
    }

    deinit {
        antiIdleTimer?.setEventHandler {}
        antiIdleTimer?.cancel()
        antiIdleTimer = nil
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - LocalProcessTerminalViewDelegate

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {
        // Keep viewport pinned to bottom on resize (fixes initial prompt landing
        // above the visible area on startup/tab creation).
        DispatchQueue.main.async {
            source.scroll(toPosition: 1.0)
        }
    }

    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
        // Managed SSH sessions keep the saved profile name as tab title.
        if let launchConfig, launchConfig.fixedTitle {
            applyTabTitle(launchConfig.title)
            return
        }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        applyTabTitle(trimmed.isEmpty ? "Terminal" : trimmed)
    }

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
        // Could update represented URL/title in future; keep light for now.
        if let directory, !directory.isEmpty {
            view.window?.representedURL = URL(fileURLWithPath: directory)
        }
    }

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        processRunning = false
        stopAntiIdleTimer()
        // Close the tab/window when the shell exits.
        view.window?.close()
    }

    func bellRang(source: LocalProcessTerminalView, style: BellStyle) {
        // Light default: system beep only when sound is requested.
        if style.playsSound {
            NSSound.beep()
        }
        // Visual flash could be added; keep minimal.
    }
}
