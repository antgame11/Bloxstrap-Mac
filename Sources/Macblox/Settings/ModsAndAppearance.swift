import MacbloxCore
import SwiftUI

private extension Color {
    init(_ rgb: MacbloxCore.RGBColor) {
        self.init(.sRGB, red: Double(rgb.r) / 255, green: Double(rgb.g) / 255, blue: Double(rgb.b) / 255)
    }

    var hex: String? {
        guard let c = NSColor(self).usingColorSpace(.sRGB) else { return nil }
        func byte(_ v: CGFloat) -> UInt8 { UInt8(min(max(v * 255, 0), 255).rounded()) }
        return MacbloxCore.RGBColor(r: byte(c.redComponent), g: byte(c.greenComponent), b: byte(c.blueComponent)).hex
    }
}

struct ModsPage: View {
    let model: AppModel

    @State private var color = Color.white
    @State private var dropTargeted = false

    var body: some View {
        let _ = model.revision
        let font = model.value(Settings.customFont)
        let tinted = model.value(Settings.iconColorEnabled)
        let installed = model.mods.mods()

        PageScaffold(title: "Mods", message: "Manage and apply file mods to the Roblox game client.") {
            CardColumns {
                ActionCard("Open Mods Folder", "Each folder inside is one mod.", symbol: "folder") {
                    try? Files.createDirectory(model.paths.modsDir)
                    NSWorkspace.shared.open(model.paths.modsDir)
                }
                ActionCard("Help", "Mods are made the same way as for Bloxstrap.", symbol: "questionmark.circle") {
                    NSWorkspace.shared.open(URL(string: "https://github.com/pizzaboxer/bloxstrap/wiki/Adding-custom-mods")!)
                }
            }
            ActionCard("Find mods on GameBanana", "Mesh files are never applied.", symbol: "globe") {
                NSWorkspace.shared.open(URL(string: "https://gamebanana.com/games/2879")!)
            }
            ToggleCard("Enable mods", "Apply the mods switched on below when launching Roblox.",
                       isOn: model.binding(Settings.modsEnabled))

            SectionTitle("Presets")
            OptionCard("Custom font", font.map { ($0 as NSString).lastPathComponent } ?? "Use your own font throughout Roblox.") {
                HStack {
                    Button("Choose…") {
                        guard let url = FilePanel.open("Choose a font", types: ModManager.fontExtensions) else { return }
                        model.attempt("Couldn't use that font") { try model.mods.setCustomFont(url) }
                    }
                    if font != nil {
                        Button("Remove") { model.attempt("Couldn't remove the font") { try model.mods.clearCustomFont() } }
                    }
                }
                .glassButton()
            }
            ToggleCard("Icon colour", "Tint the icons in Roblox's interface.",
                       isOn: model.binding(Settings.iconColorEnabled) { model.refreshIconColor() })
            OptionCard("Colour", model.value(Settings.iconColor)) {
                ColorPicker("Icon colour", selection: $color, supportsOpacity: false)
                    .labelsHidden()
            }
            .disabled(!tinted)
            ToggleCard("Legacy resolution", "Lower resolution for mods not designed for Retina displays.",
                       isOn: model.binding(Settings.legacyResolution), warning: "This may break voice chat.")

            HStack(alignment: .bottom) {
                SectionTitle("Installed Mods", note: "Drag a mod folder onto this page to install it.")
                Spacer()
                Button {
                    model.refresh()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .glassButton()
                .help("Refresh")
                .accessibilityLabel("Refresh mods")
            }
            if installed.isEmpty {
                Text("No mods installed.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
                    .card()
            }
            ForEach(installed, id: \.name) { mod in
                ModRow(model: model, mod: mod)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            model.attempt("Couldn't install the mod") {
                for url in urls { try model.mods.install(url) }
            }
            return true
        } isTargeted: { dropTargeted = $0 }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: 3)
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
        .onAppear {
            if let rgb = MacbloxCore.RGBColor(hex: model.settings[Settings.iconColor]) { color = Color(rgb) }
        }
        // The colour panel reports continuously; fonts are regenerated once it settles.
        .task(id: color) {
            guard let hex = color.hex, hex != model.settings[Settings.iconColor].uppercased() else { return }
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
            model.settings[Settings.iconColor] = hex
            model.refreshIconColor()
        }
    }
}

private struct ModRow: View {
    let model: AppModel
    let mod: Mod

    @State private var details: ModDetails?

    var body: some View {
        HStack(spacing: 12) {
            RemoteImage(address: details?.previews.first?.absoluteString, placeholder: "shippingbox")
                .frame(width: 38, height: 38)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(mod.name)
                Text(summary).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([mod.url])
            } label: {
                Image(systemName: "magnifyingglass.circle")
            }
            .buttonStyle(.borderless)
            .help("Show in Finder")
            .accessibilityLabel("Show \(mod.name) in Finder")
            Toggle(mod.name, isOn: Binding {
                mod.isEnabled
            } set: { enabled in
                model.attempt("Couldn't change the mod") { try model.mods.setEnabled(mod, enabled) }
            })
            .labelsHidden()
            .toggleStyle(.switch)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .card()
        .task(id: mod.url) {
            let manager = model.mods
            let target = mod
            details = await Task.detached { manager.details(of: target) }.value
        }
    }

    private var summary: String {
        guard let details else { return "…" }
        let size = ByteCountFormatter.string(fromByteCount: details.bytes, countStyle: .file)
        return "\(details.fileCount) \(details.fileCount == 1 ? "file" : "files") · \(size)"
    }
}

/// Shows the current bootstrapper with a moving progress bar. Cancel closes it.
@MainActor
private enum BootstrapperPreview {
    static var window: BootstrapperWindow?
    static var timer: Timer?

    static func show(_ themes: ThemeLibrary) {
        close()
        let preview = BootstrapperWindow(themes: themes, icon: NSApp.applicationIconImage) { close() }
        window = preview
        preview.show()
        let start = Date()
        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in
            MainActor.assumeIsolated {
                let elapsed = Date().timeIntervalSince(start)
                window?.update(message: "Starting Roblox…", fraction: min(elapsed / 5, 1))
                if elapsed > 8 { close() }
            }
        }
    }

    static func close() {
        timer?.invalidate()
        timer = nil
        window?.orderOut(nil)
        window = nil
    }
}

struct AppearancePage: View {
    let model: AppModel

