import MacbloxCore
import SwiftUI

struct GeneralPage: View {
    let model: AppModel

    @State private var exporting = false
    @State private var includeConfig = true
    @State private var includeLogs = true
    @State private var confirmingReset = false
    @State private var resetText = ""

    var body: some View {
        PageScaffold(title: AppInfo.name, message: "Configure options related to \(AppInfo.name) itself.") {
            ToggleCard("Notification sounds", "Play a sound with every notification.",
                       isOn: model.binding(Settings.notificationSounds))
            ToggleCard("Use alternative notifications",
                       "Show notifications with AppleScript. Less detailed, but works better for some people.",
                       isOn: model.binding(Settings.alternativeNotifications))

            SectionTitle("Support")
            CardColumns {
                ActionCard("Copy debug report", "A summary for bug reports.", symbol: "doc.on.clipboard") {
                    copyToClipboard(model.debugReport)
                    model.show("Debug report copied")
                }
                ActionCard("Export data", "Configuration and logs, zipped.", symbol: "archivebox") {
                    exporting = true
                }
            }
            CardColumns {
                ActionCard("View logs", symbol: "doc.text.magnifyingglass") {
                    NSWorkspace.shared.open(model.paths.logsDir)
                }
                ActionCard("\(AppInfo.name) folder", symbol: "folder") {
                    NSWorkspace.shared.open(model.paths.dataDir)
                }
                ActionCard("Roblox folder", symbol: "shippingbox") {
                    if let app = model.roblox.path {
                        NSWorkspace.shared.open(app.appendingPathComponent("Contents"))
                    } else {
                        Dialog.error(RobloxError.notInstalled)
                    }
                }
            }
            if model.canImportFromAppleBlox {
                ActionCard("Import from AppleBlox",
                           "Copy settings, flag profiles, mods and themes. Accounts need to be added again.",
                           symbol: "square.and.arrow.down") {
                    Task {
                        if await Dialog.confirm("Import from AppleBlox?", "Settings and files with the same name will be replaced.",
                                                action: "Import") {
                            model.importFromAppleBlox()
                        }
                    }
                }
            }

            SectionTitle("Reset")
            OptionCard("Reset \(AppInfo.name)", "Removes keychain entries, settings, mods and cache.") {
                Button("Reset…", role: .destructive) {
                    resetText = ""
                    confirmingReset = true
                }
                .glassButton()
            }
        }
        .sheet(isPresented: $exporting) { exportSheet }
        .alert("Reset \(AppInfo.name)?", isPresented: $confirmingReset) {
            TextField("Type RESET to confirm", text: $resetText)
            Button("Erase Everything", role: .destructive) {
                if resetText == "RESET" {
                    Task { await model.reset() }
                } else {
                    model.show("Nothing was erased", "Type RESET exactly to confirm.",
                               symbol: "exclamationmark.triangle.fill", color: .orange)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This permanently deletes Roblox cookies in the keychain, settings, installed mods and backups, cache, logs and themes. Type RESET to confirm.")
        }
    }

    private var exportSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Export a debug bundle").font(.headline)
            Text("Only share it with someone who is helping you. Accounts are never included.")
                .foregroundStyle(.secondary)
            Toggle("Include configuration", isOn: $includeConfig)
            Toggle("Include logs", isOn: $includeLogs)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { exporting = false }
                    .keyboardShortcut(.cancelAction)
                Button("Export…") {
                    exporting = false
                    DispatchQueue.main.async {
                        model.exportDebugBundle(includeConfig: includeConfig, includeLogs: includeLogs)
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!includeConfig && !includeLogs)
            }
        }
        .padding(20)
        .frame(width: 380)
    }
}

struct BootstrapperPage: View {
    let model: AppModel

