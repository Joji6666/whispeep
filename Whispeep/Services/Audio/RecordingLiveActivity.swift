import ActivityKit
import Foundation

/// 녹음 세션과 그 뒤의 분석을 잠금화면·다이내믹 아일랜드에 노출한다.
///
/// 업데이트를 **1초마다 보내지 않는다**. 경과 시간은 위젯이 `Text(timerInterval:)`로
/// 스스로 그리고, 여기서는 시작·일시정지·재개·단계 전환·종료라는 상태 변화만 밀어준다.
/// 초 단위 update를 보내면 iOS가 스로틀해서 오히려 타이머가 튀고 배터리만 먹는다.
///
/// 녹음→분석은 **하나의 세션**이다. 녹음을 마쳤다고 카드를 지우면 분석이 도는 동안
/// 잠금화면이 비어버리므로, 카드를 유지한 채 내용만 "분석 중"으로 바꾼다.
@MainActor
final class RecordingLiveActivity {
    static let shared = RecordingLiveActivity()

    private var activity: Activity<RecordingActivityAttributes>?
    private var state: RecordingActivityAttributes.ContentState?

    /// 사용자가 설정에서 라이브 액티비티를 껐을 수 있다. 그때는 조용히 아무것도 하지 않는다.
    private var isAvailable: Bool {
        ActivityAuthorizationInfo().areActivitiesEnabled
    }

    /// 앱을 새로 켰다는 건 진행 중인 녹음도 분석도 없다는 뜻이다. 이전 실행이 남긴
    /// 액티비티가 있으면 "녹음 중"이라고 거짓말을 계속 하므로 시작할 때 정리한다.
    func endLeftovers() {
        for leftover in Activity<RecordingActivityAttributes>.activities {
            Task { await leftover.end(nil, dismissalPolicy: .immediate) }
        }
        activity = nil
        state = nil
    }

    // MARK: - 녹음

    func start(at date: Date) {
        guard isAvailable else { return }
        endLeftovers()

        let state = RecordingActivityAttributes.ContentState(
            startedAt: date, pausedAt: nil, isProcessing: false, stageTitle: nil
        )
        request(state: state)
    }

    /// 일시정지/재개. 타이머를 멈추려면 멈춘 시각이 필요하다.
    func setPaused(_ paused: Bool, at date: Date = Date()) {
        guard var state, activity != nil else { return }
        state.pausedAt = paused ? date : nil
        push(state)
    }

    // MARK: - 분석

    /// 녹음 카드를 그대로 "분석 중"으로 돌린다. 카드가 없으면(예: 라이브 액티비티를
    /// 끄고 녹음했거나 앱을 다시 켰거나) 새로 만든다.
    func beginProcessing() {
        guard isAvailable else { return }
        let state = RecordingActivityAttributes.ContentState(
            startedAt: Date(), pausedAt: nil, isProcessing: true, stageTitle: "준비"
        )
        if activity == nil {
            request(state: state)
        } else {
            push(state)
        }
    }

    /// 단계가 바뀔 때만 부른다. 네 번(준비·목소리 구분·받아쓰기·정리)이면 충분하다.
    func setStage(_ title: String) {
        guard var state, activity != nil else { return }
        guard state.isProcessing == true else { return }
        guard state.stageTitle != title else { return }
        state.stageTitle = title
        push(state)
    }

    // MARK: - 종료

    func end() {
        guard let activity else {
            state = nil
            return
        }
        self.activity = nil
        state = nil
        Task { await activity.end(nil, dismissalPolicy: .immediate) }
    }

    // MARK: - Plumbing

    private func request(state: RecordingActivityAttributes.ContentState) {
        let attributes = RecordingActivityAttributes(sessionId: UUID().uuidString)
        do {
            activity = try Activity.request(
                attributes: attributes,
                content: ActivityContent(state: state, staleDate: nil),
                pushType: nil
            )
            self.state = state
        } catch {
            // 권한이 없거나 시스템이 거부한 경우. 녹음·분석 자체는 계속돼야 하므로 삼킨다.
            #if DEBUG
            DebugLog.write("live-activity: 시작 실패 — \(error.localizedDescription)")
            #endif
        }
    }

    private func push(_ state: RecordingActivityAttributes.ContentState) {
        self.state = state
        guard let activity else { return }
        Task { await activity.update(ActivityContent(state: state, staleDate: nil)) }
    }
}
