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
