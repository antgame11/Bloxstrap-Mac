import AppKit
import MacbloxCore
import Observation
import SwiftUI

struct ToastMessage: Equatable, Identifiable {
    let id = UUID()
    var title: String
    var detail: String?
    var symbol = "checkmark.circle.fill"
    var color = Color.green
}

/// The services shared by every view, and the state that redraws them.
@MainActor
@Observable
final class AppModel {
    @ObservationIgnored let paths: AppPaths
    @ObservationIgnored let settings: SettingsStore
    @ObservationIgnored let profiles: FlagProfileStore
    @ObservationIgnored let mods: ModManager
    @ObservationIgnored let roblox: RobloxPathManager
    @ObservationIgnored let api = RobloxAPI()
    @ObservationIgnored let accounts: AccountManager
    @ObservationIgnored let rovalra: RoValra
    @ObservationIgnored let themes: ThemeLibrary
    @ObservationIgnored let installer = RobloxInstaller()
    @ObservationIgnored let updater: BackgroundUpdater
    @ObservationIgnored let discord = DiscordClient()
    @ObservationIgnored let notifier: Notifier
    let launcher = LaunchCoordinator()

    /// Changes whenever something on disk that views display has changed.
    private(set) var revision = 0
    var page: SettingsPage = .integrations
    var path: [SettingsRoute] = []
    var toast: ToastMessage?
    /// Switches whose change is still being applied, so they show the requested position.
    private var pending: [String: Bool] = [:]

    @ObservationIgnored var openSettings: (SettingsPage?) -> Void = { _ in }
    @ObservationIgnored var showAbout: () -> Void = {}

    init(paths: AppPaths = .standard()) {
        self.paths = paths
        do { try paths.ensureDirectories() } catch { Log.error("Couldn't create data folders: \(error)", "App") }
        settings = SettingsStore(directory: paths.configDir)
        profiles = FlagProfileStore(paths: paths)
        mods = ModManager(paths: paths, settings: settings)
        roblox = RobloxPathManager(settings: settings, paths: paths)
        accounts = AccountManager(paths: paths)
        rovalra = RoValra(paths: paths)
        themes = ThemeLibrary(paths: paths)
        updater = BackgroundUpdater(homeDir: paths.homeDir)
        notifier = Notifier(settings: settings)
        launcher.model = self
        settings.onChange = { [weak self] in
            DispatchQueue.main.async { self?.refresh() }
        }
    }

    /// Redraws views that read settings or files.
    func refresh() { revision += 1 }

    func value<Value>(_ setting: Setting<Value>) -> Value {
        _ = revision
        return settings[setting]
    }

    /// A binding that saves as soon as it changes.
    func binding<Value>(_ setting: Setting<Value>, onChange: (() -> Void)? = nil) -> Binding<Value> {
        Binding {
            self.value(setting)
        } set: { newValue in
            self.settings[setting] = newValue
            self.refresh()
            onChange?()
        }
    }

    /// A switch whose change has to succeed before it sticks.
    func applied(_ setting: Setting<Bool>, apply: @escaping @MainActor (Bool) async throws -> Void) -> Binding<Bool> {
        Binding {
            self.pending[setting.path] ?? self.value(setting)
        } set: { newValue in
            self.pending[setting.path] = newValue
            Task {
                do { try await apply(newValue) } catch { Dialog.error(error, title: "Couldn't change that setting") }
                self.pending[setting.path] = nil
                self.refresh()
            }
        }
    }

    func show(_ title: String, _ detail: String? = nil, symbol: String = "checkmark.circle.fill", color: Color = .green) {
        toast = ToastMessage(title: title, detail: detail, symbol: symbol, color: color)
    }

    /// Runs work that may fail, reporting failures, then redraws.
    func attempt(_ title: String, _ work: () throws -> Void) {
        do { try work() } catch { Dialog.error(error, title: title) }
        refresh()
    }

    // MARK: - Settings with side effects

    func applyAppearance() {
        switch settings[Settings.appearanceMode] {
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        default: NSApp.appearance = nil
        }
    }

    func applyIcon() {
        if let path = settings[Settings.selectedIcon], let image = NSImage(contentsOfFile: path) {
            NSApp.applicationIconImage = image
        } else {
            NSApp.applicationIconImage = Assets.appIcon
        }
    }

    /// Changes the icon in the Dock and, for the packaged app, in Finder.
    func chooseIcon(_ path: String?) {
        settings[Settings.selectedIcon] = path
        applyIcon()
        refresh()
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        NSWorkspace.shared.setIcon(path.flatMap(NSImage.init(contentsOfFile:)), forFile: Bundle.main.bundlePath, options: [])
    }

    func setDelegation(_ enabled: Bool) async throws {
        try await LaunchDelegation.set(delegated: enabled, robloxApp: roblox.path)
        settings[Settings.delegateLaunching] = enabled
    }

