import AppKit
import MacbloxCore
import SwiftUI

/// The borderless panel holding the bootstrapper: the glass view, or a custom Bloxstrap theme.
final class BootstrapperWindow: NSPanel {
    private var themeView: ThemeView?
    private let state = BootstrapperState()

    init(themes: ThemeLibrary, icon: NSImage?, onCancel: @escaping () -> Void) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isMovableByWindowBackground = true
        isOpaque = false
        backgroundColor = .clear
        hidesOnDeactivate = false
        level = .floating
        title = AppInfo.name

        if let active = themes.activeTheme() {
            // Themes are authored against a 1080p screen, so they keep the same share of this one.
            let screen = NSScreen.main?.frame.size ?? NSSize(width: 1920, height: 1080)
            let scale = min(screen.width / 1920, screen.height / 1080,
                            screen.width * 0.95 / active.theme.width, screen.height * 0.95 / active.theme.height)
            let size = NSSize(width: (active.theme.width * scale).rounded(), height: (active.theme.height * scale).rounded())
            let view = ThemeView(theme: active.theme, assets: active.assets)
            view.onCancel = onCancel
            view.frame = NSRect(origin: .zero, size: size)
            setContentSize(size)
            contentView = view
            themeView = view
            hasShadow = true
        } else {
            let view = NSHostingView(rootView: BootstrapperView(state: state, icon: icon ?? Assets.appIcon, onCancel: onCancel))
            setContentSize(view.fittingSize)
            contentView = view
            // The glass casts its own shadow.
            hasShadow = false
        }
    }

    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) {}

    func update(message: String, fraction: Double) {
        themeView?.statusText = message
        themeView?.progress = fraction
        state.message = message
        state.fraction = fraction
    }

    func show() {
        center()
        makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
