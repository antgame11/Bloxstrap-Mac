import AppKit
import MacbloxCore
import Observation

/// Runs launch sessions and connects them to the bootstrapper window.
@MainActor
@Observable
final class LaunchCoordinator {
    enum State { case idle, launching, running }

    @ObservationIgnored unowned var model: AppModel!
    private(set) var state = State.idle
    @ObservationIgnored private var session: LaunchSession?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var bootstrapper: BootstrapperWindow?
    /// A link to open as soon as the current session has ended.
    @ObservationIgnored private var replacement: String?
    @ObservationIgnored private var windowOpened = false
    /// Called when Roblox's window appears.
    @ObservationIgnored var onRobloxOpened: (() -> Void)?
    /// Called after every session, successful or not.
    @ObservationIgnored var onFinish: ((_ robloxOpened: Bool) -> Void)?

    var isBusy: Bool { state != .idle }

    /// Starts Roblox, optionally with a link to join.
    func launch(url: String? = nil, checkFlags: Bool = true) {
        guard state == .idle else {
            if let url {
                // A new link while Roblox is open ends the current session first.
                replacement = url
                endSession()
            } else {
                Task { await Dialog.show("Already running", "A Roblox session started by \(AppInfo.name) is already active.") }
            }
            return
        }
        state = .launching
        task = Task { await run(url: url, checkFlags: checkFlags) }
    }

    func stop() {
        replacement = nil
        endSession()
    }

    private func endSession() {
        if state == .launching { task?.cancel() }
        session?.stop()
    }

    private func run(url: String?, checkFlags: Bool) async {
        windowOpened = false
        do {
            let bootstrapper = BootstrapperWindow(themes: model.themes, icon: NSApp.applicationIconImage) { [weak self] in self?.stop() }
            self.bootstrapper = bootstrapper
            NSApp.windows.filter { $0 !== bootstrapper }.forEach { $0.orderOut(nil) }
            bootstrapper.show()

            let session = LaunchSession(dependencies: dependencies(), delegate: SessionBridge(coordinator: self),
                                        options: LaunchOptions(url: url, checkFlags: checkFlags))
            self.session = session
            try await session.run()
        } catch is CancellationError {
            Log.info("Launch cancelled", "Launch")
        } catch {
            closeBootstrapper()
            if case RobloxError.notInstalled = error {
                let choice = await Dialog.show(
                    "Roblox not found", "\(AppInfo.name) couldn't find Roblox on this Mac.", style: .warning,
                    buttons: [.init("Install Roblox"), .init("Close")], attached: false)
                if choice == 0 { InstallWindow.show(model: model) }
            } else {
                Log.error("Launch failed: \(error.localizedDescription)", "Launch")
                await Dialog.show("Couldn't launch Roblox", error.localizedDescription, style: .warning, attached: false)
            }
        }
        closeBootstrapper()
        let wasRunning = state == .running
        session = nil
        if let url = replacement {
            replacement = nil
            state = .launching
            task = Task { await self.run(url: url, checkFlags: false) }
            return
        }
        state = .idle
        if wasRunning && model.settings[Settings.returnToWebsite] {
            NSWorkspace.shared.open(URL(string: "https://www.roblox.com")!)
        }
        onFinish?(windowOpened)
    }

    private func dependencies() -> LaunchSession.Dependencies {
        let selector = RegionSelector(settings: model.settings, api: model.api, rovalra: model.rovalra, accounts: model.accounts)
        let manager = model.roblox
        let settings = model.settings
        let api = model.api
        let discord = model.discord
        let notifier = model.notifier
        return LaunchSession.Dependencies(
            paths: model.paths, settings: settings, profiles: model.profiles, mods: model.mods,
            host: SystemRobloxHost(), robloxPath: { manager.path },
            selectRegion: { await selector.choose(for: $0) },
            makeTracker: { close in
                ActivityTracker(settings: settings, api: api, presence: discord,
                                notify: { notifier.post($0) }, closeRoblox: close)
            })
    }

    // MARK: - Session callbacks

    fileprivate func progress(_ message: String, fraction: Double) {
        bootstrapper?.update(message: message, fraction: fraction)
    }

    fileprivate func resolve(_ warning: FlagWarning) async -> FlagWarningChoice {
        var buttons = [Dialog.Button("Ignore")]
        if !warning.removable.isEmpty { buttons.append(.init("Remove")) }
        let choice = await Dialog.show(warning.title, warning.message, style: .warning, detail: warning.detail,
                                       buttons: buttons, attached: false)
        return choice == 1 ? .remove : .ignore
    }

    fileprivate func robloxDidOpenWindow() {
        windowOpened = true
        closeBootstrapper()
        onRobloxOpened?()
    }

    fileprivate func willStartRoblox() async {
        state = .running
        // Checked again shortly after, in case opening Roblox moved its links back to it.
        Task {
            try? await Task.sleep(for: .seconds(3))
            await model.claimRobloxLinks()
        }
    }

    private func closeBootstrapper() {
        bootstrapper?.orderOut(nil)
        bootstrapper = nil
    }

    fileprivate var notifier: Notifier { model.notifier }
}

private final class SessionBridge: LaunchDelegate, @unchecked Sendable {
    private weak var coordinator: LaunchCoordinator?
    private let notifier: Notifier

    @MainActor
    init(coordinator: LaunchCoordinator) {
        self.coordinator = coordinator
        notifier = coordinator.notifier
    }

    func resolve(_ warning: FlagWarning) async -> FlagWarningChoice {
        await coordinator?.resolve(warning) ?? .ignore
    }

    func progress(_ message: String, fraction: Double) async {
        await coordinator?.progress(message, fraction: fraction)
    }

    func willStartRoblox() async { await coordinator?.willStartRoblox() }
    func robloxDidOpenWindow() async { await coordinator?.robloxDidOpenWindow() }
    func startVirtualDisplay() async -> (@Sendable () -> Void) { VirtualDisplayHelper.start() }
    func notify(_ notice: UserNotice) { notifier.post(notice) }
}
