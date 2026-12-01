import AppKit
import MacbloxCore
import SwiftUI

/// An AppKit window around a SwiftUI view, so the app keeps control of when windows appear.
final class HostingWindow: NSWindow, NSWindowDelegate {
    var onClose: (() -> Void)?

    enum Chrome {
        /// A fixed window sized to its content, with a hidden title bar.
        case panel
        /// A resizable window whose toolbar and title come from SwiftUI.
        case main(size: NSSize, minimum: NSSize)
    }

    convenience init<Content: View>(title: String, chrome: Chrome, @ViewBuilder content: () -> Content) {
        let controller = NSHostingController(rootView: content())
        switch chrome {
        case .panel:
            controller.sizingOptions = [.preferredContentSize]
        case .main:
            controller.sizingOptions = []
            controller.sceneBridgingOptions = [.toolbars, .title]
        }
        self.init(contentViewController: controller)
        self.title = title
        isReleasedWhenClosed = false
        delegate = self
        switch chrome {
        case .panel:
            styleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
            titleVisibility = .hidden
            titlebarAppearsTransparent = true
            isMovableByWindowBackground = true
            setContentSize(controller.view.fittingSize)
        case .main(let size, let minimum):
            styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            toolbarStyle = .unified
            setContentSize(size)
            contentMinSize = minimum
        }
        center()
    }

    func show() {
        makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) { onClose?() }
}

/// The window that downloads and installs Roblox.
@MainActor
enum InstallWindow {
    private static var window: HostingWindow?

    static func show(model: AppModel) {
        if let window { return window.show() }
        guard !model.launcher.isBusy, !RobloxProcesses.isPlayerRunning() else {
            Task { await Dialog.show("Close Roblox first", "Roblox can't be replaced while it is running.", style: .warning) }
            return
        }
        let installation = Installation(model: model)
        let created = HostingWindow(title: "Install Roblox", chrome: .panel) {
            InstallView(installation: installation) { window?.close() }
        }
        // Closing the window cancels the download.
        created.onClose = {
            installation.cancel()
            window = nil
        }
        window = created
        created.show()
        installation.start()
    }
}
