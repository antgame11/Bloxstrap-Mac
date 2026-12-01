import MacbloxCore
import SwiftUI

// Building blocks laid out the way Bloxstrap's settings pages are.

private struct CardSurface: ViewModifier {
    var highlighted = false

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        content
            .background(highlighted ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.quinary), in: shape)
            .overlay { shape.strokeBorder(.quaternary) }
    }
}

extension View {
    func card(highlighted: Bool = false) -> some View { modifier(CardSurface(highlighted: highlighted)) }
}

/// A scrolling page: large title, description, then cards.
struct PageScaffold<Content: View>: View {
    let title: String
    let message: String
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Text(title)
                    .font(.system(size: 28, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(message)
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 4)
                content
            }
            .toggleStyle(.switch)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 24)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
    }
}

struct SectionTitle: View {
    let title: String
    var note: String?

    init(_ title: String, note: String? = nil) {
        self.title = title
        self.note = note
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 19, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            if let note { Text(note).foregroundStyle(.secondary) }
        }
        .padding(.top, 14)
    }
}

/// One option: title and explanation on the left, its control on the right.
struct OptionCard<Control: View>: View {
    let title: String
    var detail: String?
    var warning: String?
    var help: URL?
    @ViewBuilder var control: Control

    @Environment(\.isEnabled) private var isEnabled

    init(_ title: String, _ detail: String? = nil, warning: String? = nil, help: URL? = nil,
         @ViewBuilder control: () -> Control) {
        self.title = title
        self.detail = detail
        self.warning = warning
        self.help = help
        self.control = control()
    }

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(title).font(.system(size: 13.5))
                    if let help {
                        Link(destination: help) { Image(systemName: "questionmark.circle") }
                            .help("Click for more information on this option.")
                            .accessibilityLabel("More information about \(title)")
                    }
                }
                if let detail {
                    Text(detail).font(.subheadline).foregroundStyle(.secondary)
                }
                if let warning {
                    Text(warning).font(.subheadline).foregroundStyle(.orange)
                }
            }
            .opacity(isEnabled ? 1 : 0.45)
            .frame(maxWidth: .infinity, alignment: .leading)
            control
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .frame(minHeight: 56)
        .card()
    }
}

/// An option card holding a switch.
struct ToggleCard: View {
    let title: String
    var detail: String?
    var warning: String?
    var help: URL?
    let isOn: Binding<Bool>

    init(_ title: String, _ detail: String? = nil, isOn: Binding<Bool>, warning: String? = nil, help: URL? = nil) {
        self.title = title
        self.detail = detail
        self.isOn = isOn
        self.warning = warning
        self.help = help
    }

    var body: some View {
        OptionCard(title, detail, warning: warning, help: help) {
            Toggle(title, isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
        }
    }
}

/// A clickable card with an icon and a chevron.
struct ActionCard: View {
    let symbol: String
    let title: String
    var detail: String?
    let action: () -> Void

    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    init(_ title: String, _ detail: String? = nil, symbol: String, action: @escaping () -> Void) {
        self.title = title
        self.detail = detail
        self.symbol = symbol
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: symbol)
                    .font(.system(size: 19))
                    .frame(width: 26)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: 13.5))
                    if let detail {
                        Text(detail).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.forward")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 13)
            .frame(maxWidth: .infinity, minHeight: 56, maxHeight: .infinity)
            .contentShape(Rectangle())
            .card(highlighted: hovering && isEnabled)
            .opacity(isEnabled ? 1 : 0.45)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// Cards side by side at the same height.
struct CardColumns<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: 8) { content }
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct InfoBanner: View {
    let title: String
    let message: String
    var color = Color.yellow

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(color).font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.semibold)
                Text(message).font(.subheadline)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .background(color.opacity(0.13), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(color.opacity(0.25)) }
        .accessibilityElement(children: .combine)
    }
}
