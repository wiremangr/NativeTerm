import AppKit

@MainActor
final class TerminalWindow: NSWindow {
    override func newWindowForTab(_ sender: Any?) {
        guard let wc = windowController as? TerminalWindowController else { return }
        wc.addTabbedWindow()
    }
}

@MainActor
final class TerminalWindowController: NSWindowController, NSWindowDelegate {
    private let tabbingID = NSWindow.TabbingIdentifier("NativeTermMainTabGroup")
    private let launchConfig: TerminalLaunchConfig?

    convenience init() {
        self.init(launchConfig: nil)
    }

    init(launchConfig: TerminalLaunchConfig?) {
        self.launchConfig = launchConfig
        let vc = TerminalViewController(launchConfig: launchConfig)
        let window = TerminalWindow(contentViewController: vc)
        window.tabbingMode = .preferred
        window.tabbingIdentifier = NSWindow.TabbingIdentifier("NativeTermMainTabGroup")
        window.title = launchConfig?.title ?? "Terminal"
        window.setContentSize(NSSize(width: 900, height: 560))
        window.minSize = NSSize(width: 400, height: 240)
        window.center()
        window.isOpaque = true
        window.backgroundColor = Preferences.shared.backgroundNSColor

        super.init(window: window)
        window.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        window?.makeKeyAndOrderFront(sender)
    }

    @discardableResult
    func addTabbedWindow() -> TerminalWindowController? {
        addTabbedWindow(launchConfig: nil)
    }

    @discardableResult
    func addTabbedWindow(launchConfig: TerminalLaunchConfig?) -> TerminalWindowController? {
        guard let window = self.window else { return nil }
        let newWC = TerminalWindowController(launchConfig: launchConfig)
        guard let newWindow = newWC.window else { return nil }
        newWindow.tabbingIdentifier = tabbingID
        window.addTabbedWindow(newWindow, ordered: .above)
        newWindow.makeKeyAndOrderFront(nil)

        // Keep the controller alive while the window is open.
        TerminalWindowRegistry.shared.retain(newWC)
        NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: newWindow,
            queue: .main
        ) { [weak newWC] _ in
            guard let newWC else { return }
            Task { @MainActor in
                TerminalWindowRegistry.shared.release(newWC)
            }
        }
        return newWC
    }

    static func openSSHSession(profile: SessionProfile) {
        let config = TerminalLaunchConfig.ssh(profile: profile)
        // Prefer an existing terminal window to add a tab.
        let targetWC = (NSApp.keyWindow?.windowController as? TerminalWindowController)
            ?? NSApp.windows.compactMap({ $0.windowController as? TerminalWindowController }).first

        if let targetWC {
            let newWC = targetWC.addTabbedWindow(launchConfig: config)
            NSApp.activate(ignoringOtherApps: true)
            newWC?.window?.makeKeyAndOrderFront(nil)
            // Ensure the tab group's window is frontmost.
            targetWC.window?.makeKeyAndOrderFront(nil)
            newWC?.window?.makeKeyAndOrderFront(nil)
            if let tv = newWC?.contentViewController as? TerminalViewController {
                tv.focusTerminal()
            }
            return
        }

        // No terminal window exists; create one.
        let wc = TerminalWindowController(launchConfig: config)
        wc.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        wc.window?.makeKeyAndOrderFront(nil)
        if let tv = wc.contentViewController as? TerminalViewController {
            tv.focusTerminal()
        }
        TerminalWindowRegistry.shared.retain(wc)
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: wc.window, queue: .main) { [weak wc] _ in
            guard let wc else { return }
            Task { @MainActor in TerminalWindowRegistry.shared.release(wc) }
        }
    }

    func windowWillClose(_ notification: Notification) {
        // Ensure terminal process is terminated when window closes.
        if let vc = contentViewController as? TerminalViewController {
            vc.terminateProcess()
        }
    }
}

/// Simple registry to keep window controllers alive for tab-created windows.
@MainActor
final class TerminalWindowRegistry {
    static let shared = TerminalWindowRegistry()
    private var controllers: [ObjectIdentifier: TerminalWindowController] = [:]

    func retain(_ wc: TerminalWindowController) {
        controllers[ObjectIdentifier(wc)] = wc
    }

    func release(_ wc: TerminalWindowController) {
        controllers.removeValue(forKey: ObjectIdentifier(wc))
    }
}
