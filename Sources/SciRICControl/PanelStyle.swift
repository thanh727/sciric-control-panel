import AppKit
import SwiftUI

enum PanelSection: String, CaseIterable, Identifiable {
    case overview, modules, cro, cee, updates, diagnostics, preferences

    var id: Self { self }

    func title(in language: PanelLanguage) -> String {
        language.text("nav." + rawValue)
    }

    var symbol: String {
        switch self {
        case .overview: "rectangle.split.2x2"
        case .modules: "square.stack.3d.up"
        case .cro: "gauge.with.dots.needle.50percent"
        case .cee: "brain"
        case .updates: "arrow.clockwise"
        case .diagnostics: "stethoscope"
        case .preferences: "slider.horizontal.3"
        }
    }
}

enum PanelPalette {
    static let background = adaptive(0xFFFFFF, 0x1B212C)
    static let inset = adaptive(0xF7F9FC, 0x171D27)
    static let sidebarTop = adaptive(0xE9EFF7, 0x233246)
    static let sidebar = adaptive(0xEFF3F8, 0x222C3A)
    static let selected = adaptive(0xD4E5FB, 0x314967)
    static let highlight = adaptive(0xDAEBFF, 0x1B4168)
    static let text = adaptive(0x142338, 0xF1F5FC)
    static let secondary = adaptive(0x5A6B81, 0xAEBCD1)
    static let border = adaptive(0xDEE5ED, 0x3B4658)
    static let accent = adaptive(0x105DC2, 0x83BAFF)
    static let control = rgb(0x136ADC)
    static let positive = adaptive(0x137856, 0x6ED9B7)
    static let warning = adaptive(0x9A5705, 0xFFBE73)
    static let danger = adaptive(0xB7343D, 0xFF979C)

    static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let value = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return nsColor(value)
        })
    }

    static func rgb(_ value: UInt32) -> Color { Color(nsColor: nsColor(value)) }

    private static func nsColor(_ value: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((value >> 16) & 255) / 255,
                green: CGFloat((value >> 8) & 255) / 255,
                blue: CGFloat(value & 255) / 255, alpha: 1)
    }
}

enum PanelTone {
    case blue, teal, purple, orange, rose, slate

    var ink: Color {
        switch self {
        case .blue: PanelPalette.adaptive(0x0C65CE, 0x8EC6FF)
        case .teal: PanelPalette.adaptive(0x008671, 0x65E0C9)
        case .purple: PanelPalette.adaptive(0x7750C9, 0xC5A5FF)
        case .orange: PanelPalette.adaptive(0xB85A16, 0xFFC68A)
        case .rose: PanelPalette.adaptive(0xC54375, 0xFF9BBD)
        case .slate: PanelPalette.secondary
        }
    }

    var wash: Color {
        switch self {
        case .blue: PanelPalette.adaptive(0xE3EFFF, 0x1F3E60)
        case .teal: PanelPalette.adaptive(0xDCF5F0, 0x14443E)
        case .purple: PanelPalette.adaptive(0xF0E9FF, 0x3C2F5B)
        case .orange: PanelPalette.adaptive(0xFFF0DC, 0x4B351E)
        case .rose: PanelPalette.adaptive(0xFFE5F1, 0x552840)
        case .slate: PanelPalette.sidebar
        }
    }
}

struct PanelLogo: View {
    @Environment(\.colorScheme) private var scheme
    private static let image = Bundle.main.url(forResource: "sciric-logo", withExtension: "png")
        .flatMap { NSImage(contentsOf: $0) }

    let width: CGFloat

    var body: some View {
        if let image = Self.image {
            Image(nsImage: image)
                .resizable()
                .renderingMode(scheme == .dark ? .template : .original)
                .aspectRatio(contentMode: .fit)
                .foregroundStyle(.white)
                .frame(width: width)
                .accessibilityLabel("SciRIC")
        } else {
            Label("SciRIC", systemImage: "building.columns")
                .font(.title2.bold())
                .foregroundStyle(PanelPalette.accent)
        }
    }
}

struct PanelIcon: View {
    let symbol: String
    var tone: PanelTone = .blue

    var body: some View {
        PanelGlyph(symbol: symbol)
            .font(.system(size: 17, weight: .medium))
            .foregroundStyle(tone.ink)
            .frame(width: 36, height: 36)
            .background(tone.wash, in: RoundedRectangle(cornerRadius: 10))
            .accessibilityHidden(true)
    }
}

struct PanelGlyph: View {
    let symbol: String

    var body: some View {
        if symbol == "feather" || symbol == "dna" {
            Canvas { context, size in
                let scale = min(size.width, size.height) / 24
                let drawing = symbol == "feather" ? feather : helix
                context.stroke(drawing.applying(.init(scaleX: scale, y: scale)), with: .foreground,
                               style: StrokeStyle(lineWidth: 1.7 * scale, lineCap: .round, lineJoin: .round))
            }
            .frame(width: 19, height: 19)
        } else {
            Image(systemName: symbol)
        }
    }

