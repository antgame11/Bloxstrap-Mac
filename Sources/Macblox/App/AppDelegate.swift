import AppKit
import MacbloxCore
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private var model: AppModel!
    private var launchWindow: HostingWindow?
    private var settingsWindow: HostingWindow?
    private var onboardingWindow: HostingWindow?
    private var pendingLinks: [String] = []
    private var finishedLaunching = false
    private var settingsOpen = false
    /// True when the app was opened only to handle a link, so it quits when Roblox does.
    private var headless = false
    /// True while the launcher has closed itself to leave Roblox on screen.
    private var steppedAside = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        model = AppModel()
        Log.shared.startFileLogging(in: model.paths.logsDir)
        Log.info("\(AppInfo.name) \(AppInfo.version) starting", "App")
        model.openSettings = { [weak self] page in self?.showSettings(page: page) }
        model.showAbout = { [weak self] in self?.showAbout() }
        NSApp.mainMenu = buildMenu()
        model.applyAppearance()
        model.applyIcon()
        model.recoverInterruptedSession()
        model.launcher.onRobloxOpened = { [weak self] in self?.stepAside() }
        model.launcher.onFinish = { [weak self] opened in self?.sessionFinished(robloxOpened: opened) }
        finishedLaunching = true
        // A new user is asked during setup first.
        if model.settings[Settings.onboardingCompleted] {
            Task { await model.claimRobloxLinks() }
        }

        if let link = CommandLine.arguments.first(where: { $0.hasPrefix("--deeplink=") }) {
            pendingLinks.append(String(link.dropFirst("--deeplink=".count)))
        }
        if let link = pendingLinks.last {
            pendingLinks.removeAll()
            headless = true
            handle(link)
        } else if !model.settings[Settings.onboardingCompleted] {
            showOnboarding()
        } else {
            showLaunchWindow()
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        let links = urls.map(\.absoluteString)
        if finishedLaunching {
            links.last.map(handle)
        } else {
            pendingLinks += links
        }
    }

    private func handle(_ link: String) {
        let lower = link.lowercased()
        if lower.hasPrefix("\(AppInfo.urlScheme):") {
            // The only action offered to other apps is a plain launch.
            if lower.hasPrefix("\(AppInfo.urlScheme)://launch") { model.launcher.launch(checkFlags: false) }
        } else if lower.hasPrefix("roblox:") || lower.hasPrefix("roblox-player:") {
            // A leading dash would be read as an option by `open`.
            model.launcher.launch(url: link, checkFlags: false)
        }
    }

    /// Closes the launcher's windows and Dock icon. The process stays until Roblox exits,
    /// to track activity and put Roblox's files back.
    private func stepAside() {
        steppedAside = true
        settingsOpen = false
        NSApp.windows.forEach { $0.orderOut(nil) }
        NSApp.setActivationPolicy(.accessory)
    }

    private func comeForward() {
        steppedAside = false
        NSApp.setActivationPolicy(.regular)
    }

    private func sessionFinished(robloxOpened: Bool) {
        if steppedAside && robloxOpened {
            Task {
                // Time for any last notification to be handed to the system.
                try? await Task.sleep(for: .seconds(1))
                if steppedAside && !model.launcher.isBusy { NSApp.terminate(nil) }
            }
            return
        }
        model.refresh()
        if headless && !NSApp.windows.contains(where: \.isVisible) {
            NSApp.terminate(nil)
        } else if settingsOpen {
            showSettings()
        } else {
            showLaunchWindow()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !(model?.launcher.isBusy ?? false)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows && model.launcher.state != .launching {
            headless = false
            showLaunchWindow()
        }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // "Exit when Roblox closes" ends the session before terminating, so it never prompts.
        // With the launcher out of sight there is nobody to ask, and logging out mustn't be held up.
        guard let model, model.launcher.isBusy, !steppedAside else {
            model?.discord.stop()
            return .terminateNow
        }
        Task {
            if model.launcher.state == .running {
                let quit = await Dialog.confirm(
                    "Roblox is still running",
                    "Quitting stops activity tracking. Modified Roblox files are restored the next time \(AppInfo.name) starts.",
                    action: "Quit Anyway")
                if !quit { return sender.reply(toApplicationShouldTerminate: false) }
            } else {
                model.launcher.stop()
                // Give the session a moment to restore Roblox's files.
                for _ in 0..<50 where model.launcher.isBusy { try? await Task.sleep(for: .milliseconds(100)) }
            }
            model.discord.stop()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    // MARK: - Windows

    private func showOnboarding() {
        comeForward()
        let window = HostingWindow(title: "\(AppInfo.name) Setup", chrome: .panel) {
            OnboardingView(model: model) { [weak self] openAccount in
                self?.finishOnboarding(openAccount: openAccount)
            }
        }
        window.onClose = { [weak self] in self?.finishOnboarding(openAccount: false) }
        onboardingWindow = window
        window.show()
    }

    private func finishOnboarding(openAccount: Bool) {
        guard let window = onboardingWindow else { return }
        onboardingWindow = nil
        model.settings[Settings.onboardingCompleted] = true
        Task { await model.claimRobloxLinks() }
        // The next window opens first so closing this one doesn't count as the last window.
        if openAccount { showSettings(page: .account) } else { showLaunchWindow() }
        window.orderOut(nil)
    }

    func showLaunchWindow() {
        comeForward()
        if launchWindow == nil {
            launchWindow = HostingWindow(title: AppInfo.name, chrome: .panel) { LaunchView(model: model) }
        }
        model.refresh()
        launchWindow?.show()
    }

    func showSettings(page: SettingsPage? = nil) {
        comeForward()
        headless = false
        settingsOpen = true
        if let page {
            model.path = []
            model.page = page
        }
        if settingsWindow == nil {
            let window = HostingWindow(title: "Settings", chrome: .main(size: NSSize(width: 860, height: 640),
                                                                         minimum: NSSize(width: 760, height: 480))) {
                SettingsView(model: model) { [weak self] in self?.settingsWindow?.performClose(nil) }
            }
            window.onClose = { [weak self] in self?.settingsOpen = false }
            window.setFrameAutosaveName("Settings")
            settingsWindow = window
        }
        model.refresh()
        settingsWindow?.show()
        launchWindow?.orderOut(nil)
    }

    private func showAbout() {
        comeForward()
        let body: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize), .foregroundColor: NSColor.labelColor,
        ]
        let credits = NSMutableAttributedString()
        func text(_ value: String, link: URL? = nil) {
            var attributes = body
            if let link { attributes[.link] = link }
            credits.append(NSAttributedString(string: value, attributes: attributes))
        }
        text("An unofficial macOS launcher for Roblox, using the Bloxstrap name and logo. Rewritten in Swift from ")
        text("AppleBlox", link: AppInfo.upstreamURL)
        text(". Not made, endorsed or supported by the Bloxstrap or AppleBlox projects, or by Roblox Corporation.\n\nAppleBlox credits: OrigamingWasTaken, Satalights, allFiction, TrisecTroop, n.u.g, atomic, BakaTheSussy, typeofnull and abyzal. Name and logo from ")
        text("Bloxstrap", link: URL(string: "https://github.com/bloxstraplabs/bloxstrap"))
        text(". Server region data from ")
        text("RoValra", link: URL(string: "https://www.rovalra.com/"))
        text(". Virtual display from AppleBlox/virtualdisplay, using declarations by Khaos Tian.\n\nLicensed under the GNU General Public License v3.0.")
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: AppInfo.name, .applicationVersion: AppInfo.version, .version: "",
            .applicationIcon: NSApp.applicationIconImage ?? Assets.appIcon, .credits: credits,
        ])
    }

    // MARK: - Menu

    @objc private func openAbout() { showAbout() }
    @objc private func openSettings() { showSettings() }
    @objc private func openPage(_ item: NSMenuItem) {
        if let page = item.representedObject as? SettingsPage { showSettings(page: page) }
    }
    @objc private func exportDebugBundle() { model.exportDebugBundle() }
    @objc private func installRoblox() { InstallWindow.show(model: model) }
    @objc private func launchRoblox() { model.launcher.launch() }
    @objc private func quitRoblox() { model.launcher.stop() }
    @objc private func openDocumentation() { NSWorkspace.shared.open(AppInfo.documentationURL) }
    @objc private func openCommunity() { NSWorkspace.shared.open(AppInfo.discordInviteURL) }
    @objc private func openLicense() {
        if let url = Assets.url("Licenses/GPL-3.0.txt") { NSWorkspace.shared.open(url) }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(launchRoblox): return model.launcher.state == .idle
        case #selector(quitRoblox): return model.launcher.isBusy
        default: return true
        }
    }

    private func buildMenu() -> NSMenu {
        let main = NSMenu()
        func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
            let menu = NSMenu(title: title)
            items.forEach(menu.addItem)
            let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            holder.submenu = menu
            main.addItem(holder)
            return menu
        }
        func item(_ title: String, _ action: Selector?, _ key: String = "", mine: Bool = false) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            if mine { item.target = self }
            return item
        }
        let redo = item("Redo", Selector(("redo:")), "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        let hideOthers = item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]

        _ = submenu(AppInfo.name, [
            item("About \(AppInfo.name)", #selector(openAbout), mine: true), .separator(),
            item("Settings…", #selector(openSettings), ",", mine: true), .separator(),
            item("Hide \(AppInfo.name)", #selector(NSApplication.hide(_:)), "h"), hideOthers,
            item("Show All", #selector(NSApplication.unhideAllApplications(_:))), .separator(),
            item("Quit \(AppInfo.name)", #selector(NSApplication.terminate(_:)), "q"),
        ])
        _ = submenu("File", [
            item("Export Debug Bundle…", #selector(exportDebugBundle), "p", mine: true), .separator(),
            item("Close Window", #selector(NSWindow.performClose(_:)), "w"),
        ])
        _ = submenu("Edit", [
            item("Undo", Selector(("undo:")), "z"), redo, .separator(),
            item("Cut", #selector(NSText.cut(_:)), "x"), item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"), item("Select All", #selector(NSText.selectAll(_:)), "a"),
        ])
        let pages = SettingsPage.allCases.enumerated().map { index, page in
            let entry = item(page.title, #selector(openPage(_:)), "\(index + 1)", mine: true)
            entry.representedObject = page
            return entry
        }
        _ = submenu("View", pages)
        _ = submenu("Roblox", [
            item("Launch Roblox", #selector(launchRoblox), "l", mine: true),
            item("Close Roblox", #selector(quitRoblox), mine: true), .separator(),
            item("Install or Update Roblox…", #selector(installRoblox), "r", mine: true),
        ])
        NSApp.windowsMenu = submenu("Window", [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            item("Zoom", #selector(NSWindow.performZoom(_:))),
        ])
        NSApp.helpMenu = submenu("Help", [
            item("\(AppInfo.name) Documentation", #selector(openDocumentation), "?", mine: true),
            item("AppleBlox Community", #selector(openCommunity), mine: true),
            item("License", #selector(openLicense), mine: true),
        ])
        return main
    }
}
