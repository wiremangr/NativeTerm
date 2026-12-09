import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private var windowControllers: [TerminalWindowController] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = buildMainMenu()
        newWindow()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }

    // MARK: - Window management

    func newWindow() {
        let wc = TerminalWindowController()
        wc.showWindow(nil)
        windowControllers.append(wc)
        // Clean up when closed
        NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: wc.window,
            queue: .main
        ) { [weak self, weak wc] _ in
            guard let self, let wc else { return }
            Task { @MainActor in
                self.windowControllers.removeAll { $0 === wc }
            }
        }
    }

    @objc func newWindowAction(_ sender: Any?) {
        newWindow()
    }

    @objc func newTabAction(_ sender: Any?) {
        // Trigger the responder-chain newWindowForTab: on the key window.
        if let window = NSApp.keyWindow {
            window.newWindowForTab(sender)
        } else {
            newWindow()
        }
    }

    @objc func showPreferences(_ sender: Any?) {
        PreferencesWindowController.shared.showWindow(nil)
        PreferencesWindowController.shared.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc func openConnectionManager(_ sender: Any?) {
        ConnectionManagerWindowController.shared.showAndActivate()
    }

    @objc func findAction(_ sender: Any?) {
        guard let keyWindow = NSApp.keyWindow,
              let vc = keyWindow.contentViewController as? TerminalViewController else { return }
        vc.performFind(sender)
    }

    @objc func selectTabByNumber(_ sender: NSMenuItem) {
        let index = sender.tag
        guard let keyWindow = NSApp.keyWindow,
              let group = keyWindow.tabGroup else { return }
        let windows = group.windows
        guard index >= 0, index < windows.count else { return }
        let target = windows[index]
        target.makeKeyAndOrderFront(nil)
        group.selectedWindow = target
    }

    private func activeTerminalViewController() -> TerminalViewController? {
        guard let keyWindow = NSApp.keyWindow,
              let vc = keyWindow.contentViewController as? TerminalViewController else { return nil }
        return vc
    }

    @objc func openSFTPForCurrentSession(_ sender: Any?) {
        activeTerminalViewController()?.openSFTPForCurrentSession(sender)
    }

    @objc func cloneCurrentSession(_ sender: Any?) {
        activeTerminalViewController()?.cloneCurrentSession(sender)
    }

    @objc func saveSessionAction(_ sender: Any?) {
        activeTerminalViewController()?.saveSessionAs(sender)
    }

    @objc func toggleLogSessionAction(_ sender: Any?) {
        activeTerminalViewController()?.toggleLogSession(sender)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(openSFTPForCurrentSession(_:)), #selector(cloneCurrentSession(_:)):
            return activeTerminalViewController()?.originSSHProfile != nil
        case #selector(saveSessionAction(_:)):
            return activeTerminalViewController() != nil
        case #selector(toggleLogSessionAction(_:)):
            if let vc = activeTerminalViewController() {
                menuItem.title = vc.logSessionMenuTitle()
                return true
            }
            menuItem.title = "Start Log Session…"
            return false
        default:
            return true
        }
    }

    // MARK: - Menu

    private func buildMainMenu() -> NSMenu {
        let mainMenu = NSMenu()

        // App menu
        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)
        let appMenu = NSMenu()
        appMenuItem.submenu = appMenu
        let appName = ProcessInfo.processInfo.processName
        appMenu.addItem(withTitle: "About \(appName)", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        let prefs = NSMenuItem(title: "Settings…", action: #selector(showPreferences(_:)), keyEquivalent: ",")
        prefs.keyEquivalentModifierMask = [.command]
        prefs.target = self
        appMenu.addItem(prefs)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide \(appName)", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = appMenu.addItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit \(appName)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        // File menu
        let fileMenuItem = NSMenuItem()
        mainMenu.addItem(fileMenuItem)
        let fileMenu = NSMenu(title: "File")
        fileMenuItem.submenu = fileMenu

        let newTab = NSMenuItem(title: "New Tab", action: #selector(newTabAction(_:)), keyEquivalent: "t")
        newTab.keyEquivalentModifierMask = [.command]
        newTab.target = self
        fileMenu.addItem(newTab)

        let newWindowItem = NSMenuItem(title: "New Window", action: #selector(newWindowAction(_:)), keyEquivalent: "n")
        newWindowItem.keyEquivalentModifierMask = [.command]
        newWindowItem.target = self
        fileMenu.addItem(newWindowItem)

        let connectionsItem = NSMenuItem(title: "Connections…", action: #selector(openConnectionManager(_:)), keyEquivalent: "o")
        connectionsItem.keyEquivalentModifierMask = [.command]
        connectionsItem.target = self
        fileMenu.addItem(connectionsItem)

        let openSFTPItem = NSMenuItem(title: "Open SFTP for This SSH Session", action: #selector(openSFTPForCurrentSession(_:)), keyEquivalent: "")
        openSFTPItem.target = self
        fileMenu.addItem(openSFTPItem)

        let cloneItem = NSMenuItem(title: "Clone This Session", action: #selector(cloneCurrentSession(_:)), keyEquivalent: "")
        cloneItem.target = self
        fileMenu.addItem(cloneItem)

        fileMenu.addItem(.separator())
        let saveSessionItem = NSMenuItem(title: "Save Session…", action: #selector(saveSessionAction(_:)), keyEquivalent: "")
        saveSessionItem.target = self
        fileMenu.addItem(saveSessionItem)

        let logSessionItem = NSMenuItem(title: "Start Log Session…", action: #selector(toggleLogSessionAction(_:)), keyEquivalent: "")
        logSessionItem.target = self
        fileMenu.addItem(logSessionItem)

        fileMenu.addItem(.separator())
        let closeTab = NSMenuItem(title: "Close Tab", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        closeTab.keyEquivalentModifierMask = [.command]
        fileMenu.addItem(closeTab)

        // Edit menu (copy/paste essential for a terminal)
        let editMenuItem = NSMenuItem()
        mainMenu.addItem(editMenuItem)
        let editMenu = NSMenu(title: "Edit")
        editMenuItem.submenu = editMenu
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenu.addItem(.separator())
        let findItem = NSMenuItem(title: "Find…", action: #selector(findAction(_:)), keyEquivalent: "f")
        findItem.keyEquivalentModifierMask = [.command]
        findItem.target = self
        editMenu.addItem(findItem)
        editMenu.addItem(.separator())
        let clearItem = NSMenuItem(title: "Clear Terminal", action: #selector(TerminalViewController.clearBuffer(_:)), keyEquivalent: "k")
        clearItem.keyEquivalentModifierMask = [.command]
        editMenu.addItem(clearItem)

        // Window menu
        let windowMenuItem = NSMenuItem()
        mainMenu.addItem(windowMenuItem)
        let windowMenu = NSMenu(title: "Window")
        windowMenuItem.submenu = windowMenu

        let prevTab = NSMenuItem(title: "Show Previous Tab", action: #selector(NSWindow.selectPreviousTab(_:)), keyEquivalent: String(UnicodeScalar(NSLeftArrowFunctionKey)!))
        prevTab.keyEquivalentModifierMask = [.command]
        windowMenu.addItem(prevTab)

        let nextTab = NSMenuItem(title: "Show Next Tab", action: #selector(NSWindow.selectNextTab(_:)), keyEquivalent: String(UnicodeScalar(NSRightArrowFunctionKey)!))
        nextTab.keyEquivalentModifierMask = [.command]
        windowMenu.addItem(nextTab)

        windowMenu.addItem(.separator())
        for i in 1...9 {
            let item = NSMenuItem(title: "Select Tab \(i)", action: #selector(selectTabByNumber(_:)), keyEquivalent: "\(i)")
            item.keyEquivalentModifierMask = [.command]
            item.tag = i - 1
            item.target = self
            windowMenu.addItem(item)
        }

        windowMenu.addItem(.separator())
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowMenu.addItem(.separator())
        windowMenu.addItem(withTitle: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")

        NSApp.windowsMenu = windowMenu

        return mainMenu
    }
}