    @State private var renaming = false
    @State private var newName = ""

    var body: some View {
        let _ = model.revision
        let themes = model.themes.themes()
        let active = themes.first { $0.id == model.themes.activeID }

        PageScaffold(title: "Appearance", message: "Configure how \(AppInfo.name) should look.") {
            OptionCard("Theme") {
                Picker("Theme", selection: model.binding(Settings.appearanceMode) { model.applyAppearance() }) {
                    Text("System default").tag("system")
                    Text("Light").tag("light")
                    Text("Dark").tag("dark")
                }
                .labelsHidden()
                .frame(width: 180)
            }

            HStack(alignment: .bottom) {
                SectionTitle("Bootstrapper", note: "Style the window shown while Roblox launches.")
                Spacer()
                Button("Preview") { BootstrapperPreview.show(model.themes) }
                    .glassButton()
                    .controlSize(.large)
            }
            OptionCard("Style", "The bootstrapper dialog.") {
                Picker("Style", selection: Binding {
                    active?.id ?? ""
                } set: { id in
                    model.attempt("Couldn't apply the theme") { try model.themes.activate(id.isEmpty ? nil : id) }
                }) {
                    Text("Fluent Glass").tag("")
                    ForEach(themes, id: \.id) { Text($0.name).tag($0.id) }
                }
                .labelsHidden()
                .frame(width: 180)
            }
            if let active {
                OptionCard(active.name, "Imported Bloxstrap theme.") {
                    HStack {
                        Button("Rename…") {
                            newName = active.name
                            renaming = true
                        }
                        Button("Export…") {
                            guard let destination = FilePanel.save("Export theme", name: "\(active.name).zip") else { return }
                            model.attempt("Export failed") { try model.themes.export(active.id, to: destination) }
                        }
                        Button("Delete…", role: .destructive) {
                            Task {
                                guard await Dialog.confirm("Delete “\(active.name)”?", "This cannot be undone.",
                                                           action: "Delete", destructive: true) else { return }
                                model.attempt("Couldn't delete the theme") { try model.themes.delete(active.id) }
                            }
                        }
                    }
                    .glassButton()
                }
            }
            ActionCard("Import a Bloxstrap theme", "A Theme.xml file, or a zip containing one.", symbol: "square.and.arrow.down") {
                guard let url = FilePanel.open("Choose a Theme.xml or a zipped theme", types: ["xml", "zip"]) else { return }
                model.attempt("Import failed") { try model.themes.activate(try model.themes.importTheme(from: url).id) }
            }

            SectionTitle("App Icon", note: "Shown in the Dock and in Finder.")
            IconGrid(model: model)
                .padding(10)
                .card()
            ActionCard("Add a custom icon", "Import an .icns file.", symbol: "photo.badge.plus") {
                guard let url = FilePanel.open("Choose an icon", types: ["icns"]) else { return }
                model.attempt("Couldn't add the icon") {
                    let destination = model.paths.iconsDir.appendingPathComponent(url.lastPathComponent)
                    try Files.replace(destination, withCopyOf: url)
                    model.chooseIcon(destination.path)
                }
            }
        }
        .alert("Rename theme", isPresented: $renaming) {
            TextField("Name", text: $newName)
            Button("Rename") {
                if let id = model.themes.activeID {
                    model.attempt("Couldn't rename the theme") { try model.themes.rename(id, to: newName) }
                }
            }
            Button("Cancel", role: .cancel) {}
        }
    }
}

/// The app icons to choose from.
private struct IconGrid: View {
    let model: AppModel

