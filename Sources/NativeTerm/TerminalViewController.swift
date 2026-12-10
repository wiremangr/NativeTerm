import AppKit
import UniformTypeIdentifiers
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

private struct TerminalPlainTextStreamDecoder {
    private enum State {
        case normal
        case escape
        case csi
        case osc
        case oscEsc
        case stringSequence
        case stringEsc
        case charsetEscape
    }

    private var state: State = .normal
    private var pendingUTF8: [UInt8] = []
    private var pendingCarriageReturn = false

    mutating func append(_ bytes: [UInt8]) -> String {
        if bytes.isEmpty { return "" }
        pendingUTF8.append(contentsOf: bytes)
        let decoded = decodePendingUTF8(flush: false)
        return sanitize(decoded)
    }

    mutating func finish() -> String {
        var text = ""
        if !pendingUTF8.isEmpty {
            let flushed = String(decoding: pendingUTF8, as: UTF8.self)
            pendingUTF8.removeAll(keepingCapacity: true)
            text += sanitize(flushed)
        }
        // If we ended mid-escape, drop the incomplete control sequence silently.
        state = .normal
        if pendingCarriageReturn {
            pendingCarriageReturn = false
            text += "\n"
        }
        return text
    }

    private mutating func decodePendingUTF8(flush: Bool) -> String {
        guard !pendingUTF8.isEmpty else { return "" }
        var output = ""
        output.reserveCapacity(pendingUTF8.count)
        var index = 0
        let bytes = pendingUTF8
        while index < bytes.count {
            let b = bytes[index]
            let expected: Int
            if b & 0x80 == 0 { expected = 1 }
            else if b & 0xE0 == 0xC0 { expected = 2 }
            else if b & 0xF0 == 0xE0 { expected = 3 }
            else if b & 0xF8 == 0xF0 { expected = 4 }
            else {
                output.append("\u{FFFD}")
                index += 1
                continue
            }

            if index + expected > bytes.count {
                break // incomplete sequence; keep pending
            }

            let seq = Array(bytes[index..<(index + expected)])
            if Self.isValidUTF8(seq) {
                output.append(String(decoding: seq, as: UTF8.self))
                index += expected
            } else {
                output.append("\u{FFFD}")
                index += 1
            }
        }

        if index > 0 {
            pendingUTF8.removeFirst(index)
        }
        if flush && !pendingUTF8.isEmpty {
            output.append(String(decoding: pendingUTF8, as: UTF8.self))
            pendingUTF8.removeAll(keepingCapacity: true)
        }
        return output
    }

    private mutating func sanitize(_ text: String) -> String {
        var out = String()
        out.reserveCapacity(text.count)
        for scalar in text.unicodeScalars {
            let v = scalar.value
            switch state {
            case .normal:
                if pendingCarriageReturn {
                    pendingCarriageReturn = false
                    if v == 0x0A {
                        out.append("\n")
                        continue
                    }
                    out.append("\n")
                }
                switch v {
                case 0x0D:
                    pendingCarriageReturn = true
                case 0x0A:
                    out.append("\n")
                case 0x09:
                    out.append("\t")
                case 0x1B:
                    state = .escape
                case 0x00...0x08, 0x0B, 0x0C, 0x0E...0x1F, 0x7F:
                    continue
                default:
                    if let s = UnicodeScalar(v) { out.unicodeScalars.append(s) }
                }
            case .escape:
                switch v {
                case 0x5B: state = .csi
                case 0x5D: state = .osc
                case 0x50, 0x58, 0x5E, 0x5F: state = .stringSequence
                case 0x20...0x2F: state = .charsetEscape
                default: state = .normal // single-char ESC sequence consumed
                }
            case .csi:
                if v >= 0x40 && v <= 0x7E { state = .normal }
            case .osc:
                if v == 0x07 { state = .normal }
                else if v == 0x1B { state = .oscEsc }
            case .oscEsc:
                state = (v == 0x5C) ? .normal : (v == 0x1B ? .oscEsc : .osc)
            case .stringSequence:
                if v == 0x1B { state = .stringEsc }
            case .stringEsc:
                state = (v == 0x5C) ? .normal : (v == 0x1B ? .stringEsc : .stringSequence)
            case .charsetEscape:
                state = .normal
            }
        }
        return out
    }

