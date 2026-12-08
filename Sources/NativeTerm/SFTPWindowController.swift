import AppKit

@MainActor
final class SFTPWindowController: NSWindowController, NSWindowDelegate {
    static let shared = SFTPWindowController()

    private let browser = SFTPBrowserViewController()

    private init() {
        let window = NSWindow(contentViewController: browser)
        window.title = "SFTP Client"
        window.setContentSize(NSSize(width: 1180, height: 700))
        window.minSize = NSSize(width: 900, height: 520)
        window.center()
        super.init(window: window)
        window.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func showAndActivate(profile: SessionProfile? = nil) {
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        if let profile {
            browser.selectProfile(profile)
        }
    }

    func showAndConnect(profile: SessionProfile) {
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        browser.selectAndConnect(profile: profile)
    }

    func windowWillClose(_ notification: Notification) {
        browser.disconnectOnClose()
    }
}