    var body: some View {
        let _ = model.revision
        let path = model.roblox.path

        PageScaffold(title: "Bootstrapper", message: "Configure what \(AppInfo.name) should do when launching Roblox.") {
            ToggleCard("Update Roblox in the background",
                       "Keeps Roblox up to date every 10 minutes, without either app being open.",
                       isOn: model.applied(Settings.backgroundUpdates) { try model.setBackgroundUpdates($0) })
            ToggleCard("Delegate launching to \(AppInfo.name)",
                       "Open links from the Roblox website here first, so your settings are applied.",
                       isOn: model.applied(Settings.delegateLaunching) { try await model.setDelegation($0) })
            ToggleCard("Disable desktop app", "Close Roblox when you leave a game instead of returning to its home screen.",
                       isOn: model.binding(Settings.disableDesktopApp))
            ToggleCard("Return to website", "Open roblox.com when you close Roblox.",
                       isOn: model.binding(Settings.returnToWebsite))

            SectionTitle("Roblox Installation")
            OptionCard(path == nil ? "Roblox was not found" : "Roblox", status(path)) {
                HStack {
                    Button("Choose…", action: choose)
                    Button("Detect") {
                        model.roblox.refresh()
                        model.refresh()
                    }
                    if model.roblox.isCustom {
                        Button("Clear") {
                            model.roblox.clearCustomPath()
                            model.refresh()
                        }
                    }
                }
                .glassButton()
            }
            ActionCard(path == nil ? "Install Roblox" : "Reinstall or update Roblox",
                       "Downloads the latest Roblox Player from Roblox's servers.", symbol: "arrow.down.circle") {
                InstallWindow.show(model: model)
            }
            ToggleCard("Debug entitlements",
                       "Checks Roblox at every launch and adds them if missing, so debuggers can attach. Loosens its protection.",
                       isOn: model.applied(Settings.setEntitlements) { try await model.setEntitlements($0) })

            SectionTitle("Multiple Instances")
            InfoBanner(title: "Unstable feature ahead",
                       message: "Multi-instance isn't considered stable and may not work at all. Instances could close abruptly or fail to launch.")
            CardColumns {
                ActionCard("Enable multi-instance", "Closes Roblox, then patches its lock.",
                           symbol: "square.on.square", action: enableMultiInstance)
                ActionCard("New instance", "Opens another Roblox window.", symbol: "plus.rectangle.on.rectangle") {
                    guard let app = model.roblox.path else { return Dialog.error(RobloxError.notInstalled) }
                    model.attempt("Couldn't open a new instance") { try RobloxProcesses.openNewInstance(app: app) }
                }
            }
            ActionCard("Close all Roblox windows", "Force closes every Roblox Player.", symbol: "xmark.circle") {
                Task {
                    guard await Dialog.confirm("Close all Roblox windows?", "All unsaved progress will be lost.",
                                               action: "Close All", destructive: true) else { return }
                    model.launcher.stop()
                    RobloxProcesses.killAll()
                    model.show("All Roblox instances closed")
                }
            }
        }
    }

    private func status(_ path: URL?) -> String {
        guard let path else { return "Install it, or choose where it is." }
        let version = RobloxLocator.version(of: path).map { " · version \($0)" } ?? ""
        return path.path + version + (model.roblox.isCustom ? " · chosen by you" : "")
    }

    private func choose() {
        guard let url = FilePanel.open("Select Roblox.app", types: ["app"],
                                       directory: URL(fileURLWithPath: "/Applications")) else { return }
        model.attempt("Couldn't use that app") { try model.roblox.setCustomPath(url) }
    }

    private func enableMultiInstance() {
        guard let app = model.roblox.path else { return Dialog.error(RobloxError.notInstalled) }
        Task {
            if RobloxProcesses.isPlayerRunning() {
                guard await Dialog.confirm("Close Roblox?", "All unsaved progress will be lost.",
                                           action: "Close Roblox", destructive: true) else { return }
            }
            do {
                try await RobloxProcesses.enableMultiInstance(app: app)
                model.show("Multi-instance enabled", "You can now open another instance.")
            } catch {
                Dialog.error(error)
            }
        }
    }
}

struct IntegrationsPage: View {
    let model: AppModel

    var body: some View {
        let rpc = model.value(Settings.rpcEnabled)
        let activity = model.value(Settings.rpcActivity)
        let sdk = model.value(Settings.sdkEnabled)

        PageScaffold(title: "Integrations", message: "Configure additional functionality to go alongside Roblox.") {
            SectionTitle("Activity Tracking")
            ToggleCard("Query server location",
                       "Get a notification saying where the server you joined is. Addresses are looked up with ipinfo.io.",
                       isOn: model.binding(Settings.notifyServerLocation), help: URL(string: "https://ipinfo.io"))

            SectionTitle("Discord Rich Presence", note: "Needs the Discord desktop app to be running.")
            ToggleCard("Enable Rich Presence", "Show your Roblox activity on your Discord profile.",
                       isOn: model.binding(Settings.rpcEnabled))
            ToggleCard("Show game activity", "The game you're playing will be shown on your profile.",
                       isOn: model.binding(Settings.rpcActivity))
                .disabled(!rpc)
            ToggleCard("Show play time", "Displays how long you've been playing.", isOn: model.binding(Settings.rpcTime))
                .disabled(!rpc)
            ToggleCard("Allow activity joining", "Adds a button so other people can join the server you're in.",
                       isOn: model.binding(Settings.rpcJoining))
                .disabled(!rpc || !activity)

            SectionTitle("Bloxstrap SDK", note: "Lets games that support Bloxstrap customise what you see.")
            ToggleCard("Enable SDK", "Compatibility with the Bloxstrap SDK for game developers.",
                       isOn: model.binding(Settings.sdkEnabled))
            ToggleCard("Discord presence control", "Allow games to customise your Discord presence.",
                       isOn: model.binding(Settings.sdkRPC))
                .disabled(!sdk || !rpc)
        }
    }
}

