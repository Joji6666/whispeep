import ActivityKit
import Foundation

/// 앱과 위젯이 **같은 파일을 각자 컴파일**해서 공유하는 라이브 액티비티 스키마.
///
/// 위젯 확장은 별도 모듈이라 타입을 import로 넘길 수 없다. 그래서 이 파일을
/// `Whispeep`(앱)과 `WhispeepWidget`(확장) 양쪽 타깃의 Sources에 넣는다. 한쪽만
/// 넣으면 `Activity.request`는 되는데 위젯이 상태를 못 읽어 빈 카드가 뜬다.
struct RecordingActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// 지금 단계가 시작된 시각. 경과 시간은 이 값에서 **시스템이 직접 그린다**
        /// (`Text(timerInterval:)`). 1초마다 update를 보내지 않아도 되고, 앱이
        /// 백그라운드에 있어도 잠금화면 타이머가 계속 흐른다.
        ///
        /// 녹음→분석으로 넘어갈 때 이 값을 새로 찍는다. 카드의 타이머는 "이 단계가
        /// 얼마나 걸렸나"를 보여줘야 하고, 녹음 시간과 분석 시간은 다른 숫자다.
        var startedAt: Date
        /// 일시정지된 시각. `nil`이면 녹음 중. 이 값이 있으면 타이머가 그 자리에서 멈춘다.
        var pausedAt: Date?
        /// 녹음이 끝나고 분석 중인지. `nil`이면 녹음으로 본다 — 이전 빌드가 남긴
        /// 상태를 디코딩할 때 깨지지 않도록 옵셔널로 둔다.
        var isProcessing: Bool?
        /// "받아쓰기" 같은 단계 이름. 분석 중일 때만 있다.
        var stageTitle: String?
    }

    /// 한 번의 녹음 세션. 같은 세션의 업데이트를 구분하는 용도.
    var sessionId: String
}