    private struct Choice: Identifiable {
        let id: String
        let name: String
        let image: NSImage
    }

    @State private var choices: [Choice] = []

    var body: some View {
        let selected = model.value(Settings.selectedIcon) ?? ""
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 8)], spacing: 8) {
            ForEach(choices) { choice in
                let isSelected = choice.id == selected
                Button {
                    model.chooseIcon(choice.id.isEmpty ? nil : choice.id)
                } label: {
                    VStack(spacing: 6) {
                        Image(nsImage: choice.image).resizable().frame(width: 56, height: 56)
                        Text(choice.name).font(.caption).lineLimit(1)
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity)
                    .background(isSelected ? Color.accentColor.opacity(0.18) : .clear,
                                in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(isSelected ? Color.accentColor : .clear, lineWidth: 2)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .task(id: model.revision) {
            let custom = model.availableIcons()
            guard custom.count + 1 != choices.count else { return }
            choices = [Choice(id: "", name: "Default", image: Assets.appIcon)] + custom.compactMap { icon in
                NSImage(contentsOfFile: icon.path).map {
                    Choice(id: icon.path, name: icon.name.replacingOccurrences(of: "_", with: " ").capitalized, image: $0)
                }
            }
        }
    }
}

extension AppModel {
    /// Icons offered on the Appearance page.
    func availableIcons() -> [(name: String, path: String)] {
        let folders = [Assets.url("Icons"), paths.iconsDir].compactMap { $0 }
        return folders.flatMap { folder in
            Files.contents(folder).filter { $0.pathExtension.lowercased() == "icns" }.map {
                (name: $0.deletingPathExtension().lastPathComponent, path: $0.path)
            }
        }
    }
}
