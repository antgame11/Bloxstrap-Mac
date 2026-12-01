import MacbloxCore
import SwiftUI

enum SettingsPage: CaseIterable, Hashable {
    case integrations, bootstrapper, mods, engine, appearance, shortcuts, account, app

    var title: String {
        switch self {
        case .integrations: return "Integrations"
        case .bootstrapper: return "Bootstrapper"
        case .mods: return "Mods"
        case .engine: return "Engine Settings"
        case .appearance: return "Appearance"
        case .shortcuts: return "Shortcuts"
        case .account: return "Account"
        case .app: return AppInfo.name
        }
    }

    var symbol: String {
        switch self {
        case .integrations: return "plus"
        case .bootstrapper: return "play"
        case .mods: return "wrench.and.screwdriver"
        case .engine: return "flag"
        case .appearance: return "paintbrush"
        case .shortcuts: return "square.grid.2x2"
        case .account: return "person"
        case .app: return "gearshape"
        }
    }
}

enum SettingsRoute: Hashable {
    case flagEditor
}

/// Bloxstrap's settings layout: navigation rail, page, and a button bar. Changes save as they are made.
struct SettingsView: View {
    @Bindable var model: AppModel
    let close: () -> Void

    var body: some View {
        NavigationSplitView {
            rail.navigationSplitViewColumnWidth(min: 200, ideal: 220, max: 260)
        } detail: {
            VStack(spacing: 0) {
                page.frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                buttonBar
            }
            .navigationTitle("\(AppInfo.name) Settings")
        }
        .toasts(model)
    }

    private var rail: some View {
        VStack(spacing: 4) {
            ForEach(SettingsPage.allCases.filter { $0 != .app }, id: \.self, content: item)
            Spacer(minLength: 12)
            item(.app)
            RailItem(title: "About", symbol: "questionmark.circle", isSelected: false) { model.showAbout() }
        }
        .padding(.horizontal, 10)
        .padding(.top, 6)
        .padding(.bottom, 12)
    }

    private func item(_ page: SettingsPage) -> some View {
        RailItem(title: page.title, symbol: page.symbol, isSelected: model.page == page) {
            model.path = []
            model.page = page
        }
    }

    private var buttonBar: some View {
        let busy = model.launcher.isBusy
        return HStack(spacing: 10) {
            Text(busy ? (model.launcher.state == .running ? "Roblox is running" : "Launching Roblox…")
                      : "Changes are saved automatically")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Spacer()
            GlassGroup {
                HStack(spacing: 8) {
                    Button(busy ? "Close Roblox" : "Launch Roblox") {
                        busy ? model.launcher.stop() : model.launcher.launch()
                    }
                    .glassButton(prominent: true)
                    .tint(busy ? Color.red : Color.accentColor)
                    Button("Close", action: close)
                        .glassButton()
                }
            }
            .controlSize(.large)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
    }

    @ViewBuilder
    private var page: some View {
        switch model.page {
        case .integrations: IntegrationsPage(model: model)
        case .bootstrapper: BootstrapperPage(model: model)
        case .mods: ModsPage(model: model)
        case .engine:
            if model.path.last == .flagEditor { FlagEditorView(model: model) } else { EnginePage(model: model) }
        case .appearance: AppearancePage(model: model)
        case .shortcuts: ShortcutsPage(model: model)
        case .account: AccountPage(model: model)
        case .app: GeneralPage(model: model)
        }
    }
}

/// A navigation rail entry with the accent marker Bloxstrap puts beside the current page.
private struct RailItem: View {
    let title: String
    let symbol: String
    let isSelected: Bool
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.system(size: 14, weight: .medium))
                    .frame(width: 20)
                Text(title).font(.system(size: 13.5))
                Spacer(minLength: 0)
            }
            .padding(.leading, 14)
            .padding(.trailing, 8)
            .frame(height: 34)
            .background(.primary.opacity(isSelected ? 0.09 : hovering ? 0.05 : 0),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(alignment: .leading) {
                Capsule()
                    .fill(Color.accentColor)
                    .frame(width: 3, height: isSelected ? 17 : 0)
                    .animation(.easeOut(duration: 0.17), value: isSelected)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
