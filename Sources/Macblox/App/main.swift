import AppKit
import MacbloxCore

// The app doubles as its own helper processes.
let arguments = CommandLine.arguments

if let index = arguments.firstIndex(of: VirtualDisplayHelper.argument) {
    VirtualDisplayHelper.main(parent: arguments.dropFirst(index + 1).first.flatMap { pid_t($0) })
}

if arguments.contains(BackgroundUpdater.argument) {
    Task {
        let paths = AppPaths.standard()
        Log.shared.startFileLogging(in: paths.logsDir.appendingPathComponent("updater"))
        do {
            if let version = try await BackgroundUpdater.run(paths: paths) {
                Log.info("Updated Roblox to \(version)", "Updater")
                await Notifier.postOnce(UserNotice("Roblox Updated", "Roblox has been updated to version \(version)"))
            }
            exit(0)
        } catch {
            Log.error("Background update failed: \(error.localizedDescription)", "Updater")
            exit(1)
        }
    }
    dispatchMain()
}

let application = NSApplication.shared
let delegate = MainActor.assumeIsolated { AppDelegate() }
application.delegate = delegate
application.setActivationPolicy(.regular)
application.run()
