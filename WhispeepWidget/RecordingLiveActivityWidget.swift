import ActivityKit
import SwiftUI
import WidgetKit

/// 녹음 중임을 잠금화면과 다이내믹 아일랜드에 띄우는 라이브 액티비티.
///
/// 그림은 `RecordingActivityViews.swift`에 있다(ActivityKit 비의존이라 맥에서
/// 렌더해 볼 수 있다). 이 파일은 WidgetKit 배선만 담당한다.
struct RecordingLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RecordingActivityAttributes.self) { context in
            let processing = context.state.isProcessing ?? false
            LockScreenRecordingView(
                startedAt: context.state.startedAt,
                pausedAt: context.state.pausedAt,
                isProcessing: processing,
                stageTitle: context.state.stageTitle
            )
            .background(
                LinearGradient(
                    colors: [
                        RecordingActivityStyle.paper,
                        RecordingActivityStyle.paperDeep.opacity(0.85),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            // 그라디언트는 받지 않는다(Color만). 카드 안쪽에 그라디언트를 한 겹
            // 깔아서 같은 인상을 낸다.
            .activityBackgroundTint(RecordingActivityStyle.paper)
            .activitySystemActionForegroundColor(RecordingActivityStyle.ink)
        } dynamicIsland: { context in
            let paused = context.state.pausedAt != nil
            let processing = context.state.isProcessing ?? false
            let status = processing ? "분석 중" : (paused ? "일시정지" : "녹음 중")
            let detail = processing
                ? (context.state.stageTitle ?? "")
                : (paused ? "재개하면 이어서 기록합니다" : "화면이 잠겨도 계속 녹음합니다")
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    IslandChick(paused: paused, size: 26)
                        .padding(.leading, 6)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    IslandTimer(
                        startedAt: context.state.startedAt,
                        pausedAt: context.state.pausedAt,
                        size: 20,
                        maxWidth: nil
                    )
                    .padding(.trailing, 6)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    IslandStatusRow(
                        paused: paused,
                        status: status,
                        detail: detail
                    )
                    .padding(.horizontal, 6)
                    .padding(.bottom, 2)
                }
            } compactLeading: {
                IslandChick(paused: paused, size: 17)
            } compactTrailing: {
                IslandTimer(
                    startedAt: context.state.startedAt,
                    pausedAt: context.state.pausedAt,
                    size: 13,
                    maxWidth: 54
                )
            } minimal: {
                IslandChick(paused: paused, size: 16)
            }
            .keylineTint(RecordingActivityStyle.amber)
        }
    }
}
