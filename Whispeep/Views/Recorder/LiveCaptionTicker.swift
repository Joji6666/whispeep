import SwiftUI

// MARK: - Caption line

/// One sentence as it is detected, optionally tagged with the speaker who said it.
struct CaptionLine: Identifiable, Equatable {
    let id: UUID
    var text: String
    var speakerId: String?

    init(id: UUID = UUID(), text: String, speakerId: String? = nil) {
        self.id = id
        self.text = text
        self.speakerId = speakerId
    }
}

// MARK: - Ticker

/// The translucent ticker under the chick: the newest three sentences, brightest
/// at the bottom, dissolving upwards.
///
/// Three fixed slots instead of a growing stack — a stack that inserts and removes
/// rows squeezes the text mid-animation and clips the oldest line. Slots keep the
/// card a constant height and let the text cross-fade in place.
struct LiveCaptionTicker: View {
    var lines: [CaptionLine]
    var isActive: Bool
    var placeholder: String = "듣는 중"

    @State private var bump: CGFloat = 0

    private static let rowHeight: CGFloat = 21

    /// Always three entries, oldest first. Empty slots stay blank so the card
    /// doesn't jump when the first sentences arrive.
    private var slots: [CaptionLine?] {
        let tail = Array(lines.suffix(3))
        var result = [CaptionLine?](repeating: nil, count: 3)
        for (offset, line) in tail.enumerated() {
            result[3 - tail.count + offset] = line
        }
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if lines.isEmpty {
                placeholderRow
                    .frame(height: Self.rowHeight * 3 + 18, alignment: .center)
            } else {
                ForEach(0..<3, id: \.self) { index in
                    slot(slots[index], depth: 2 - index)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.vertical, 17)
        .glassPanel(radius: 30, tint: Aura.glassTint.opacity(0.55))
        .offset(y: bump)
        .onChange(of: lines.count) { _, _ in
            bump = 4
            withAnimation(.spring(response: 0.45, dampingFraction: 0.78)) { bump = 0 }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            lines.isEmpty ? placeholder : lines.suffix(3).map(\.text).joined(separator: ", ")
        )
    }

    // MARK: Slots

    private func slot(_ line: CaptionLine?, depth: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Circle()
                .fill(line.map { SpeakerPalette.color(for: $0.speakerId ?? "") } ?? .clear)
                .frame(width: 6, height: 6)
                .offset(y: -1)
                .opacity(line == nil ? 0 : 1)

            Text(line?.text ?? " ")
                .font(WType.bodyTight)
                .foregroundStyle(Ink.ink)
                .lineLimit(1)
                .truncationMode(.tail)
                .contentTransition(.opacity)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: Self.rowHeight)
        .opacity(Self.opacity(for: depth))
        .scaleEffect(1 - 0.012 * Double(depth), anchor: .leading)
        .animation(.easeInOut(duration: 0.26), value: line?.text)
    }

    private var placeholderRow: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(isActive ? Ink.accent : Ink.inkTertiary)
                .frame(width: 6, height: 6)
                .opacity(isActive ? 0.9 : 0.5)

            Text(placeholder)
                .font(WType.bodyTight)
                .foregroundStyle(Ink.inkSecondary)

            Text("…")
                .font(WType.bodyTight)
                .foregroundStyle(Ink.inkTertiary)
        }
        .opacity(0.62)
    }

    // MARK: Depth curve

    /// Bottom line 80%, then progressively fainter going up.
    static func opacity(for depth: Int) -> Double {
        switch depth {
        case 0: return 0.80
        case 1: return 0.42
        default: return 0.22
        }
    }
}

#Preview("Ticker") {
    ZStack {
        Ink.paper.ignoresSafeArea()
        LiveCaptionTicker(
            lines: [
                CaptionLine(text: "회의를 시작하겠습니다", speakerId: "SPEAKER_00"),
                CaptionLine(text: "이번 회의 안건은 세 가지입니다", speakerId: "SPEAKER_01"),
                CaptionLine(text: "자, 김민수 씨부터 의견 말해 주세요", speakerId: "SPEAKER_00"),
            ],
            isActive: true
        )
        .padding(24)
    }
}
