import SwiftUI

/// 라이브 액티비티용 병아리. 앱의 `ChickListener`와 같은 팔레트·얼굴을 쓰되
/// **작은 크기에 맞춰 단순화**했다.
///
/// 왜 앱의 도형(`ChickBodyShape`)을 그대로 쓰지 않나: 그 실루엣은 아래가
/// 톱니처럼 찢어진 모양인데, 200pt에서는 깃털로 읽히지만 30pt에서는 이빨 달린
/// 왕관처럼 보인다. 라이브 액티비티는 16~30pt에서만 쓰이므로 둥근 몸통이 맞다.
///
/// 색을 밖에서 받는 이유: 이 파일은 앱과 위젯 확장이 각자 컴파일한다. 앱의
/// `Ink` 팔레트는 앱 타깃에만 있으므로, 위젯이 그걸 참조하면 빌드가 깨진다.
struct ChickGlyph: View {
    var size: CGFloat = 28
    var bodyColor: Color = Color(red: 0.973, green: 0.788, blue: 0.282)
    var shadeColor: Color = Color(red: 0.937, green: 0.733, blue: 0.243)
    var beakColor: Color = Color(red: 0.933, green: 0.545, blue: 0.173)
    var eyeColor: Color = Color(red: 0.290, green: 0.141, blue: 0.063)
    /// 일시정지면 눈을 감는다. 색만 바꾸는 것보다 "지금 안 듣고 있다"가 빨리 읽힌다.
    var paused: Bool = false

    var body: some View {
        ZStack {
            tuft
            bodyShape
            face
        }
        .frame(width: size, height: size)
    }

    // MARK: 몸통

    private var bodyShape: some View {
        let diameter = size * 0.88
        return ZStack {
            Circle()
                .fill(bodyColor)
                .frame(width: diameter, height: diameter)

            // 아래쪽만 살짝 그늘. 평면으로 두면 노란 원으로 보인다.
            Circle()
                .fill(
                    LinearGradient(
                        colors: [.clear, .clear, shadeColor.opacity(0.45)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .frame(width: diameter, height: diameter)
        }
        .offset(y: size * 0.05)
    }

    // MARK: 머리 깃

    private var tuft: some View {
        ZStack {
            Capsule()
                .fill(bodyColor)
                .frame(width: size * 0.075, height: size * 0.17)
                .rotationEffect(.degrees(-22))
                .offset(x: -size * 0.045, y: -size * 0.375)

            Capsule()
                .fill(bodyColor)
                .frame(width: size * 0.068, height: size * 0.145)
                .rotationEffect(.degrees(20))
                .offset(x: size * 0.045, y: -size * 0.382)
        }
    }

    // MARK: 얼굴

    private var face: some View {
        ZStack {
            eyes
            beak
        }
        .offset(y: size * 0.02)
    }

    private var eyes: some View {
        HStack(spacing: size * 0.215) {
            eye
            eye
        }
        .offset(y: -size * 0.055)
    }

    @ViewBuilder
    private var eye: some View {
        if paused {
            Capsule()
                .fill(eyeColor)
                .frame(width: size * 0.105, height: size * 0.026)
        } else {
            Circle()
                .fill(eyeColor)
                .frame(width: size * 0.105, height: size * 0.105)
        }
    }

    private var beak: some View {
        ChickBeakShape()
            .fill(beakColor)
            .frame(width: size * 0.20, height: size * 0.17)
            .offset(y: size * 0.075)
    }
}