    private var feather: Path {
        Path { path in
            path.move(to: CGPoint(x: 5, y: 19))
            path.addQuadCurve(to: CGPoint(x: 8, y: 10), control: CGPoint(x: 5, y: 12))
            path.addQuadCurve(to: CGPoint(x: 15, y: 3), control: CGPoint(x: 10, y: 7))
            path.addQuadCurve(to: CGPoint(x: 21, y: 9), control: CGPoint(x: 22, y: 0))
            path.addQuadCurve(to: CGPoint(x: 13, y: 18), control: CGPoint(x: 18, y: 15))
            path.addQuadCurve(to: CGPoint(x: 5, y: 19), control: CGPoint(x: 10, y: 20))
            path.move(to: CGPoint(x: 3, y: 21))
            path.addLine(to: CGPoint(x: 16, y: 8))
            path.move(to: CGPoint(x: 9, y: 15))
            path.addLine(to: CGPoint(x: 15, y: 15))
        }
    }

    private var helix: Path {
        Path { path in
            for strand in [-1.0, 1.0] {
                for tick in 0...32 {
                    let t = Double(tick) / 32
                    let point = CGPoint(x: 3 + 18 * t, y: 12 + strand * 5 * cos(t * .pi * 2))
                    if tick == 0 { path.move(to: point) }
                    else { path.addLine(to: point) }
                }
            }
            for t in [0.0, 0.13, 0.43, 0.57, 0.87, 1.0] {
                let width = abs(5 * cos(t * .pi * 2))
                path.move(to: CGPoint(x: 3 + 18 * t, y: 12 - width))
                path.addLine(to: CGPoint(x: 3 + 18 * t, y: 12 + width))
            }
        }.applying(CGAffineTransform(translationX: -12, y: -12)
            .concatenating(.init(rotationAngle: -.pi / 4))
            .concatenating(.init(translationX: 12, y: 12)))
    }
}

struct PanelSurface<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(PanelPalette.background, in: RoundedRectangle(cornerRadius: 13))
            .overlay {
                RoundedRectangle(cornerRadius: 13).strokeBorder(PanelPalette.border)
                    .allowsHitTesting(false)
            }
    }
}

struct PanelHeading: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.system(size: 15, weight: .semibold))
            .accessibilityAddTraits(.isHeader)
    }
}

struct PanelCard<Content: View>: View {
    let title: String
    let symbol: String
    @ViewBuilder let content: Content

    var body: some View {
        PanelSurface {
            VStack(alignment: .leading, spacing: 11) {
                Label(title, systemImage: symbol)
                    .font(.system(size: 15, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                content
            }
            .padding(15)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct PanelSetting<Control: View>: View {
    let title: String
    var detail: String? = nil
    var symbol: String? = nil
    var tone: PanelTone = .blue
    @ViewBuilder let control: Control

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                description.frame(minWidth: 115, alignment: .leading)
                Spacer(minLength: 8)
                control.fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .leading, spacing: 9) {
                description
                control
            }
        }
        .padding(.vertical, 11)
        .padding(.horizontal, 15)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var description: some View {
        HStack(spacing: 12) {
            if let symbol { PanelIcon(symbol: symbol, tone: tone) }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13.5, weight: .semibold))
                if let detail {
                    Text(detail)
                        .font(.system(size: 12))
                        .foregroundStyle(PanelPalette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

struct PanelStatusRow: View {
    let title: String
    let value: String
    var symbol: String? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            if let symbol { Image(systemName: symbol).accessibilityHidden(true) }
            Text(title)
            Spacer(minLength: 12)
            Text(value)
                .foregroundStyle(PanelPalette.secondary)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
    }
}

struct PanelRule: View {
    var body: some View { Rectangle().fill(PanelPalette.border).frame(height: 1) }
}

struct PanelHint: View {
    let text: String
    var symbol = "info.circle"

    var body: some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            PanelGlyph(symbol: symbol)
                .foregroundStyle(PanelPalette.accent)
                .accessibilityHidden(true)
        }
        .font(.system(size: 12))
        .foregroundStyle(PanelPalette.secondary)
    }
}

struct PanelNote<Content: View>: View {
    let symbol: String
    @ViewBuilder let content: Content

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(PanelPalette.accent)
                .accessibilityHidden(true)
            content.frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 12.5))
        .foregroundStyle(PanelPalette.secondary)
        .padding(.vertical, 12)
        .padding(.horizontal, 15)
        .background(PanelPalette.sidebar, in: RoundedRectangle(cornerRadius: 12))
    }
}

struct PanelStatusBadge: View {
    let text: String
    let symbol: String
    var color: Color = PanelPalette.secondary

    var body: some View {
        Label(text, systemImage: symbol)
            .font(.system(size: 12))
            .foregroundStyle(color)
    }
}

