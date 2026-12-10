import SwiftUI

/// 라이브 액티비티의 **그림**만 모아둔 파일. `ActivityKit`을 import하지 않는다 —
/// 그래야 맥에서 `ImageRenderer`로 그대로 렌더해 눈으로 확인할 수 있다.
/// (위젯을 폰에 설치하지 않고 디자인을 볼 수 있는 유일한 방법이다.)
enum RecordingActivityStyle {
    /// 앱 팔레트(`Ink`)와 같은 값. 위젯 타깃은 `Ink`를 못 보므로 여기서 복제한다.
    static let paper = Color(red: 0.980, green: 0.969, blue: 0.945)
    static let paperDeep = Color(red: 0.964, green: 0.925, blue: 0.855)
    static let ink = Color(red: 0.118, green: 0.106, blue: 0.090)
    static let inkSecondary = Color(red: 0.549, green: 0.514, blue: 0.471)
    static let amber = Color(red: 0.851, green: 0.627, blue: 0.235)
    static let amberDeep = Color(red: 0.729, green: 0.475, blue: 0.122)
    static let chickYellow = Color(red: 0.973, green: 0.788, blue: 0.282)
    static let beak = Color(red: 0.933, green: 0.545, blue: 0.173)
}

// MARK: - 잠금화면 카드

struct LockScreenRecordingView: View {
    var startedAt: Date
    var pausedAt: Date?
    /// 녹음이 끝나고 분석 중인지. 같은 카드를 그대로 쓰고 문구만 바꾼다 —
    /// 녹음과 분석은 한 세션이라 카드가 끊기면 오히려 멈춘 것처럼 보인다.
    var isProcessing: Bool = false
    var stageTitle: String?

    private var isPaused: Bool { pausedAt != nil }

    private var statusText: String {
        if isProcessing { return "분석 중" }
        return isPaused ? "일시정지" : "녹음 중"
    }

    /// 분석 중에는 단계 이름이 곧 설명이다. "화면이 잠겨도 계속 녹음합니다" 같은
    /// 안내는 녹음 중에만 의미가 있다.
    private var detailText: String? {
        if isProcessing { return stageTitle }
        return nil
    }

    var body: some View {
        HStack(spacing: 13) {
            chickBadge

            VStack(alignment: .leading, spacing: 2) {
                Text("Whispeep")
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundStyle(RecordingActivityStyle.ink)

                HStack(spacing: 5) {
                    StatusDot(isPaused: isPaused, size: 6, onLight: true)
                    Text(statusText)
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .foregroundStyle(
                            isPaused ? RecordingActivityStyle.inkSecondary
                                     : RecordingActivityStyle.amberDeep
                        )
                    if let detailText {
                        Text("·")
                            .font(.system(size: 12))
                            .foregroundStyle(RecordingActivityStyle.inkSecondary.opacity(0.5))
                        Text(detailText)
                            .font(.system(size: 12, design: .rounded))
                            .foregroundStyle(RecordingActivityStyle.inkSecondary)
                            .lineLimit(1)
                    }
                }
            }

            Spacer(minLength: 6)

            ElapsedTimer(
                startedAt: startedAt,
                pausedAt: pausedAt,
                size: 24,
                color: RecordingActivityStyle.ink,
                maxWidth: nil
            )
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
    }

    /// 병아리 뒤에 따뜻한 후광. 카드가 밋밋해지지 않게 하는 유일한 장식이다.
    private var chickBadge: some View {
        ZStack {
            Circle()
                .fill(
                    LinearGradient(
                        colors: [
                            RecordingActivityStyle.chickYellow.opacity(0.55),
                            RecordingActivityStyle.beak.opacity(0.22),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: 44, height: 44)

            ChickGlyph(size: 30, paused: isPaused)
                .offset(y: 1)
        }
        .frame(width: 44, height: 44)
    }
}

// MARK: - 다이내믹 아일랜드 조각

/// 아일랜드는 배경이 항상 검정이라 잠금화면 카드와 색을 따로 간다.
struct IslandChick: View {
    var paused: Bool
    var size: CGFloat

    var body: some View {
        ChickGlyph(size: size, paused: paused)
    }
}

struct IslandTimer: View {
    var startedAt: Date
    var pausedAt: Date?
    var size: CGFloat
    var maxWidth: CGFloat?

    var body: some View {
        ElapsedTimer(
            startedAt: startedAt,
            pausedAt: pausedAt,
            size: size,
            color: RecordingActivityStyle.chickYellow,
            maxWidth: maxWidth
        )
    }
}

struct IslandStatusRow: View {
    var paused: Bool
    var status: String
    var detail: String

    var body: some View {
        HStack(spacing: 5) {
            StatusDot(isPaused: paused, size: 6, onLight: false)
            Text(status)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
            Text("·")
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.35))
            Text(detail)
                .font(.system(size: 12, design: .rounded))
                .foregroundStyle(.white.opacity(0.6))
                .lineLimit(1)
            Spacer(minLength: 0)
        }
    }
}

// MARK: - 공통 조각

/// 경과 시간. **앱이 밀어주지 않고 시스템이 그린다** — `Text(timerInterval:)`.
/// 그래서 앱이 백그라운드에 있어도 잠금화면 타이머가 계속 흐른다.
struct ElapsedTimer: View {
    var startedAt: Date
    var pausedAt: Date?
    var size: CGFloat
    var color: Color
    var maxWidth: CGFloat?

    var body: some View {
        Text(
            timerInterval: startedAt...Date.distantFuture,
            pauseTime: pausedAt,
            countsDown: false,
            showsHours: true
        )
        .font(.system(size: size, weight: .semibold, design: .rounded))
        .monospacedDigit()
        .foregroundStyle(color)
        .lineLimit(1)
        .minimumScaleFactor(0.65)
        .frame(maxWidth: maxWidth, alignment: .trailing)
    }
}

/// 녹음 중이면 숨 쉬는 호박색 점, 일시정지면 회색 점.
struct StatusDot: View {
    var isPaused: Bool
    var size: CGFloat
    var onLight: Bool

    private var fill: Color {
        if isPaused { return onLight ? RecordingActivityStyle.inkSecondary : .white.opacity(0.5) }
        return RecordingActivityStyle.amber
    }

    var body: some View {
        ZStack {
            // 크림색 카드 위에서는 채운 후광이 얼룩으로 보여서 테두리만 남긴다.
            // 어두운 아일랜드에서는 반대로 채운 쪽이 자연스럽다.
            if onLight {
                Circle()
                    .strokeBorder(fill.opacity(isPaused ? 0 : 0.35), lineWidth: size * 0.32)
                    .frame(width: size * 2.0, height: size * 2.0)
            } else {
                Circle()
                    .fill(fill.opacity(isPaused ? 0 : 0.22))
                    .frame(width: size * 2.2, height: size * 2.2)
            }
            Circle()
                .fill(fill)
                .frame(width: size, height: size)
        }
        .frame(width: size * 2.2, height: size * 2.2)
    }
}