struct EnginePage: View {
    let model: AppModel

    var body: some View {
        let separate = model.value(Settings.qualityDistanceToggle)
        let quality = model.value(Settings.qualityDistance)

        PageScaffold(title: "Engine Settings", message: "Control how specific Roblox engine parameters and features are configured.") {
            ActionCard("Fast Flag Editor", "Manage your own flag profiles. Use with caution.", symbol: "slider.horizontal.3") {
                model.path = [.flagEditor]
            }
            InfoBanner(title: "Roblox only accepts allowlisted fast flags",
                       message: "Many former presets, such as frame rate caps and lighting technology, can no longer be changed.")

            SectionTitle("Rendering")
            ToggleCard("Remove frame rate limit",
                       "Creates a 240 Hz virtual display so Roblox can render above your monitor's refresh rate.",
                       isOn: model.binding(Settings.fpsCapRemoval))
            OptionCard("Graphics API", "The rendering backend.") {
                Picker("Graphics API", selection: model.binding(Settings.graphicsAPI)) {
                    ForEach(Settings.graphicsAPIOptions, id: \.value) { Text($0.label).tag($0.value) }
                }
                .labelsHidden()
                .frame(width: 180)
            }
            ToggleCard("Fix display scaling", "Render at full resolution when using fractional scaling.",
                       isOn: model.binding(Settings.fractionalScalingFix))

            SectionTitle("Quality")
            ToggleCard("Separate quality and render distance",
                       "Set graphics quality below; render distance stays controlled in-game.",
                       isOn: model.binding(Settings.qualityDistanceToggle),
                       warning: "Some games load objects in older ways and become unplayable with quality set to 1.")
            OptionCard("Graphics quality", "Base quality level.") {
                HStack {
                    Slider(value: Binding {
                        Double(quality)
                    } set: {
                        model.binding(Settings.qualityDistance).wrappedValue = Int($0.rounded())
                    }, in: 1...21)
                    .frame(width: 200)
                    .accessibilityLabel("Graphics quality")
                    Text("\(quality)").monospacedDigit().frame(width: 24, alignment: .trailing)
                }
            }
            .disabled(!separate)
            ToggleCard("Reduce level of detail", "Less detail on distant objects.",
                       isOn: model.binding(Settings.levelOfDetail))
            ToggleCard("Debug sky", "Replace the skybox with a plain grey sky.", isOn: model.binding(Settings.debugSky))
        }
    }
}

struct ShortcutsPage: View {
    let model: AppModel

    var body: some View {
        let _ = model.revision
        let address = "\(AppInfo.urlScheme)://launch"

        PageScaffold(title: "Shortcuts", message: "Configure how \(AppInfo.name) can be readily launched.") {
            SectionTitle("General", note: "A small “Play Roblox” app that launches Roblox through \(AppInfo.name).")
            CardColumns {
                shortcut("Desktop", model.paths.homeDir.appendingPathComponent("Desktop"))
                shortcut("Applications folder", model.paths.homeDir.appendingPathComponent("Applications"))
            }
            ActionCard("Create a shortcut somewhere else", "Choose any folder.", symbol: "folder.badge.plus") {
                guard let folder = FilePanel.open("Where should the shortcut be created?", folders: true) else { return }
                model.attempt("Couldn't create the shortcut") {
                    let app = try LaunchShortcut.create(in: folder, icon: Assets.url("Play.icns"))
                    NSWorkspace.shared.activateFileViewerSelecting([app])
                }
            }

            SectionTitle("Links")
            OptionCard("Launch link", "Open \(address) from scripts or other launchers.") {
                Button("Copy") {
                    copyToClipboard(address)
                    model.show("Link copied")
                }
                .glassButton()
            }
        }
    }

    private func shortcut(_ title: String, _ folder: URL) -> some View {
        ToggleCard(title, isOn: Binding {
            LaunchShortcut.exists(in: folder)
        } set: { wanted in
            model.attempt("Couldn't change the shortcut") {
                if wanted {
                    try Files.createDirectory(folder)
                    _ = try LaunchShortcut.create(in: folder, icon: Assets.url("Play.icns"))
                } else {
                    try LaunchShortcut.remove(from: folder)
                }
            }
        })
    }
}
