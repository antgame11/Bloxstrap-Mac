import AppKit
import MacbloxCore
import SwiftUI
import UniformTypeIdentifiers

enum Assets {
    /// Files shipped with the app: inside the bundle when packaged, in the source tree during development.
    static let root: URL = {
        if let resources = Bundle.main.resourceURL,
           FileManager.default.fileExists(atPath: resources.appendingPathComponent("Icons").path) {
            return resources
        }
        return URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources")
    }()

    static func url(_ path: String) -> URL? {
        let url = root.appendingPathComponent(path)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    static var appIcon: NSImage {
        url("AppIcon.icns").flatMap(NSImage.init(contentsOf:)) ?? NSImage(named: NSImage.applicationIconName) ?? NSImage()
    }
}

// MARK: - Liquid Glass

extension View {
    /// A pane of Liquid Glass on macOS 26 and later; a material before that.
    @ViewBuilder
    func glassPane(cornerRadius: CGFloat = 20) -> some View {
        if #available(macOS 26.0, *) {
            glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
        } else {
            background(.regularMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        }
    }

    @ViewBuilder
    func glassButton(prominent: Bool = false) -> some View {
        if #available(macOS 26.0, *) {
            if prominent { buttonStyle(.glassProminent) } else { buttonStyle(.glass) }
        } else {
            if prominent { buttonStyle(.borderedProminent) } else { buttonStyle(.bordered) }
        }
    }
}

/// Lets neighbouring glass shapes blend with each other.
struct GlassGroup<Content: View>: View {
    var spacing: CGFloat = 10
    @ViewBuilder var content: Content

    var body: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}

/// Soft colour taken from the app icon, giving the glass something to refract.
struct AmbientBackground: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let strength = scheme == .dark ? 0.38 : 0.22
        ZStack {
            Rectangle().fill(.background)
            RadialGradient(colors: [.red.opacity(strength), .clear], center: .init(x: 0.15, y: 0), startRadius: 0, endRadius: 360)
            RadialGradient(colors: [.pink.opacity(strength * 0.7), .clear], center: .init(x: 1, y: 0.35), startRadius: 0, endRadius: 320)
            RadialGradient(colors: [.indigo.opacity(strength), .clear], center: .init(x: 0.3, y: 1), startRadius: 0, endRadius: 380)
        }
        .ignoresSafeArea()
    }
}

// MARK: - Images

/// An image from a file or HTTPS address.
struct RemoteImage: View {
    let address: String?
    var placeholder = "photo"

    var body: some View {
        if let address, let url = URL(string: address), url.isFileURL, let image = NSImage(contentsOf: url) {
            Image(nsImage: image).resizable().scaledToFill()
        } else {
            AsyncImage(url: address.flatMap(URL.init(string:)).flatMap { $0.scheme == "https" ? $0 : nil }) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                ZStack {
                    Rectangle().fill(.quaternary)
                    Image(systemName: placeholder).foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct ToastOverlay: ViewModifier {
    @Bindable var model: AppModel

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            ZStack {
                if let toast = model.toast {
                    HStack(spacing: 10) {
                        Image(systemName: toast.symbol).font(.title3).foregroundStyle(toast.color)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(toast.title).fontWeight(.semibold)
                            if let detail = toast.detail { Text(detail).font(.subheadline).foregroundStyle(.secondary) }
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 11)
                    .glassPane(cornerRadius: 24)
                    .padding(20)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .task(id: toast.id) {
                        AccessibilityNotification.Announcement(toast.title).post()
                        try? await Task.sleep(for: .seconds(3))
                        if model.toast?.id == toast.id { model.toast = nil }
                    }
                }
            }
            .animation(.spring(duration: 0.35), value: model.toast)
        }
    }
}

extension View {
    func toasts(_ model: AppModel) -> some View { modifier(ToastOverlay(model: model)) }
}

// MARK: - System panels

/// Native open and save panels.
@MainActor
enum FilePanel {
    static func open(_ title: String, types: [String]? = nil, folders: Bool = false, directory: URL? = nil) -> URL? {
        let panel = NSOpenPanel()
        panel.message = title
        panel.canChooseFiles = !folders
        panel.canChooseDirectories = folders
        panel.allowsMultipleSelection = false
        panel.directoryURL = directory
        if let types { panel.allowedContentTypes = types.compactMap { UTType(filenameExtension: $0) } }
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func save(_ title: String, name: String) -> URL? {
        let panel = NSSavePanel()
        panel.message = title
        panel.nameFieldStringValue = name
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        return panel.runModal() == .OK ? panel.url : nil
    }
}

func copyToClipboard(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}

/// System alerts, presented as sheets when there is a window to attach them to.
@MainActor
enum Dialog {
    struct Button {
        let title: String
        var destructive = false
        init(_ title: String, destructive: Bool = false) {
            self.title = title
            self.destructive = destructive
        }
    }

    /// Shows an alert and returns the index of the pressed button. Escape picks the last one.
    @discardableResult
    static func show(
        _ title: String, _ message: String, style: NSAlert.Style = .informational, detail: String? = nil,
        buttons: [Button] = [Button("OK")], attached: Bool = true
    ) async -> Int {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = style
        let made = buttons.map { spec in
            let button = alert.addButton(withTitle: spec.title)
            if spec.destructive {
                button.hasDestructiveAction = true
                button.keyEquivalent = ""
            }
            return button
        }
        if made.count > 1, let last = made.last, last.keyEquivalent.isEmpty { last.keyEquivalent = "\u{1b}" }
        if let detail { alert.accessoryView = detailView(detail) }

        let parent = attached ? NSApp.keyWindow : nil
        let response: NSApplication.ModalResponse = await withCheckedContinuation { continuation in
            if let parent, parent.isVisible, parent.attachedSheet == nil, !(parent is NSPanel) {
                alert.beginSheetModal(for: parent) { continuation.resume(returning: $0) }
            } else {
                // Run from the run loop so the main queue stays free while the alert is up.
                RunLoop.main.perform(inModes: [.common]) {
                    NSApp.activate(ignoringOtherApps: true)
                    MainActor.assumeIsolated { continuation.resume(returning: alert.runModal()) }
                }
            }
        }
        let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        return buttons.indices.contains(index) ? index : buttons.count - 1
    }

    private static func detailView(_ text: String) -> NSView {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).count
        let frame = NSRect(x: 0, y: 0, width: 300, height: min(140, CGFloat(lines) * 15 + 20))
        let scroll = NSTextView.scrollableTextView()
        scroll.frame = frame
        if let view = scroll.documentView as? NSTextView {
            view.string = text
            view.isEditable = false
            view.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
            view.textColor = .secondaryLabelColor
        }
        scroll.borderType = .bezelBorder
        return scroll
    }

    static func confirm(_ title: String, _ message: String, action: String, destructive: Bool = false) async -> Bool {
        await show(title, message, style: destructive ? .warning : .informational,
                   buttons: [Button(action, destructive: destructive), Button("Cancel")]) == 0
    }

    static func error(_ error: Error, title: String = "Something went wrong") {
        Log.error("\(title): \(error.localizedDescription)", "UI")
        Task { await show(title, error.localizedDescription, style: .warning) }
    }
}
