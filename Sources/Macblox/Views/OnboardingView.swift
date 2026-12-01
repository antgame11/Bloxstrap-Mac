import MacbloxCore
import SwiftUI

/// First-run setup assistant.
struct OnboardingView: View {
    let model: AppModel
    let finish: (_ openAccount: Bool) -> Void

    @State private var step = 0
    @State private var wantsAccount = false

    private struct Step {
        let symbol: String
        let title: String
        let message: String
    }

    private let steps = [
        Step(symbol: "sparkles", title: "Welcome to \(AppInfo.name)",
             message: "Let's set things up the way you like. This only takes a moment."),
        Step(symbol: "puzzlepiece.extension.fill", title: "Activity",
             message: "What happens while you play."),
        Step(symbol: "play.fill", title: "Launching", message: "How Roblox opens and closes."),
        Step(symbol: "flag.fill", title: "About Fast Flags", message: "A restriction worth knowing about."),
    ]

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 10) {
                Image(systemName: steps[step].symbol)
                    .font(.system(size: 44))
                    .foregroundStyle(.tint)
                    .frame(height: 56)
                Text(steps[step].title).font(.system(size: 26, weight: .bold, design: .rounded))
                Text(steps[step].message).foregroundStyle(.secondary)
            }
            .padding(.top, 20)
            .id(step)
            .transition(.opacity)

            ScrollView {
                VStack(spacing: 8) { content }
                    .toggleStyle(.switch)
                    .padding(.horizontal, 28)
                    .padding(.vertical, 18)
            }
            .scrollBounceBehavior(.basedOnSize)

            HStack {
                if step > 0 {
                    Button("Back") { move(-1) }.glassButton().controlSize(.large)
                }
                Spacer()
                HStack(spacing: 6) {
                    ForEach(steps.indices, id: \.self) { index in
                        Circle().fill(index == step ? Color.primary : Color.secondary.opacity(0.35)).frame(width: 7, height: 7)
                    }
                }
                .accessibilityLabel("Step \(step + 1) of \(steps.count)")
                Spacer()
                Button(step == steps.count - 1 ? "Get Started" : "Continue") {
                    step == steps.count - 1 ? finish(wantsAccount) : move(1)
                }
                .glassButton(prominent: true)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
            }
            .padding(20)
        }
        .frame(width: 580, height: 580)
        .background { AmbientBackground() }
        .toasts(model)
    }

    private func move(_ delta: Int) {
        withAnimation(.easeInOut(duration: 0.2)) { step = min(max(step + delta, 0), steps.count - 1) }
    }

    @ViewBuilder
    private var content: some View {
        switch step {
        case 0:
            if model.canImportFromAppleBlox {
                ActionCard("Import from AppleBlox", "Copy your settings, flag profiles, mods and themes.",
                           symbol: "square.and.arrow.down") { model.importFromAppleBlox() }
            }
            ToggleCard("Connect a Roblox account", "Switch accounts and choose a server region. Opens after setup.",
                       isOn: $wantsAccount)
            ActionCard("Join the AppleBlox community", "Help and news on Discord.", symbol: "bubble.left.and.bubble.right") {
                NSWorkspace.shared.open(AppInfo.discordInviteURL)
            }
        case 1:
            ToggleCard("Server location", "Get a notification with your server's location when joining.",
                       isOn: model.binding(Settings.notifyServerLocation))
            ToggleCard("Discord Rich Presence", "Show your Roblox activity on Discord.",
                       isOn: model.binding(Settings.rpcEnabled))
        case 2:
            ToggleCard("Update Roblox in the background", "Without needing either app to be open.",
                       isOn: model.applied(Settings.backgroundUpdates) { try model.setBackgroundUpdates($0) })
            ToggleCard("Delegate launching", "Open Roblox website links here first.",
                       isOn: model.applied(Settings.delegateLaunching) { try await model.setDelegation($0) })
            ToggleCard("Disable desktop app", "Close Roblox when you leave a game.",
                       isOn: model.binding(Settings.disableDesktopApp))
        default:
            InfoBanner(title: "Roblox restricts which fast flags can be changed",
                       message: "Roblox uses an allowlist, so many engine settings, including frame rate caps and lighting technology, can no longer be configured, and custom flag profiles may be affected. This restriction is on Roblox's side.")
        }
    }
}
