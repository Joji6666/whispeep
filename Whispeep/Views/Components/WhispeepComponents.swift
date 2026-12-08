import SwiftUI

// MARK: - Chick mark

/// Whispeep's whole identity: a tiny bird, quietly listening.
struct ChickMark: View {
    var size: CGFloat = 22
    var animated: Bool = false

    @State private var tilt: Double = 0

    var body: some View {
        ZStack {
            // Body
            Circle()
                .fill(
                    LinearGradient(
                        colors: [Ink.accent, Ink.beak.opacity(0.92)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: size * 0.82, height: size * 0.82)
                .offset(y: size * 0.06)

            // Crest
            Capsule()
                .fill(Ink.beak)
                .frame(width: size * 0.10, height: size * 0.22)
                .rotationEffect(.degrees(-18))
                .offset(x: -size * 0.04, y: -size * 0.36)

            // Eye
            Circle()
                .fill(Ink.ink)
                .frame(width: size * 0.13, height: size * 0.13)
                .offset(x: size * 0.14, y: -size * 0.02)

            // Beak
            BeakShape()
                .fill(Ink.beak)
                .frame(width: size * 0.26, height: size * 0.20)
                .offset(x: size * 0.40, y: size * 0.08)

            // Wing
            Capsule()
                .fill(Ink.ink.opacity(0.14))
                .frame(width: size * 0.30, height: size * 0.16)
                .rotationEffect(.degrees(20))
                .offset(x: -size * 0.18, y: size * 0.14)
        }
        .frame(width: size, height: size)
        .rotationEffect(.degrees(tilt))
        .onAppear {
            guard animated else { return }
            withAnimation(.easeInOut(duration: 1.6).repeatForever(autoreverses: true)) {
                tilt = 6
            }
        }
    }
}

struct BeakShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

// MARK: - Waveform

/// Rolling level meter used while recording.
struct WaveformView: View {
    var levels: [Float]
    var color: Color = Ink.accent
    var barWidth: CGFloat = 3
    var spacing: CGFloat = 3
    var maxHeight: CGFloat = 64

    var body: some View {
        HStack(alignment: .center, spacing: spacing) {
            ForEach(Array(levels.enumerated()), id: \.offset) { index, level in
                let boost = CGFloat(level)
                Capsule()
                    .fill(color.opacity(0.25 + 0.75 * Double(min(boost * 2.2, 1))))
                    .frame(width: barWidth, height: max(3, maxHeight * min(0.08 + boost * 1.5, 1)))
            }
        }
        .frame(height: maxHeight)
        .animation(.easeOut(duration: 0.12), value: levels)
    }
}

/// Static mini waveform for list rows (deterministic per recording id).
struct MiniWaveform: View {
    var seed: UInt64
    var color: Color = Ink.inkTertiary
    var bars: Int = 14

    var body: some View {
        HStack(alignment: .center, spacing: 2) {
            ForEach(0..<bars, id: \.self) { index in
                let value = Self.height(seed: seed &+ UInt64(index &* 37))
                Capsule()
                    .fill(color.opacity(0.55))
                    .frame(width: 2, height: 4 + value * 14)
            }
        }
        .frame(height: 18)
    }

    static func height(seed: UInt64) -> CGFloat {
        var x = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        x ^= x >> 33
        x = x &* 0xff51afd7ed558ccd
        x ^= x >> 33
        return CGFloat(x % 100) / 100
    }
}

// MARK: - Speaker tag

struct SpeakerDot: View {
    var speakerId: String
    var size: CGFloat = 8

    var body: some View {
        Circle()
            .fill(SpeakerPalette.color(for: speakerId))
            .frame(width: size, height: size)
    }
}

struct SpeakerPill: View {
    var name: String
    var speakerId: String
    var isSelected: Bool = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Circle()
                    .fill(isSelected ? Ink.paper.opacity(0.95) : SpeakerPalette.color(for: speakerId))
                    .frame(width: 7, height: 7)
                Text(name)
                    .font(WType.label(12.5, weight: .medium))
                    .lineLimit(1)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .background(
                Capsule().fill(isSelected ? Ink.ink : Ink.surface)
            )
            .overlay(
                Capsule().strokeBorder(isSelected ? Color.clear : Ink.hairline, lineWidth: 1)
            )
            .foregroundStyle(isSelected ? Ink.paper : Ink.ink)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Pace badge

struct PaceBadge: View {
    var metrics: SpeakingPaceMetrics

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "hare.fill")
                .font(.system(size: 8, weight: .bold))
            Text(String(format: "%.1f음절/초", metrics.syllablesPerSecond))
                .font(WType.mono)
        }
        .foregroundStyle(Ink.beak)
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(
            Capsule().fill(Ink.beak.opacity(0.12))
        )
    }
}

