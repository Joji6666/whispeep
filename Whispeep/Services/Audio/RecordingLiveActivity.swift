import ActivityKit
import Foundation

/// 녹음 세션을 잠금화면·다이내믹 아일랜드에 노출한다.
///
/// 업데이트를 **1초마다 보내지 않는다**. 경과 시간은 위젯이 `Text(timerInterval:)`로
/// 스스로 그리고, 여기서는 시작·일시정지·재개·종료라는 상태 변화만 밀어준다.
/// 초 단위 update를 보내면 iOS가 스로틀해서 오히려 타이머가 튀고 배터리만 먹는다.
@MainActor
final class RecordingLiveActivity {
    static let shared = RecordingLiveActivity()

    private var activity: Activity<RecordingActivityAttributes>?
    private var startedAt: Date?
    private var pausedAt: Date?

    /// 사용자가 설정에서 라이브 액티비티를 껐을 수 있다. 그때는 조용히 아무것도 하지 않는다.
    private var isAvailable: Bool {
        ActivityAuthorizationInfo().areActivitiesEnabled
    }

    /// 앱을 새로 켰다는 건 진행 중인 녹음이 없다는 뜻이다. 이전 실행이 남긴 액티비티가
    /// 있으면 "녹음 중"이라고 거짓말을 계속 하므로 시작할 때 정리한다.
    func endLeftovers() {
        for leftover in Activity<RecordingActivityAttributes>.activities {
            Task { await leftover.end(nil, dismissalPolicy: .immediate) }
        }
        activity = nil
        startedAt = nil
        pausedAt = nil
    }

    func start(at date: Date) {
        guard isAvailable else { return }
        endLeftovers()

        startedAt = date
        pausedAt = nil

        let attributes = RecordingActivityAttributes(sessionId: UUID().uuidString)
        let state = RecordingActivityAttributes.ContentState(startedAt: date, pausedAt: nil)
        do {
            activity = try Activity.request(
                attributes: attributes,
                content: ActivityContent(state: state, staleDate: nil),
                pushType: nil
            )
        } catch {
            // 권한이 없거나 시스템이 거부한 경우. 녹음 자체는 계속돼야 하므로 삼킨다.
            #if DEBUG
            DebugLog.write("live-activity: 시작 실패 — \(error.localizedDescription)")
            #endif
        }
    }

    /// 일시정지/재개. 타이머를 멈추려면 멈춘 시각이 필요하다.
    func setPaused(_ paused: Bool, at date: Date = Date()) {
        guard let activity, let startedAt else { return }
        pausedAt = paused ? date : nil
        let state = RecordingActivityAttributes.ContentState(
            startedAt: startedAt, pausedAt: pausedAt
        )
        Task { await activity.update(ActivityContent(state: state, staleDate: nil)) }
    }

    func end() {
        guard let activity else {
            startedAt = nil
            pausedAt = nil
            return
        }
        self.activity = nil
        startedAt = nil
        pausedAt = nil
        Task { await activity.end(nil, dismissalPolicy: .immediate) }
    }
}
