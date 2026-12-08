import SwiftUI

// MARK: - Color helpers

extension UIColor {
    convenience init(rgb: UInt32) {
        self.init(
            red: CGFloat((rgb >> 16) & 0xFF) / 255.0,
            green: CGFloat((rgb >> 8) & 0xFF) / 255.0,
            blue: CGFloat(rgb & 0xFF) / 255.0,
            alpha: 1.0
        )
    }
}

extension Color {
    /// Adaptive color that resolves to a different hex value per interface style.
    init(light: UInt32, dark: UInt32) {
        self.init(uiColor: UIColor { traits in
            UIColor(rgb: traits.userInterfaceStyle == .dark ? dark : light)
        })
    }
}

// MARK: - Palette

/// Whispeep is built on warm paper tones and a single amber accent.
/// Everything else stays neutral so the transcript itself carries the color.
enum Ink {
    static let paper = Color(light: 0xFAF7F1, dark: 0x111010)
    static let surface = Color(light: 0xFFFDFA, dark: 0x1B1917)
    static let surfaceRaised = Color(light: 0xFFFFFF, dark: 0x232020)
    static let ink = Color(light: 0x1E1B17, dark: 0xF3EEE5)
    static let inkSecondary = Color(light: 0x8C8378, dark: 0x9C948A)
    static let inkTertiary = Color(light: 0xB3AA9E, dark: 0x6E665C)
    static let hairline = Color(light: 0xE9E2D6, dark: 0x2B2825)
    static let accent = Color(light: 0xD9A03C, dark: 0xEDB75A)
    static let accentSoft = Color(light: 0xF6E7C8, dark: 0x3A2F1C)
    static let beak = Color(light: 0xE08148, dark: 0xF09456)
    static let danger = Color(light: 0xB2543F, dark: 0xD8775F)
    static let mint = Color(light: 0x5E8C77, dark: 0x7FB295)
    /// Headphones are a physical object, so they stay dark in both appearances
    /// instead of inverting with `ink`.
    static let headphone = Color(light: 0x241F1A, dark: 0x3A332B)

    // Chick illustration. Flat fills, no gradients — the shape carries the drawing.
    static let chick = Color(light: 0xF8C948, dark: 0xF3C246)
    static let chickShade = Color(light: 0xEFBB3E, dark: 0xE0B038)
    static let chickBeak = Color(light: 0xEE8B2C, dark: 0xEE8B2C)
    static let chickEye = Color(light: 0x4A2410, dark: 0x3A1B0B)
    static let headset = Color(light: 0x2E2E38, dark: 0x1C1C24)
}

// MARK: - Aura

/// The pastel wash behind the recording stage: lavender, rose and sky, kept
/// desaturated so the yellow chick is the only saturated thing on screen.
enum Aura {
    static let lavender = Color(light: 0xD7D1F3, dark: 0x2B2540)
    static let rose = Color(light: 0xF9D0DD, dark: 0x3B2431)
    static let sky = Color(light: 0xC9DDF7, dark: 0x1F2B3E)
    static let cream = Color(light: 0xFDF7EE, dark: 0x262019)
    static let veil = Color(light: 0xFFFFFF, dark: 0x0E0D11)

    // Deeper versions used only inside the listening bloom, so the halo reads
    // as colour instead of melting into the backdrop.
    static let lavenderDeep = Color(light: 0xA293EE, dark: 0x5B4FA8)
    static let roseDeep = Color(light: 0xF193B8, dark: 0x9C4E69)
    static let skyDeep = Color(light: 0x86B4EF, dark: 0x3F6BA8)

    /// Tint for frosted panels. White in light mode, near-charcoal in dark, so
    /// the same call produces milk-glass on paper and smoked glass at night.
    static let glassTint = Color(light: 0xFFFFFF, dark: 0x2E2E3A)
}

// MARK: - Speaker colors

/// Calm, desaturated tags so six speakers stay distinguishable without shouting.
enum SpeakerPalette {
    private static let lightHex: [UInt32] = [0x6F86A6, 0x7A9A7E, 0xB47B63, 0x96718F, 0x5F938F, 0xB39A5B]
    private static let darkHex: [UInt32] = [0x8FA6C6, 0x97B79B, 0xD0977E, 0xB48FAC, 0x7FB3AF, 0xCDB577]

    static let count = 6

    static func color(index: Int) -> Color {
        let i = ((index % count) + count) % count
        return Color(light: lightHex[i], dark: darkHex[i])
    }

    /// Deterministic index so a speaker keeps the same tag color across launches.
    static func index(for speakerId: String) -> Int {
        var hash: UInt32 = 5381
        for scalar in speakerId.unicodeScalars {
            hash = (hash &* 33) &+ scalar.value
        }
        return Int(hash % UInt32(count))
    }

    static func color(for speakerId: String) -> Color {
        color(index: index(for: speakerId))
    }
}

// MARK: - Typography

enum WType {
    static func display(_ size: CGFloat) -> Font {
        .system(size: size, weight: .semibold, design: .rounded)
    }

    static func numeral(_ size: CGFloat, weight: Font.Weight = .medium) -> Font {
        .system(size: size, weight: weight, design: .rounded).monospacedDigit()
    }

    static func label(_ size: CGFloat = 11, weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight)
    }

    static let body = Font.system(size: 16, weight: .regular)
    static let bodyTight = Font.system(size: 15, weight: .regular)
    static let caption = Font.system(size: 12, weight: .regular)
    static let mono = Font.system(size: 11, weight: .medium, design: .monospaced)
}

// MARK: - Shared view modifiers

struct CardBackground: ViewModifier {
    var padding: CGFloat = 16
    var radius: CGFloat = 20

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(Ink.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(Ink.hairline, lineWidth: 1)
            )
    }
}

extension View {
    func card(padding: CGFloat = 16, radius: CGFloat = 20) -> some View {
        modifier(CardBackground(padding: padding, radius: radius))
    }

    /// Small uppercase meta label used above values.
    func metaLabel() -> some View {
        self.font(WType.label(10.5, weight: .semibold))
            .tracking(0.8)
            .textCase(.uppercase)
            .foregroundStyle(Ink.inkTertiary)
    }
}

// MARK: - Liquid glass

/// Rounded "liquid glass" surface.
///
/// On iOS 26 and later this is the real thing (`glassEffect`), so it refracts the
/// content behind it. Before that it falls back to a frosted material with the
/// usual hairline, which reads the same at a glance but doesn't refract.
struct GlassPanel: ViewModifier {
    var radius: CGFloat = 28
    var tint: Color?
    var interactive: Bool = false

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
    }

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            let glass: Glass = {
                var base: Glass = tint.map { Glass.regular.tint($0) } ?? .regular
                if interactive { base = base.interactive() }
                return base
            }()
            content.glassEffect(glass, in: shape)
        } else {
            content
                .background(.ultraThinMaterial, in: shape)
                .background(
                    shape.fill(tint?.opacity(0.16) ?? Color.white.opacity(0.28))
                )
                .overlay(
                    shape.strokeBorder(Ink.hairline.opacity(0.9), lineWidth: 1)
                )
        }
    }
}

extension View {
    /// Rounded glass surface used for the recording screen's cards, pills and buttons.
    func glassPanel(radius: CGFloat = 28, tint: Color? = nil, interactive: Bool = false) -> some View {
        modifier(GlassPanel(radius: radius, tint: tint, interactive: interactive))
    }
}
