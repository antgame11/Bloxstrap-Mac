import AppKit
import CoreText
import MacbloxCore

/// Draws a Bloxstrap custom bootstrapper, following WPF's layout rules.
final class ThemeView: NSView {
    private let theme: BootstrapperTheme
    private let assets: URL
    private var images: [String: NSImage] = [:]
    private var fonts: [String: CTFontDescriptor] = [:]
    private var timer: Timer?
    private let started = Date()

    var statusText = "Initializing..." { didSet { needsDisplay = true } }
    var progress = 0.0 { didSet { needsDisplay = true } }
    var onCancel: (() -> Void)?
    private var cancelFrames: [NSRect] = []
    private var cancelTransform = CGAffineTransform.identity

    private static let containers: Set<String> = ["BloxstrapCustomBootstrapper", "Grid", "StackPanel", "Canvas", "Border", "DockPanel", "WrapPanel"]

    private var scale: CGFloat { bounds.width / CGFloat(theme.width) }

    init(theme: BootstrapperTheme, assets: URL) {
        self.theme = theme
        self.assets = assets
        super.init(frame: .zero)
        wantsLayer = true
        switch theme.mode {
        case .dark: appearance = NSAppearance(named: .darkAqua)
        case .light: appearance = NSAppearance(named: .aqua)
        case .system: break
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func viewDidMoveToWindow() {
        timer?.invalidate()
        guard window != nil else { return }
        // Drives animated images and indeterminate progress.
        timer = Timer.scheduledTimer(withTimeInterval: 1 / 30, repeats: true) { [weak self] timer in
            guard let self else { return timer.invalidate() }
            self.needsDisplay = true
        }
    }

    // MARK: - Resources

    private func image(_ source: String) -> NSImage? {
        if source == "{Icon}" { return Assets.appIcon }
        if let cached = images[source] { return cached }
        guard let url = ThemeLibrary.resolve(source, in: assets), let loaded = NSImage(contentsOf: url) else { return nil }
        images[source] = loaded
        return loaded
    }

    private func font(for node: ThemeNode) -> NSFont {
        let size = CGFloat(min(max(node.number("FontSize") ?? 12, 1), 400))
        let weights: [String: NSFont.Weight] = [
            "Thin": .thin, "ExtraLight": .ultraLight, "UltraLight": .ultraLight, "Light": .light, "Medium": .medium,
            "DemiBold": .semibold, "SemiBold": .semibold, "Bold": .bold, "ExtraBold": .heavy, "UltraBold": .heavy,
            "Black": .black, "Heavy": .black,
        ]
        let weight = node["FontWeight"].flatMap { weights[$0] } ?? .regular
        var font = NSFont.systemFont(ofSize: size, weight: weight)
        if let family = node["FontFamily"] {
            if family.hasPrefix("theme://") {
                if let descriptor = fonts[family] ?? ThemeLibrary.resolve(family, in: assets).flatMap({
                    (CTFontManagerCreateFontDescriptorsFromURL($0 as CFURL) as? [CTFontDescriptor])?.first
                }) {
                    fonts[family] = descriptor
                    font = CTFontCreateWithFontDescriptor(descriptor, size, nil) as NSFont
                }
            } else if let named = NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: size) {
                font = named
            }
        }
        if node["FontStyle"] == "Italic" || node["FontStyle"] == "Oblique" {
            font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
        }
        return font
    }

    private func color(_ value: String?) -> NSColor? {
        guard let value, !value.isEmpty else { return nil }
        if value.hasPrefix("{") {
            switch value.trimmingCharacters(in: CharacterSet(charactersIn: "{}")) {
            case "TextFillColorPrimaryBrush": return NSColor.labelColor
            case "TextFillColorSecondaryBrush": return NSColor.secondaryLabelColor
            case "TextFillColorTertiaryBrush": return NSColor.tertiaryLabelColor
            case "TextFillColorDisabledBrush": return NSColor.disabledControlTextColor
            case "ApplicationBackgroundBrush": return NSColor.windowBackgroundColor
            case "ControlFillColorDefaultBrush", "ControlFillColorSecondaryBrush": return NSColor.quaternaryLabelColor
            default: return nil
            }
        }
        return ThemeColor(value).map { NSColor(srgbRed: $0.r, green: $0.g, blue: $0.b, alpha: $0.a) }
    }

    private enum Brush {
        case solid(NSColor)
        case gradient(NSGradient, start: CGPoint, end: CGPoint)
        case image(NSImage, stretch: String, tile: CGSize?)
    }

    private func brush(_ node: ThemeNode, _ property: String) -> Brush? {
        if let solid = color(node[property]) { return .solid(solid) }
        guard let element = node.properties[property]?.first else { return nil }
        switch element.tag {
        case "SolidColorBrush":
            guard var solid = color(element["Color"]) else { return nil }
            if let opacity = element.number("Opacity") { solid = solid.withAlphaComponent(solid.alphaComponent * CGFloat(opacity)) }
            return .solid(solid)
        case "LinearGradientBrush":
            let stops = (element.children + (element.properties["GradientStops"] ?? [])).compactMap { stop -> (NSColor, CGFloat)? in
                color(stop["Color"]).map { ($0, CGFloat(min(max(stop.number("Offset") ?? 0, 0), 1))) }
            }.sorted { $0.1 < $1.1 }
            guard !stops.isEmpty else { return nil }
            var colors = stops.map(\.0)
            var locations = stops.map(\.1)
            if stops.count == 1 {
                colors.append(colors[0])
                locations = [0, 1]
            }
            guard let gradient = NSGradient(colors: colors, atLocations: &locations, colorSpace: .sRGB) else { return nil }
            func point(_ key: String, _ fallback: CGPoint) -> CGPoint {
                let n = (element[key] ?? "").split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
                return n.count == 2 ? CGPoint(x: n[0], y: n[1]) : fallback
            }
            return .gradient(gradient, start: point("StartPoint", .zero), end: point("EndPoint", CGPoint(x: 1, y: 1)))
        case "ImageBrush":
            guard let source = element["ImageSource"], let picture = image(source) else { return nil }
            var tile: CGSize?
            if let mode = element["TileMode"], mode != "None", element["ViewportUnits"] == "Absolute" {
                let n = (element["Viewport"] ?? "").split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
                if n.count == 4, n[2] >= 1, n[3] >= 1 { tile = CGSize(width: n[2], height: n[3]) }
            }
            return .image(picture, stretch: element["Stretch"] ?? "Fill", tile: tile)
        default:
            return nil
        }
    }

    private func fill(_ brush: Brush, _ path: NSBezierPath, in rect: NSRect) {
        switch brush {
        case .solid(let color):
            color.setFill()
            path.fill()
        case .gradient(let gradient, let start, let end):
            NSGraphicsContext.saveGraphicsState()
            path.addClip()
            gradient.draw(from: CGPoint(x: rect.minX + start.x * rect.width, y: rect.minY + start.y * rect.height),
                          to: CGPoint(x: rect.minX + end.x * rect.width, y: rect.minY + end.y * rect.height),
                          options: [.drawsBeforeStartingLocation, .drawsAfterEndingLocation])
            NSGraphicsContext.restoreGraphicsState()
        case .image(let picture, let stretch, let tile):
            NSGraphicsContext.saveGraphicsState()
            path.addClip()
            if let tile {
                var y = rect.minY
                var drawn = 0
                while y < rect.maxY && drawn < 4000 {
                    var x = rect.minX
                    while x < rect.maxX && drawn < 4000 {
                        draw(picture, in: NSRect(origin: CGPoint(x: x, y: y), size: tile), stretch: "Fill")
                        x += tile.width
                        drawn += 1
                    }
                    y += tile.height
                }
            } else {
                draw(picture, in: rect, stretch: stretch)
            }
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    private func draw(_ picture: NSImage, in rect: NSRect, stretch: String) {
        var target = rect
        let size = picture.size
        if size.width > 0, size.height > 0, stretch != "Fill" {
            let scale: CGFloat = switch stretch {
            case "None": 1
            case "UniformToFill": max(rect.width / size.width, rect.height / size.height)
            default: min(rect.width / size.width, rect.height / size.height)
            }
            let fitted = NSSize(width: size.width * scale, height: size.height * scale)
            target = NSRect(x: rect.midX - fitted.width / 2, y: rect.midY - fitted.height / 2, width: fitted.width, height: fitted.height)
        }
        if let gif = picture.representations.first as? NSBitmapImageRep,
           let count = gif.value(forProperty: .frameCount) as? Int, count > 1 {
            let delay = max((gif.value(forProperty: .currentFrameDuration) as? Double) ?? 0.1, 0.02)
            gif.setProperty(.currentFrame, withValue: Int(Date().timeIntervalSince(started) / delay) % count)
        }
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: rect).addClip()
        picture.draw(in: target, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
                     hints: [.interpolation: NSImageInterpolation.high.rawValue])
        NSGraphicsContext.restoreGraphicsState()
    }

    // MARK: - Text

    private func text(of node: ThemeNode) -> String {
        if node.name == "StatusText" { return statusText }
        let raw = node["Text"] ?? node["Content"] ?? node.text
        switch raw {
        case "{Version}": return "\(AppInfo.name) \(AppInfo.version)"
        case "{Common.Cancel}": return "Cancel"
        default: return raw.hasPrefix("{") ? "" : raw
        }
    }

    private func attributed(_ node: ThemeNode) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        switch node["TextAlignment"] ?? "Center" {
        case "Left": paragraph.alignment = .left
        case "Right": paragraph.alignment = .right
        case "Justify": paragraph.alignment = .justified
        default: paragraph.alignment = .center
        }
        if node["TextWrapping"] == nil || node["TextWrapping"] == "NoWrap" { paragraph.lineBreakMode = .byClipping }
        if let height = node.number("LineHeight") {
            paragraph.minimumLineHeight = CGFloat(height)
            paragraph.maximumLineHeight = CGFloat(height)
        }
        var attributes: [NSAttributedString.Key: Any] = [
            .font: font(for: node), .paragraphStyle: paragraph,
            .foregroundColor: color(node["Foreground"]) ?? NSColor.labelColor,
        ]
        if case .solid(let c)? = brush(node, "Foreground") { attributes[.foregroundColor] = c }
        switch node["TextDecorations"] {
        case "Underline", "Baseline": attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
        case "Strikethrough": attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
        default: break
        }
        return NSAttributedString(string: text(of: node), attributes: attributes)
    }

    // MARK: - Layout

    private func isHidden(_ node: ThemeNode) -> Bool { node["Visibility"] == "Collapsed" }

    /// The size an element asks for, excluding its margin.
    private func measure(_ node: ThemeNode, _ available: CGSize) -> CGSize {
        let width = node.number("Width").map { CGFloat($0) }
        let height = node.number("Height").map { CGFloat($0) }
        if let width, let height { return CGSize(width: width, height: height) }
        var natural = CGSize.zero
        switch node.tag {
        case "TextBlock", "MarkdownTextBlock", "Label", "Button":
            let size = attributed(node).boundingRect(
                with: CGSize(width: width ?? available.width, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading]).size
            natural = CGSize(width: ceil(size.width) + 1, height: ceil(size.height))
            if node.tag == "Button" { natural = CGSize(width: max(natural.width + 24, 80), height: natural.height + 12) }
        case "Image":
            let picture = node["Source"].flatMap(image)?.size ?? .zero
            if let width, picture.width > 0 { natural = CGSize(width: width, height: width * picture.height / picture.width) }
            else if let height, picture.height > 0 { natural = CGSize(width: height * picture.width / picture.height, height: height) }
            else { natural = CGSize(width: min(picture.width, available.width), height: min(picture.height, available.height)) }
        case "ProgressBar": natural = CGSize(width: width ?? available.width, height: 4)
        case "ProgressRing": natural = CGSize(width: 40, height: 40)
        default:
            if Self.containers.contains(node.tag) {
                let horizontal = node.tag == "StackPanel" && node["Orientation"] == "Horizontal"
                for child in node.children where !isHidden(child) {
                    let margin = Thickness(child["Margin"])
                    var size = measure(child, available)
                    size.width += CGFloat(margin.left + margin.right)
                    size.height += CGFloat(margin.top + margin.bottom)
                    if node.tag == "StackPanel" {
                        if horizontal { natural = CGSize(width: natural.width + size.width, height: max(natural.height, size.height)) }
                        else { natural = CGSize(width: max(natural.width, size.width), height: natural.height + size.height) }
                    } else {
                        natural = CGSize(width: max(natural.width, size.width), height: max(natural.height, size.height))
                    }
                }
                let padding = Thickness(node["Padding"])
                natural.width += CGFloat(padding.left + padding.right)
                natural.height += CGFloat(padding.top + padding.bottom)
            }
        }
        return CGSize(width: width ?? natural.width, height: height ?? natural.height)
    }

    /// Positions an element inside the slot its parent gave it.
    private func place(_ node: ThemeNode, in slot: NSRect) -> NSRect {
        let margin = Thickness(node["Margin"])
        let box = NSRect(x: slot.minX + margin.left, y: slot.minY + margin.top,
                         width: slot.width - margin.left - margin.right, height: slot.height - margin.top - margin.bottom)
        let desired = measure(node, CGSize(width: max(box.width, 0), height: max(box.height, 0)))
        func axis(_ alignment: String, _ fixed: Bool, _ start: CGFloat, _ available: CGFloat, _ wanted: CGFloat) -> (CGFloat, CGFloat) {
            switch alignment {
            case "Stretch": return fixed ? (start + (available - wanted) / 2, wanted) : (start, max(available, 0))
            case "Center": return (start + (available - wanted) / 2, wanted)
            case "Right", "Bottom": return (start + available - wanted, wanted)
            default: return (start, wanted)
            }
        }
        let (x, width) = axis(node["HorizontalAlignment"] ?? "Left", node["Width"] != nil, box.minX, box.width, desired.width)
        let (y, height) = axis(node["VerticalAlignment"] ?? "Top", node["Height"] != nil, box.minY, box.height, desired.height)
        return NSRect(x: x, y: y, width: width, height: height)
    }

    /// Grid track sizes for "Auto", "*", "2*" and pixel lengths.
    private func tracks(_ definitions: [ThemeNode], key: String, total: CGFloat, auto: (Int) -> CGFloat) -> [CGFloat] {
        guard !definitions.isEmpty else { return [total] }
        var sizes = [CGFloat](repeating: 0, count: definitions.count)
        var stars: [(Int, CGFloat)] = []
        for (index, definition) in definitions.enumerated() {
            let value = (definition[key] ?? "*").trimmingCharacters(in: .whitespaces)
            if value.lowercased() == "auto" { sizes[index] = auto(index) }
            else if value.hasSuffix("*") { stars.append((index, CGFloat(Double(value.dropLast()) ?? 1))) }
            else { sizes[index] = CGFloat(Double(value) ?? 0) }
        }
        let remaining = max(total - sizes.reduce(0, +), 0)
        let weight = stars.reduce(0) { $0 + $1.1 }
        for (index, share) in stars { sizes[index] = weight > 0 ? remaining * share / weight : 0 }
        return sizes
    }

    private func slots(for node: ThemeNode, in content: NSRect) -> [(ThemeNode, NSRect)] {
        let children = node.children.enumerated().filter { !isHidden($0.element) }
            .sorted { ($0.element.number("Panel.ZIndex") ?? 0, $0.offset) < ($1.element.number("Panel.ZIndex") ?? 0, $1.offset) }
            .map(\.element)
        func attached(_ child: ThemeNode, _ key: String, _ fallback: Int) -> Int {
            Int(min(max(child.number(key) ?? Double(fallback), 0), 1000))
        }
        switch node.tag {
        case "StackPanel":
            var offset: CGFloat = 0
            let horizontal = node["Orientation"] == "Horizontal"
            // Stacking follows document order.
            return node.children.filter { !isHidden($0) }.map { child in
                let margin = Thickness(child["Margin"])
                let size = measure(child, content.size)
                let length = horizontal ? size.width + margin.left + margin.right : size.height + margin.top + margin.bottom
                let slot = horizontal
                    ? NSRect(x: content.minX + offset, y: content.minY, width: length, height: content.height)
                    : NSRect(x: content.minX, y: content.minY + offset, width: content.width, height: length)
                offset += length
                return (child, slot)
            }
        case "Canvas":
            return children.map { child in
                let size = measure(child, content.size)
                var x = content.minX
                var y = content.minY
                if let left = child.number("Canvas.Left") { x += left }
                else if let right = child.number("Canvas.Right") { x = content.maxX - right - size.width }
                if let top = child.number("Canvas.Top") { y += top }
                else if let bottom = child.number("Canvas.Bottom") { y = content.maxY - bottom - size.height }
                let margin = Thickness(child["Margin"])
                return (child, NSRect(x: x, y: y, width: size.width + margin.left + margin.right,
                                      height: size.height + margin.top + margin.bottom))
            }
        default:
            let rows = Array((node.properties["RowDefinitions"] ?? []).prefix(100))
            let columns = Array((node.properties["ColumnDefinitions"] ?? []).prefix(100))
            guard node.tag == "Grid", !rows.isEmpty || !columns.isEmpty else { return children.map { ($0, content) } }
            let heights = tracks(rows, key: "Height", total: content.height) { row in
                children.filter { attached($0, "Grid.Row", 0) == row }.map {
                    let m = Thickness($0["Margin"])
                    return measure($0, content.size).height + m.top + m.bottom
                }.max() ?? 0
            }
            let widths = tracks(columns, key: "Width", total: content.width) { column in
                children.filter { attached($0, "Grid.Column", 0) == column }.map {
                    let m = Thickness($0["Margin"])
                    return measure($0, content.size).width + m.left + m.right
                }.max() ?? 0
            }
            return children.map { child in
                func span(_ sizes: [CGFloat], _ index: Int, _ count: Int) -> (CGFloat, CGFloat) {
                    let first = min(index, sizes.count - 1)
                    let last = min(first + max(count, 1), sizes.count)
                    return (sizes[..<first].reduce(0, +), sizes[first..<last].reduce(0, +))
                }
                let (y, height) = span(heights, attached(child, "Grid.Row", 0), attached(child, "Grid.RowSpan", 1))
                let (x, width) = span(widths, attached(child, "Grid.Column", 0), attached(child, "Grid.ColumnSpan", 1))
                return (child, NSRect(x: content.minX + x, y: content.minY + y, width: width, height: height))
            }
        }
    }

    // MARK: - Drawing

    private func transform(_ node: ThemeNode, frame: NSRect, context: CGContext) {
        guard let elements = node.properties["RenderTransform"] ?? node.properties["LayoutTransform"] else { return }
        let origin = (node["RenderTransformOrigin"] ?? "").split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        let anchor = origin.count == 2
            ? CGPoint(x: frame.minX + frame.width * origin[0], y: frame.minY + frame.height * origin[1]) : frame.origin
        func apply(_ element: ThemeNode, depth: Int) {
            if element.tag == "TransformGroup" {
                // Core Graphics applies the last concatenation first.
                (element.children + (element.properties["Children"] ?? [])).reversed().forEach { apply($0, depth: depth + 1) }
                return
            }
            let centre = CGPoint(x: anchor.x + (element.number("CenterX") ?? 0), y: anchor.y + (element.number("CenterY") ?? 0))
            context.translateBy(x: centre.x, y: centre.y)
            switch element.tag {
            case "RotateTransform": context.rotate(by: CGFloat(element.number("Angle") ?? 0) * .pi / 180)
            case "ScaleTransform": context.scaleBy(x: element.number("ScaleX") ?? 1, y: element.number("ScaleY") ?? 1)
            case "SkewTransform":
                context.concatenate(CGAffineTransform(a: 1, b: tan((element.number("AngleY") ?? 0) * .pi / 180),
                                                      c: tan((element.number("AngleX") ?? 0) * .pi / 180), d: 1, tx: 0, ty: 0))
            case "TranslateTransform": context.translateBy(x: element.number("X") ?? 0, y: element.number("Y") ?? 0)
            default: break
            }
            context.translateBy(x: -centre.x, y: -centre.y)
        }
        elements.reversed().forEach { apply($0, depth: 0) }
    }

    private func shadow(_ node: ThemeNode) -> NSShadow? {
        guard let effect = node.properties["Effect"]?.first, effect.tag == "DropShadowEffect" else { return nil }
        let direction = (effect.number("Direction") ?? 315) * .pi / 180
        let depth = (effect.number("ShadowDepth") ?? 5) * Double(scale)
        let shadow = NSShadow()
        shadow.shadowBlurRadius = CGFloat(effect.number("BlurRadius") ?? 5) * scale
        // Shadow offsets are in unflipped device space.
        shadow.shadowOffset = NSSize(width: cos(direction) * depth, height: sin(direction) * depth)
        shadow.shadowColor = (color(effect["Color"]) ?? .black).withAlphaComponent(CGFloat(effect.number("Opacity") ?? 1))
        return shadow
    }

    private func render(_ node: ThemeNode, frame: NSRect, context: CGContext, depth: Int) {
        guard depth < 40, node["Visibility"] != "Hidden" else { return }
        context.saveGState()
        defer { context.restoreGState() }
        transform(node, frame: frame, context: context)
        var opacity = node.number("Opacity") ?? 1
        if node["IsEnabled"] == "False" { opacity *= 0.4 }
        let effect = shadow(node)
        let layered = opacity < 1 || effect != nil
        if opacity < 1 { context.setAlpha(CGFloat(max(opacity, 0))) }
        effect?.set()
        if layered { context.beginTransparencyLayer(auxiliaryInfo: nil) }
        defer { if layered { context.endTransparencyLayer() } }

        let radius = CGFloat((node["CornerRadius"]?.split(separator: ",").first).flatMap { Double($0) } ?? 0)
        let outline = NSBezierPath(roundedRect: frame, xRadius: radius, yRadius: radius)

        switch node.tag {
        case "Rectangle", "Ellipse":
            let rx = CGFloat(node.number("RadiusX") ?? 0)
            let path = node.tag == "Ellipse" ? NSBezierPath(ovalIn: frame)
                : NSBezierPath(roundedRect: frame, xRadius: rx, yRadius: CGFloat(node.number("RadiusY") ?? Double(rx)))
            if let paint = brush(node, "Fill") { fill(paint, path, in: frame) }
            stroke(node, path)
        case "Line":
            let path = NSBezierPath()
            path.move(to: CGPoint(x: frame.minX + (node.number("X1") ?? 0), y: frame.minY + (node.number("Y1") ?? 0)))
            path.line(to: CGPoint(x: frame.minX + (node.number("X2") ?? 0), y: frame.minY + (node.number("Y2") ?? 0)))
            stroke(node, path)
        case "Image":
            if radius > 0 { outline.addClip() }
            if let picture = node["Source"].flatMap(image) { draw(picture, in: frame, stretch: node["Stretch"] ?? "Uniform") }
        case "ProgressBar":
            drawProgressBar(node, frame: frame, radius: radius > 0 ? radius : min(frame.height / 2, 4))
        case "ProgressRing":
            drawProgressRing(node, frame: frame)
        case "TextBlock", "MarkdownTextBlock", "Label":
            if let paint = brush(node, "Background") { fill(paint, outline, in: frame) }
            attributed(node).draw(with: frame, options: [.usesLineFragmentOrigin, .usesFontLeading])
        case "Button":
            // Only the cancel button does anything.
            (color(node["Background"]) ?? .quaternaryLabelColor).setFill()
            NSBezierPath(roundedRect: frame, xRadius: 6, yRadius: 6).fill()
            let label = attributed(node)
            let height = label.size().height
            label.draw(with: frame.insetBy(dx: 4, dy: (frame.height - height) / 2), options: [.usesLineFragmentOrigin])
            if node.name == "CancelButton" {
                cancelFrames.append(frame)
                cancelTransform = context.ctm
            }
        default:
            guard Self.containers.contains(node.tag) else { return }
            if let paint = brush(node, "Background") { fill(paint, outline, in: frame) }
            let border = Thickness(node["BorderThickness"])
            if let paint = color(node["BorderBrush"]), border.top > 0 {
                paint.setStroke()
                let path = NSBezierPath(roundedRect: frame.insetBy(dx: border.left / 2, dy: border.top / 2),
                                        xRadius: radius, yRadius: radius)
                path.lineWidth = border.top
                path.stroke()
            }
            if radius > 0 { outline.addClip() }
            let padding = Thickness(node["Padding"])
            let content = NSRect(x: frame.minX + padding.left, y: frame.minY + padding.top,
                                 width: max(frame.width - padding.left - padding.right, 0),
                                 height: max(frame.height - padding.top - padding.bottom, 0))
            for (child, slot) in slots(for: node, in: content) {
                render(child, frame: place(child, in: slot), context: context, depth: depth + 1)
            }
        }
    }

    private func stroke(_ node: ThemeNode, _ path: NSBezierPath) {
        guard let paint = color(node["Stroke"]) else { return }
        paint.setStroke()
        path.lineWidth = CGFloat(node.number("StrokeThickness") ?? 1)
        path.stroke()
    }

    private func isIndeterminate(_ node: ThemeNode) -> Bool {
        // The primary controls always show real progress.
        node["IsIndeterminate"] == "True" && node.name?.hasPrefix("PrimaryProgress") != true
    }

    private func drawProgressBar(_ node: ThemeNode, frame: NSRect, radius: CGFloat) {
        let track = NSBezierPath(roundedRect: frame, xRadius: radius, yRadius: radius)
        if let paint = brush(node, "Background") { fill(paint, track, in: frame) }
        else { NSColor.gray.withAlphaComponent(0.2).setFill(); track.fill() }
        NSGraphicsContext.saveGraphicsState()
        track.addClip()
        var bar = frame
        if isIndeterminate(node) {
            let phase = CGFloat(Date().timeIntervalSince(started).truncatingRemainder(dividingBy: 1.5) / 1.5)
            bar.size.width = frame.width * 0.35
            bar.origin.x = frame.minX - bar.width + (frame.width + bar.width) * phase
        } else {
            bar.size.width = frame.width * CGFloat(progress)
        }
        fill(brush(node, "Foreground") ?? .solid(.controlAccentColor), NSBezierPath(roundedRect: bar, xRadius: radius, yRadius: radius), in: bar)
        NSGraphicsContext.restoreGraphicsState()
    }

    private func drawProgressRing(_ node: ThemeNode, frame: NSRect) {
        let thickness = min(frame.width, frame.height) / 10
        let centre = CGPoint(x: frame.midX, y: frame.midY)
        let radius = min(frame.width, frame.height) / 2 - thickness
        guard radius > 0 else { return }
        let track = NSBezierPath(ovalIn: NSRect(x: centre.x - radius, y: centre.y - radius, width: radius * 2, height: radius * 2))
        track.lineWidth = thickness
        NSColor.gray.withAlphaComponent(0.2).setStroke()
        track.stroke()
        let spin = isIndeterminate(node)
        let start = spin ? CGFloat(Date().timeIntervalSince(started).truncatingRemainder(dividingBy: 1)) * 360 - 90 : -90
        let sweep = spin ? 90 : CGFloat(progress) * 360
        guard sweep > 0 else { return }
        let arc = NSBezierPath()
        arc.appendArc(withCenter: centre, radius: radius, startAngle: start, endAngle: start + sweep, clockwise: false)
        arc.lineWidth = thickness
        arc.lineCapStyle = .round
        (color(node["Foreground"]) ?? .controlAccentColor).setStroke()
        arc.stroke()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        cancelFrames.removeAll()
        context.saveGState()
        context.scaleBy(x: scale, y: scale)
        let frame = NSRect(x: 0, y: 0, width: theme.width, height: theme.height)
        let radius = CGFloat(theme.root.number("CornerRadius") ?? 8)
        let outline = NSBezierPath(roundedRect: frame, xRadius: radius, yRadius: radius)
        outline.addClip()
        fill(brush(theme.root, "Background") ?? .solid(.windowBackgroundColor), outline, in: frame)
        var root = theme.root
        root.attributes["Background"] = nil
        root.properties["Background"] = nil
        // The root's margin pads its content.
        let margin = Thickness(root["Margin"])
        let content = NSRect(x: margin.left, y: margin.top, width: frame.width - margin.left - margin.right,
                             height: frame.height - margin.top - margin.bottom)
        for (child, slot) in slots(for: root, in: content) {
            render(child, frame: place(child, in: slot), context: context, depth: 0)
        }
        context.restoreGState()
    }

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let logical = CGPoint(x: point.x / scale, y: point.y / scale)
        if cancelFrames.contains(where: { $0.contains(logical) }) { onCancel?() }
    }
}