// MARK: - Silence divider

/// The gap between two turns, drawn as a hairline with its measured length.
struct SilenceRow: View {
    var marker: SilenceMarker

    var body: some View {
        HStack(spacing: 10) {
            Rectangle()
                .fill(Ink.hairline)
                .frame(height: 1)

            HStack(spacing: 4) {
                Image(systemName: marker.isLongSilence ? "moon.zzz.fill" : "ellipsis")
                    .font(.system(size: 9, weight: .semibold))
                Text(marker.isLongSilence
                     ? "긴 침묵 \(TimeText.seconds(marker.duration))"
                     : "뜸 \(TimeText.seconds(marker.duration))")
                    .font(WType.label(10.5, weight: .medium))
            }
            .foregroundStyle(marker.isLongSilence ? Ink.inkSecondary : Ink.inkTertiary)

            Rectangle()
                .fill(Ink.hairline)
                .frame(height: 1)
        }
        .padding(.vertical, 2)
        .accessibilityLabel("\(TimeText.seconds(marker.duration)) 침묵")
    }
}

// MARK: - Progress

struct ThinProgressBar: View {
    var value: Double
    var tint: Color = Ink.accent

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Ink.hairline)
                Capsule()
                    .fill(tint)
                    .frame(width: max(0, min(1, value)) * proxy.size.width)
            }
        }
        .frame(height: 4)
        .animation(.easeInOut(duration: 0.25), value: value)
    }
}

// MARK: - Buttons

struct PrimaryButtonStyle: ButtonStyle {
    var enabled: Bool = true

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(WType.label(15, weight: .semibold))
            .foregroundStyle(Ink.paper)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 15)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(enabled ? Ink.ink : Ink.inkTertiary.opacity(0.4))
            )
            .opacity(configuration.isPressed ? 0.85 : 1)
            .scaleEffect(configuration.isPressed ? 0.99 : 1)
    }
}

struct QuietButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(WType.label(14, weight: .medium))
            .foregroundStyle(Ink.inkSecondary)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Ink.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Ink.hairline, lineWidth: 1)
            )
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

// MARK: - Empty state

struct EmptyLibraryView: View {
    var onRecord: () -> Void
    var onImport: () -> Void

    var body: some View {
        VStack(spacing: 22) {
            ChickMark(size: 74, animated: true)
                .padding(.bottom, 6)

            VStack(spacing: 8) {
                Text("아직 조용하네요")
                    .font(WType.display(22))
                    .foregroundStyle(Ink.ink)
                Text("녹음을 시작하면 기기 안에서\n화자까지 나눠 정리해 둘게요.")
                    .font(WType.bodyTight)
                    .foregroundStyle(Ink.inkSecondary)
                    .multilineTextAlignment(.center)
                    .lineSpacing(3)
            }

            HStack(spacing: 10) {
                Button("녹음 시작", action: onRecord)
                    .buttonStyle(PrimaryButtonStyle())
                Button("파일 가져오기", action: onImport)
                    .buttonStyle(QuietButtonStyle())
            }
            .padding(.top, 4)
        }
        .padding(.horizontal, 36)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