    /// Takes over Roblox's web links when the user wants that and another app has them,
    /// as happens on first use or after Roblox is reinstalled.
    func claimRobloxLinks() async {
        guard settings[Settings.delegateLaunching], Bundle.main.bundleURL.pathExtension == "app",
              !LaunchDelegation.isDelegated() else { return }
        do {
            try await LaunchDelegation.set(delegated: true, robloxApp: roblox.path)
            Log.info("Now opening Roblox links", "App")
        } catch {
            Log.warn("Couldn't take over Roblox links: \(error.localizedDescription)", "App")
        }
    }

    /// Asks before switching on, since it weakens Roblox's protection, then signs Roblox right away
    /// if it isn't in use. Otherwise the next launch does it.
    func setEntitlements(_ enabled: Bool) async throws {
        guard enabled else {
            settings[Settings.setEntitlements] = false
            return
        }
        let choice = await Dialog.show(
            "Enable debug entitlements?",
            """
            Roblox will be re-signed on this Mac, replacing its current signature.

            This loosens its protection: other programs on your Mac could attach to Roblox, read its memory \
            (including your login) and change it. Changing the game that way can get your account banned. \
            macOS may ask for camera and microphone access again.

            Switching this off later doesn't undo it. Reinstall Roblox for that.
            """,
            style: .warning, detail: RobloxEntitlements.keys.joined(separator: "\n"),
            buttons: [.init("Enable", destructive: true), .init("Cancel")])
        guard choice == 0 else { return }
        settings[Settings.setEntitlements] = true

        guard !launcher.isBusy, !RobloxProcesses.isPlayerRunning(), let app = roblox.path else {
            show("Debug entitlements apply at the next launch")
            return
        }
        recoverInterruptedSession()
        let signed = try await Task.detached { try RobloxEntitlements.ensure(on: app) }.value
        show(signed ? "Debug entitlements enabled" : "Roblox already has these entitlements")
    }

    func setBackgroundUpdates(_ enabled: Bool) throws {
        if enabled {
            guard Bundle.main.bundleURL.pathExtension == "app", let executable = Bundle.main.executableURL else {
                throw ModError(message: "Background updates need the packaged app.")
            }
            try updater.install(executable: executable)
        } else {
            try updater.uninstall()
        }
        settings[Settings.backgroundUpdates] = enabled
    }

    /// Regenerates the tinted icon fonts, switching the feature off again if that fails.
    func refreshIconColor() {
        do {
            if settings[Settings.iconColorEnabled] {
                guard let app = roblox.path else { throw RobloxError.notInstalled }
                try mods.generateIconColor(settings[Settings.iconColor], from: app)
            } else {
                try mods.removeIconColorCache()
            }
        } catch {
            settings[Settings.iconColorEnabled] = false
            Dialog.error(error, title: "Couldn't colour the icons")
        }
        refresh()
    }

    /// Puts back Roblox files left modified by a session that never finished.
    func recoverInterruptedSession() {
        guard let app = roblox.path, mods.hasResourcesBackup || Files.exists(paths.iconColorBackupDir),
              !RobloxProcesses.isPlayerRunning() else { return }
        do {
            try mods.restoreResources(of: app)
            try mods.restoreIconFonts(of: app)
        } catch {
            Log.error("Couldn't restore Roblox files: \(error.localizedDescription)", "App")
        }
    }

    // MARK: - Maintenance

    var canImportFromAppleBlox: Bool { AppleBloxImporter.isAvailable(homeDir: paths.homeDir) }

    func importFromAppleBlox() {
        attempt("Import failed") {
            try AppleBloxImporter.importData(from: AppleBloxImporter.source(homeDir: paths.homeDir), to: paths)
            settings.reload()
            applyAppearance()
            show("Imported from AppleBlox")
        }
    }

    var debugReport: String {
        let displays = NSScreen.screens.map {
            "\(Int($0.frame.width))x\(Int($0.frame.height)) @\(Int($0.backingScaleFactor))x"
        }
        return Diagnostics.report(settings: settings, robloxApp: roblox.path, displays: displays)
    }

    func exportDebugBundle(includeConfig: Bool = true, includeLogs: Bool = true) {
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let name = "\(AppInfo.name.lowercased())config-\(AppInfo.version)-\(stamp.string(from: Date())).zip"
        guard let destination = FilePanel.save("Export a debug bundle", name: name) else { return }
        attempt("Export failed") {
            try Diagnostics.export(to: destination, paths: paths, report: debugReport,
                                   includeConfig: includeConfig, includeLogs: includeLogs)
            NSWorkspace.shared.activateFileViewerSelecting([destination])
        }
    }

    /// Erases everything the app stored, then quits.
    func reset() async {
        guard !launcher.isBusy else {
            await Dialog.show("Close Roblox first", "Reset isn't available while Roblox is running.", style: .warning)
            return
        }
        do {
            recoverInterruptedSession()
            if updater.isInstalled { try updater.uninstall() }
            await accounts.grantKeychainConsent()
            try await accounts.removeAll()
            try DataReset.eraseData(paths: paths)
            exit(0)
        } catch {
            Dialog.error(error, title: "Reset failed")
        }
    }
}
