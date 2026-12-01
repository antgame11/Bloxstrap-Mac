import MacbloxCore
import Observation
import SwiftUI

/// One download and installation of Roblox.
@MainActor
@Observable
final class Installation {
    var status = "Preparing…"
    var detail = " "
    var fraction: Double?
    var isFinished = false
    var failed = false
    @ObservationIgnored private let model: AppModel
    @ObservationIgnored private var task: Task<Void, Never>?

    init(model: AppModel) {
        self.model = model
    }

    func cancel() { task?.cancel() }

    func start() {
        task = Task { await run() }
    }

    private func run() async {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("macblox-install-\(UUID().uuidString)")
        defer { try? Files.remove(work) }
        do {
            status = "Fetching the latest version…"
            let release = try await model.installer.latestRelease()
            status = "Downloading Roblox \(release.version)…"
            let zip = try await model.installer.download(release, into: work) { [weak self] progress in
                Task { @MainActor in self?.report(progress) }
            }
            try Task.checkCancellation()
            status = "Installing…"
            detail = " "
            fraction = nil
            let destination = model.roblox.path ?? RobloxInstaller.defaultDestination(homeDir: model.paths.homeDir)
            let installer = model.installer
            try await Task.detached { try installer.install(zip: zip, to: destination) }.value
            // The old backups belong to the version that was just replaced.
            try? Files.remove(model.paths.modsCacheDir)
            try? Files.remove(model.paths.iconColorBackupDir)
            model.roblox.refresh()
            model.refresh()
            status = "Roblox \(release.version) is installed"
            detail = destination.path
            fraction = 1
            isFinished = true
        } catch is CancellationError {
            return
        } catch let error as URLError where error.code == .cancelled {
            return
        } catch {
            Log.error("Install failed: \(error.localizedDescription)", "Installer")
            status = "Installation failed"
            detail = error.localizedDescription
            fraction = 0
            failed = true
        }
    }

    private func report(_ progress: DownloadProgress) {
        guard !isFinished else { return }
        fraction = progress.fraction
        let bytes = { (count: Int64) in ByteCountFormatter.string(fromByteCount: count, countStyle: .file) }
        var line = "\(bytes(progress.receivedBytes)) of \(bytes(progress.totalBytes)) · \(bytes(Int64(progress.bytesPerSecond)))/s"
        if let seconds = progress.secondsRemaining { line += " · \(Int(seconds))s left" }
        detail = line
    }
}

struct InstallView: View {
    let installation: Installation
    let close: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: installation.failed ? "exclamationmark.triangle.fill"
                  : installation.isFinished ? "checkmark.circle.fill" : "arrow.down.circle.fill")
                .font(.system(size: 48))
                .foregroundStyle(installation.failed ? Color.orange : installation.isFinished ? Color.green : Color.accentColor)
                .contentTransition(.symbolEffect(.replace))
            Text(installation.status).font(.headline)
            Group {
                if let fraction = installation.fraction {
                    ProgressView(value: min(max(fraction, 0), 1))
                } else {
                    ProgressView().progressViewStyle(.linear)
                }
            }
            Text(installation.detail)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .monospacedDigit()
            Button(installation.isFinished ? "Done" : installation.failed ? "Close" : "Cancel", action: close)
                .glassButton(prominent: installation.isFinished)
                .controlSize(.large)
                .keyboardShortcut(installation.isFinished ? .defaultAction : .cancelAction)
        }
        .padding(28)
        .frame(width: 400)
        .background { AmbientBackground() }
    }
}
