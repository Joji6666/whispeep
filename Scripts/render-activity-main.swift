import SwiftUI
import AppKit

/// 라이브 액티비티 그림을 PNG로 뽑는 미리보기 하네스.
///
/// 위젯은 폰에 설치해야만 볼 수 있어서, 디자인을 고칠 때마다 기기 왕복(재설치 1회 =
/// 모델 재컴파일 3분)을 해야 한다. 이 하네스는 `RecordingActivityViews.swift`가
/// `ActivityKit`을 import하지 않는다는 점을 이용해 **맥에서 그대로 렌더**한다.
///
///     Scripts/render-activity.sh /tmp/activity
///
/// 결과: lock_recording.png, lock_paused.png, chick_sizes_light.png,
///       chick_sizes_dark.png, island_expanded.png, island_compact.png

@MainActor
func shot<V: View>(_ view: V, _ name: String, _ w: CGFloat, _ h: CGFloat, bg: Color) {
    let content = ZStack { bg; view }.frame(width: w, height: h)
    let renderer = ImageRenderer(content: content)
    renderer.scale = 3
    guard let image = renderer.nsImage,
          let tiff = image.tiffRepresentation,
          let rep = NSBitmapImageRep(data: tiff),
          let png = rep.representation(using: .png, properties: [:]) else {
        print("render failed: \(name)")
        return
    }
    try? png.write(to: URL(fileURLWithPath: "\(outputDirectory)/\(name).png"))
    print("wrote \(name).png  \(Int(w))x\(Int(h))")
}

let outputDirectory: String = CommandLine.arguments.dropFirst().first ?? "/tmp/activity"

@MainActor
func run() {
    let start = Date().addingTimeInterval(-754)   // 12:34 경과
    let card = LinearGradient(
        colors: [RecordingActivityStyle.paper, RecordingActivityStyle.paperDeep],
        startPoint: .topLeading, endPoint: .bottomTrailing
    )

    shot(
        LockScreenRecordingView(startedAt: start, pausedAt: nil)
            .background(card)
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous)),
        "lock_recording", 340, 70, bg: Color(white: 0.22)
    )

    shot(
        LockScreenRecordingView(startedAt: start, pausedAt: start.addingTimeInterval(300))
            .background(card)
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous)),
        "lock_paused", 340, 70, bg: Color(white: 0.22)
    )

    // 녹음이 끝나고 분석으로 넘어간 상태. 타이머는 분석 시작부터 새로 센다.
    shot(
        LockScreenRecordingView(
            startedAt: Date().addingTimeInterval(-42),
            pausedAt: nil,
            isProcessing: true,
            stageTitle: "받아쓰기"
        )
        .background(card)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous)),
        "lock_processing", 340, 70, bg: Color(white: 0.22)
    )

    shot(
        HStack(spacing: 18) {
            ChickGlyph(size: 30)
            ChickGlyph(size: 17)
            ChickGlyph(size: 16)
            ChickGlyph(size: 30, paused: true)
        }.padding(14),
        "chick_sizes_light", 220, 70, bg: .white
    )

    shot(
        HStack(spacing: 18) {
            ChickGlyph(size: 26)
            ChickGlyph(size: 17)
            ChickGlyph(size: 16)
        }.padding(12),
        "chick_sizes_dark", 180, 60, bg: .black
    )

    // 다이내믹 아일랜드는 맥에 없다. 영역 배치만 근사해서 색·간격을 확인한다.
    shot(
        VStack(spacing: 0) {
            HStack {
                IslandChick(paused: false, size: 26)
                Spacer()
                IslandTimer(startedAt: start, pausedAt: nil, size: 20, maxWidth: nil)
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            Spacer(minLength: 0)
            IslandStatusRow(
                paused: false,
                status: "녹음 중",
                detail: "화면이 잠겨도 계속 녹음합니다"
            )
                .padding(.horizontal, 14)
                .padding(.bottom, 10)
        },
        "island_expanded", 370, 92, bg: .black
    )

    shot(
        VStack(spacing: 0) {
            HStack {
                IslandChick(paused: false, size: 26)
                Spacer()
                IslandTimer(
                    startedAt: Date().addingTimeInterval(-42),
                    pausedAt: nil,
                    size: 20,
                    maxWidth: nil
                )
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            Spacer(minLength: 0)
            IslandStatusRow(paused: false, status: "분석 중", detail: "받아쓰기")
                .padding(.horizontal, 14)
                .padding(.bottom, 10)
        },
        "island_processing", 370, 92, bg: .black
    )

    shot(
        HStack(spacing: 10) {
            HStack(spacing: 4) {
                IslandChick(paused: false, size: 17)
                IslandTimer(startedAt: start, pausedAt: nil, size: 13, maxWidth: 54)
            }
            .padding(.horizontal, 9).padding(.vertical, 6)
            .background(Capsule().fill(.black))

            IslandChick(paused: false, size: 16)
                .padding(6)
                .background(Circle().fill(.black))
        },
        "island_compact", 240, 60, bg: Color(white: 0.5)
    )
}

/// 최상위 코드(top-level)는 `main.swift`라는 이름에서만 허용된다. 이 파일은
/// 여러 파일과 함께 컴파일되므로 `@main`으로 진입점을 만든다.
@main
struct ActivityPreview {
    static func main() {
        MainActor.assumeIsolated { run() }
    }
}
