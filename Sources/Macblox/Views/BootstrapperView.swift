import MacbloxCore
import Observation
import SwiftUI

@Observable
final class BootstrapperState {
    var message = "Preparing…"
    var fraction: Double?
}

/// Bloxstrap's Fluent dialog on a pane of glass: icon, message, progress, cancel.
struct BootstrapperView: View {
    let state: BootstrapperState
    let icon: NSImage
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Image(nsImage: icon)
                .resizable()
                .frame(width: 80, height: 80)
                .shadow(color: .black.opacity(0.25), radius: 12, y: 6)
                .padding(.top, 34)
                .accessibilityHidden(true)
            Spacer(minLength: 12)
            Text(state.message)
                .font(.system(size: 18))
                .multilineTextAlignment(.center)
                .contentTransition(.opacity)
                .animation(.easeInOut(duration: 0.25), value: state.message)
                .padding(.bottom, 10)
            Group {
                if let fraction = state.fraction {
                    ProgressView(value: min(max(fraction, 0), 1))
                } else {
                    ProgressView().progressViewStyle(.linear)
                }
            }
            .animation(.easeInOut(duration: 0.35), value: state.fraction)
            .accessibilityLabel(state.message)
            .padding(.bottom, 16)
            Button(action: onCancel) {
                Text("Cancel").frame(width: 90)
            }
            .glassButton()
            .controlSize(.large)
        }
        .padding(.horizontal, 32)
        .padding(.bottom, 18)
        .frame(width: 500, height: 280)
        .glassPane(cornerRadius: 22)
        .padding(10)
    }
}