struct PanelActionStyle: ButtonStyle {
    enum Kind { case normal, primary, banner, link }
    var kind: Kind = .normal
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(ink)
            .padding(.horizontal, kind == .link ? 2 : 12)
            .padding(.vertical, kind == .link ? 4 : 7)
            .frame(minHeight: kind == .link ? 25 : 33)
            .background(kind == .link ? Color.clear : fill, in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(kind == .normal ? PanelPalette.border : .clear)
                    .allowsHitTesting(false)
            }
            .opacity(!enabled ? 0.48 : configuration.isPressed ? 0.76 : 1)
    }

    private var ink: Color {
        switch kind {
        case .normal: PanelPalette.text
        case .primary: .white
        case .banner: PanelPalette.rgb(0x154474)
        case .link: PanelPalette.accent
        }
    }

    private var fill: Color {
        switch kind {
        case .primary: PanelPalette.control
        case .banner: .white
        case .normal, .link: PanelPalette.background
        }
    }
}

struct PanelHero<Action: View>: View {
    let caption: String
    let symbol: String
    let title: String
    let subtitle: String
    @ViewBuilder let action: Action

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Label(caption, systemImage: symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(PanelPalette.rgb(0xD7EAFF))
            Text(title)
                .font(.system(size: 23, weight: .semibold))
                .tracking(-0.65)
                .foregroundStyle(.white)
                .accessibilityAddTraits(.isHeader)
            Text(subtitle)
                .font(.system(size: 13))
                .foregroundStyle(PanelPalette.rgb(0xE0EDFF))
                .fixedSize(horizontal: false, vertical: true)
            action
        }
        .padding(.vertical, 19)
        .padding(.horizontal, 22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            LinearGradient(stops: [
                .init(color: PanelPalette.rgb(0x0E325B), location: 0),
                .init(color: PanelPalette.rgb(0x114F93), location: 0.65),
                .init(color: PanelPalette.rgb(0x1366A9), location: 1),
            ], startPoint: .topLeading, endPoint: .bottomTrailing)
            .overlay { HelixPattern().accessibilityHidden(true) }
        }
        .clipShape(RoundedRectangle(cornerRadius: 15))
    }
}

private struct HelixPattern: View {
    var body: some View {
        Canvas { context, size in
            let width = size.width * (size.width < 525 ? 0.51 : 0.60)
            let height = size.height
            let origin = size.width - width
            let gradient = Gradient(stops: [
                .init(color: .clear, location: 0),
                .init(color: PanelPalette.rgb(0x45B2FF).opacity(0.58), location: 0.32),
                .init(color: PanelPalette.rgb(0x74ECEB).opacity(0.98), location: 0.83),
                .init(color: PanelPalette.rgb(0x37BDF5).opacity(0.70), location: 1),
            ])
            let shade = GraphicsContext.Shading.linearGradient(gradient,
                startPoint: CGPoint(x: origin, y: 0), endPoint: CGPoint(x: size.width, y: 0))
            var marks = context
            if size.width < 525 { marks.opacity = 0.62 }

            for row in 0..<28 {
                let fraction = Double(row) / 27
                let wave = Path { path in
                    for index in 0...155 {
                        let t = Double(index) / 155
                        let a = t * 6.4 + fraction * 1.85
                        let point = CGPoint(x: origin + width * t, y: height * (
                            0.59 + 0.35 * sin(a - 0.05) + 0.2 * (fraction - 0.5) + 0.045 * sin(3 * a + fraction)
                        ))
                        if index == 0 { path.move(to: point) }
                        else { path.addLine(to: point) }
                    }
                }
                var layer = marks
                layer.opacity *= 0.27 + 0.28 * pow(cos(fraction * 4.2), 2)
                layer.stroke(wave, with: shade, lineWidth: 0.69)
            }
            for index in 0..<66 {
                let t = Double(index) / 65
                let a = t * 8.5 - 1.1
                let x = origin + width * t
                let y = height * (0.52 + 0.11 * cos(t * 4.3))
                let depth = cos(a)
                let distance = sin(a) * height * (0.25 + 0.085 * sin(t * 2.6))
                var rung = marks
                rung.opacity *= 0.46
                for offset in stride(from: 5.0, to: 2 * abs(distance), by: 5.0) {
                    let direction = distance < 0 ? -1.0 : 1.0
                    rung.fill(dot(x: x, y: y - distance + direction * offset, radius: 0.76), with: shade)
                }
                for strand in [-1.0, 1.0] {
                    var bead = marks
                    bead.opacity *= 0.75 + depth * strand * 0.24
                    bead.fill(dot(x: x, y: y + strand * distance, radius: 1.85 + strand * depth * 0.79), with: shade)
                }
            }
        }
        .allowsHitTesting(false)
    }

    private func dot(x: CGFloat, y: CGFloat, radius: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
    }
}
