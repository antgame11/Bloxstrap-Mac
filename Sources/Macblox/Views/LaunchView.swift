import MacbloxCore
import SwiftUI

/// The launch menu, laid out like Bloxstrap's: identity on the left, actions on the right.
struct LaunchView: View {
    let model: AppModel

    private static let studio = URL(fileURLWithPath: "/Applications/RobloxStudio.app")

    var body: some View {
        let _ = model.revision

        HStack(spacing: 0) {
            identity.frame(width: 230)
            actions.frame(width: 390)
        }
        .padding(.bottom, 20)
        .padding(.trailing, 20)
        .background { AmbientBackground() }
        .toasts(model)
    }

    private var identity: some View {
        VStack(spacing: 6) {
            Image(nsImage: NSApp.applicationIconImage ?? Assets.appIcon)
                .resizable()
                .frame(width: 104, height: 104)
                .shadow(color: .black.opacity(0.28), radius: 16, y: 9)
                .accessibilityHidden(true)
            Text(AppInfo.name)
                .font(.system(size: 30, weight: .semibold))
                .padding(.top, 8)
            Text("Version \(AppInfo.version)")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            HStack(spacing: 14) {
                Button("About") { model.showAbout() }
                Link("Discord", destination: AppInfo.discordInviteURL)
                Link("Help", destination: AppInfo.documentationURL)
            }
            .buttonStyle(.link)
            .font(.subheadline)
            .padding(.top, 14)
        }
        .padding(.horizontal, 12)
    }

    private var actions: some View {
        let player = model.roblox.path
        let state = model.launcher.state
        let hasStudio = Files.exists(Self.studio)

        return GlassGroup {
            VStack(spacing: 8) {
                playButton(player: player, state: state)

                ActionCard("Launch Roblox Studio", hasStudio ? nil : "Not installed", symbol: "hammer") {
                    NSWorkspace.shared.openApplication(at: Self.studio, configuration: NSWorkspace.OpenConfiguration())
                }
                .disabled(!hasStudio)

                ActionCard("Configure Settings", symbol: "gearshape") { model.openSettings(nil) }
            }
        }
    }

    private func playButton(player: URL?, state: LaunchCoordinator.State) -> some View {
        let title = state != .idle ? "Close Roblox" : player == nil ? "Install Roblox" : "Launch Roblox"
        let detail: String
        switch state {
        case .launching: detail = "Launching…"
        case .running: detail = "Roblox is running"
        case .idle: detail = player.flatMap(RobloxLocator.version(of:)).map { "Version \($0)" } ?? "Not installed"
        }
        return Button {
            if state != .idle { model.launcher.stop() }
            else if player != nil { model.launcher.launch() }
            else { InstallWindow.show(model: model) }
        } label: {
            HStack(spacing: 14) {
                Image(systemName: state != .idle ? "xmark" : player == nil ? "arrow.down.circle.fill" : "play.fill")
                    .font(.system(size: 22))
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 16, weight: .semibold))
                    Text(detail).font(.subheadline).opacity(0.85)
                }
                Spacer()
            }
            .padding(.horizontal, 6)
            .frame(height: 48)
        }
        .glassButton(prominent: true)
        .tint(state == .idle ? Color.accentColor : Color.red)
        .controlSize(.extraLarge)
        .buttonBorderShape(.roundedRectangle(radius: 14))
        .keyboardShortcut(.defaultAction)
    }
}