    private static func isValidUTF8(_ seq: [UInt8]) -> Bool {
        switch seq.count {
        case 1:
            return seq[0] < 0x80
        case 2:
            return seq[0] >= 0xC2 && (seq[1] & 0xC0) == 0x80
        case 3:
            let b0 = seq[0], b1 = seq[1], b2 = seq[2]
            guard (b1 & 0xC0) == 0x80, (b2 & 0xC0) == 0x80 else { return false }
            return (b0 == 0xE0 && b1 >= 0xA0) ||
                   (b0 >= 0xE1 && b0 <= 0xEC) ||
                   (b0 == 0xED && b1 <= 0x9F) ||
                   (b0 >= 0xEE && b0 <= 0xEF)
        case 4:
            let b0 = seq[0], b1 = seq[1], b2 = seq[2], b3 = seq[3]
            guard (b1 & 0xC0) == 0x80, (b2 & 0xC0) == 0x80, (b3 & 0xC0) == 0x80 else { return false }
            return (b0 == 0xF0 && b1 >= 0x90 && b1 <= 0xBF) ||
                   (b0 >= 0xF1 && b0 <= 0xF3) ||
                   (b0 == 0xF4 && b1 <= 0x8F)
        default:
            return false
        }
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
final class TerminalViewController: NSViewController, LocalProcessTerminalViewDelegate, LocalProcessTerminalOutputObserver, NSTextFieldDelegate, NSMenuItemValidation {
    private let terminalView: NativeTerminalView
    private var processStarted = false
    private var processRunning = false
    private let launchConfig: TerminalLaunchConfig?
    nonisolated(unsafe) private var antiIdleTimer: DispatchSourceTimer?
    private var hasUnreadOutput = false
    private var suppressUnreadUntil: Date?
    private var lastKnownTitle: String = "Terminal"

    // Session logging (plain text, per terminal tab/session)
    private var isLoggingSession = false
    private var logFileHandle: FileHandle?
    private var logFileURL: URL?
    private var logDecoder = TerminalPlainTextStreamDecoder()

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
        terminalView.setProcessOutputObserver(self)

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
        let saveSessionItem = NSMenuItem(title: "Save Session…", action: #selector(saveSessionAs(_:)), keyEquivalent: "")
        saveSessionItem.target = self
        menu.addItem(saveSessionItem)
        let logItem = NSMenuItem(title: logSessionMenuTitle(), action: #selector(toggleLogSession(_:)), keyEquivalent: "")
        logItem.target = self
        menu.addItem(logItem)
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
            let homeDir = FileManager.default.homeDirectoryForCurrentUser.path
            let startDirectory = homeDir.isEmpty ? NSHomeDirectory() : homeDir

            terminalView.startProcess(
                executable: shell,
                args: ["-l"],
                environment: env,
                execName: shellName,
                currentDirectory: startDirectory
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

    nonisolated func localProcessTerminalDidReceiveOutput(_ bytes: [UInt8]) {
        DispatchQueue.main.async { [weak self] in
            self?.handleTerminalOutputBatch(bytes)
        }
    }

    private func handleTerminalOutputBatch(_ bytes: [UInt8]) {
        guard processRunning else { return }
        if let until = suppressUnreadUntil, Date() < until {
            appendLogOutput(bytes)
            return
        }
        appendLogOutput(bytes)
        markUnreadIfNeeded()
    }

    // MARK: - Session save/log

    func isLoggingActive() -> Bool { isLoggingSession }

    func logSessionMenuTitle() -> String {
        isLoggingSession ? "Stop Log Session" : "Start Log Session…"
    }

    @objc func toggleLogSession(_ sender: Any?) {
        if isLoggingSession {
            stopLogSession(flush: true, notifyOnError: true)
        } else {
            startLogSession()
        }
    }

    @objc func saveSessionAs(_ sender: Any?) {
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = defaultSessionFilename(prefix: "session", ext: "txt")
        panel.title = "Save Session"
        panel.prompt = "Save"
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let data = exportSessionTextData()
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            showErrorAlert(title: "Could not save session", message: error.localizedDescription)
        }
    }

    private func startLogSession() {
        guard !isLoggingSession else { return }
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = defaultSessionFilename(prefix: "session-log", ext: "txt")
        panel.title = "Start Log Session"
        panel.prompt = "Start"
        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            let fm = FileManager.default
            if !fm.fileExists(atPath: url.path) {
                _ = fm.createFile(atPath: url.path, contents: nil)
            } else {
                try Data().write(to: url, options: .atomic)
            }
            let handle = try FileHandle(forWritingTo: url)
            try handle.seekToEnd()
            logFileHandle = handle
            logFileURL = url
            logDecoder = TerminalPlainTextStreamDecoder()
            isLoggingSession = true
            refreshContextMenuLogItemTitle()
        } catch {
            try? logFileHandle?.close()
            logFileHandle = nil
            logFileURL = nil
            isLoggingSession = false
            refreshContextMenuLogItemTitle()
            showErrorAlert(title: "Could not start log session", message: error.localizedDescription)
        }
    }

    private func stopLogSession(flush: Bool, notifyOnError: Bool) {
        guard isLoggingSession || logFileHandle != nil else { return }
        var writeError: Error?
        if flush, let handle = logFileHandle {
            let tail = logDecoder.finish()
            if !tail.isEmpty {
                do {
                    try handle.write(contentsOf: Data(tail.utf8))
                } catch {
                    writeError = error
                }
            }
        } else {
            _ = logDecoder.finish()
        }
        do {
            try logFileHandle?.close()
        } catch {
            if writeError == nil { writeError = error }
        }
        logFileHandle = nil
        logFileURL = nil
        isLoggingSession = false
        refreshContextMenuLogItemTitle()
        if let writeError, notifyOnError {
            showErrorAlert(title: "Could not finish log session", message: writeError.localizedDescription)
        }
    }

    private func appendLogOutput(_ bytes: [UInt8]) {
        guard isLoggingSession, let handle = logFileHandle else { return }
        let text = logDecoder.append(bytes)
        guard !text.isEmpty else { return }
        do {
            try handle.write(contentsOf: Data(text.utf8))
        } catch {
            stopLogSession(flush: false, notifyOnError: true)
            showErrorAlert(title: "Logging stopped", message: error.localizedDescription)
        }
    }

    private func exportSessionTextData() -> Data {
        let buffer = terminalView.getBufferAsData(kind: .active, encoding: .utf8)
        guard let raw = String(data: buffer, encoding: .utf8) else { return buffer }
        var text = stripANSIForSave(raw)
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        while let last = lines.last, last.isEmpty {
            lines.removeLast()
        }
        text = lines.joined(separator: "\n")
        return Data(text.utf8)
    }

    private func stripANSIForSave(_ text: String) -> String {
        var decoder = TerminalPlainTextStreamDecoder()
        let cleaned = decoder.append(Array(text.utf8)) + decoder.finish()
        return cleaned
    }

    private func refreshContextMenuLogItemTitle() {
        guard let menu = terminalView.menu else { return }
        for item in menu.items where item.action == #selector(toggleLogSession(_:)) {
            item.title = logSessionMenuTitle()
        }
    }

    private func defaultSessionFilename(prefix: String, ext: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return "\(prefix)-\(formatter.string(from: Date())).\(ext)"
    }

    private func showErrorAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.runModal()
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
        stopLogSession(flush: true, notifyOnError: false)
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
        case #selector(saveSessionAs(_:)):
            return true
        case #selector(toggleLogSession(_:)):
            menuItem.title = logSessionMenuTitle()
            return true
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
        stopLogSession(flush: true, notifyOnError: false)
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
