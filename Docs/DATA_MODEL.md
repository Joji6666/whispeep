# 데이터 모델

Whispeep은 **세 종류의 저장소**를 쓴다. 각각 역할이 다르고, 섞이지 않는다.

| 저장소 | 무엇 | 위치 | 형식 |
| :--- | :--- | :--- | :--- |
| SwiftData | 녹음 메타데이터 + 대화록 | 앱 내부 DB (`default.store`) | `@Model Recording` |
| 파일 | 원본 오디오 | `Application Support/Recordings/` | `.m4a` / `.wav` |
| JSON | 목소리 지문 | `Application Support/Whispeep/voiceprints.json` | `[SpeakerVoiceprintProfile]` |

모델 파일은 별도 경로(`Application Support/WhispeepModels/`)에 있고
녹음·지문과 독립적으로 삭제/복구된다. 자세한 것은 [MODELS.md](MODELS.md).

---

## 1. SwiftData — `Recording`

```swift
@Model
final class Recording {
    @Attribute(.unique) var id: UUID
    var title: String
    var createdAt: Date
    var duration: TimeInterval
    var audioFileName: String      // 파일 이름만. 전체 경로는 저장하지 않는다
    var statusRaw: String          // "processing" | "ready" | "failed"
    var transcriptData: Data?      // TranscriptDocument의 JSON
    var errorMessage: String?
    var speakerCount: Int          // 목록 표시용 비정규화 필드
    var snippet: String            // 첫 발화 미리보기
    var languageLabel: String?
}
```

### 설계 포인트

**경로가 아니라 파일 이름을 저장한다.** iOS 앱 컨테이너 경로는 재설치·복원 때
바뀐다. 절대 경로를 저장하면 업데이트 후 모든 녹음이 "파일 없음"이 된다.
`audioURL`은 계산 프로퍼티로 매번 현재 컨테이너 기준 경로를 만든다.

```swift
var audioURL: URL { RecordingStorage.audioDirectory.appendingPathComponent(audioFileName) }
```

**대화록은 단일 `Data` 블롭이다.** 발화를 별도 `@Model`로 만들면
1,000개 녹음 × 50발화 = 50,000행이 되고, 목록 화면이 매번 조인을 한다.
블롭이면 목록은 가벼운 필드 8개만 읽고, 상세 화면 진입 시 한 번 디코드한다.

**목록용 필드는 비정규화했다.** `speakerCount`, `snippet`, `languageLabel`은
블롭에서 유도할 수 있지만, 목록에서 50개 행을 그리려고 JSON을 50번 디코드하는 것은
낭비다. `document` setter가 한 번만 계산해서 저장한다.

```swift
set {
    transcriptData = newValue.flatMap { try? JSONEncoder().encode($0) }
    guard let newValue else { return }
    speakerCount = newValue.speakerIds.count
    snippet = newValue.utterances.first?.text ?? ""
    languageLabel = newValue.languageCode.map { LanguageOption.label(for: $0) }
}
```

`statusRaw` + 계산 프로퍼티(`status`) 패턴은 SwiftData가 enum을 직접
저장하지 못하는 문제를 피하기 위한 표준 우회다.

### 상태 전이

```
        녹음 중지 / 파일 가져오기
                 │
                 ▼
           ┌───────────┐   성공   ┌────────┐
           │processing │ ───────► │ ready  │
           └───────────┘          └────────┘
                 │ 실패
                 ▼
           ┌───────────┐
           │  failed   │  (errorMessage 기록)
           └───────────┘
```

`TranscriptView`의 `.task`는 **`status == .processing`일 때만** 파이프라인을 돌린다.
`.failed`에서 자동 재시도하면 열 때마다 실패를 반복하며 CPU를 태우기 때문이다.
재시도는 사용자가 명시적으로 누른다.

---

## 2. 값 타입 — `TranscriptModels.swift`

파이프라인 안에서만 쓰이는 중간 타입과, 저장되는 최종 타입이 한 파일에 있다.
전부 `Sendable`이고 `Foundation` 외에 아무것도 import하지 않는다.

### 입력 계층

| 타입 | 필드 | 출처 |
| :--- | :--- | :--- |
| `STTWord` | `text`, `startTime`, `endTime` | WhisperKit `WordTiming` |
| `STTSegment` | `text`, `startTime`, `endTime`, `words: [STTWord]` | WhisperKit `TranscriptionSegment` |
| `SpeakerTurn` | `speakerId`, `startTime`, `endTime`, `embedding: [Float]?` | FluidAudio `TimedSpeakerSegment` |

`STTSegment.words`는 기본값이 빈 배열이다. 단어 타임스탬프가 없어도
(아주 짧은 클립 등) 타입은 성립하고, `splitBySpeaker`가 폴백 경로를 탄다.

### 출력 계층

```swift
struct DiarizedUtterance: Identifiable, Codable, Sendable, Equatable, Hashable {
    let id: UUID
    var speakerId: String        // "SPEAKER_00"
    var speakerName: String      // "화자 1" 또는 사용자가 정한 이름
    var suggestedName: String?   // 지문 매칭 제안 (확정 전)
    var text: String
    let startTime: TimeInterval  // 불변 — 편집해도 타임스탬프는 안 움직인다
    var endTime: TimeInterval
    var silenceBefore: SilenceMarker?
    var pace: SpeakingPaceMetrics?
}
```

`id`와 `startTime`이 `let`인 것이 중요하다. 화자 병합/스왑은 `speakerId`만 바꾸므로
재생 구간과 스크롤 앵커가 그대로 유효하다. `id`가 안정적이라 SwiftUI의
`ForEach` 애니메이션도 튀지 않는다.

`speakerName`은 `suggestedName`을 기본값으로 받는다. 지문 매칭이 "김민수"를
제안하면 처음부터 그 이름으로 보이고, 사용자가 확정하지 않아도 무해하다.

### 주석 타입

```swift
struct SilenceMarker {
    let duration, startTime, endTime: TimeInterval
    let isLongSilence: Bool      // 4.0초 이상
}

struct SpeakingPaceMetrics {
    let syllablesPerSecond: Double
    let wordsPerMinute: Double
    let isFastPace: Bool         // 녹음 평균의 1.35배 이상
}
```

둘 다 `Hashable`이라 SwiftUI에서 값 비교로 리렌더링을 건너뛸 수 있다.

### 문서 타입

```swift
struct TranscriptDocument: Codable, Sendable, Equatable {
    var utterances: [DiarizedUtterance]
    var speakerEmbeddings: [String: [Float]]   // 화자별 평균 임베딩
    var speakerLevels: [String: Float]         // 화자별 평균 RMS
    var languageCode: String?
    var modelVariant: String                   // 처리한 Whisper 변형
    var processedAt: Date
}
```

`speakerEmbeddings`와 `speakerLevels`를 **문서에 남기는** 이유:

- 임베딩 → 이름 저장/지문 등록 시 다시 계산할 필요가 없다.
- 레벨 → 재생 게인을 앱 재시작 후에도 복원할 수 있다.
- `modelVariant` → 나중에 모델을 바꿔도 어떤 모델로 만든 대화록인지 추적 가능.

계산 프로퍼티:

| 프로퍼티 | 반환 |
| :--- | :--- |
| `speakerIds` | 첫 등장 순서의 화자 ID 배열 (칩 순서 고정) |
| `displayName(for:)` | 해당 화자의 표시 이름 |
| `talkTime(for:)` | 그 화자의 총 발화 시간 |
| `totalTalkTime` | 전체 발화 시간 합 |
| `share(for:)` | 발화 비중 0…1 (화자 스트립 비율) |
| `plainText` | `이름 [mm:ss] 텍스트` 줄바꿈 목록 (공유용) |

---

## 3. 목소리 지문 — `voiceprints.json`

```swift
struct SpeakerVoiceprintProfile: Identifiable, Codable, Sendable, Equatable {
    let id: UUID
    var name: String
    var normalizedEmbedding: [Float]   // L2 정규화된 평균 벡터
    var sampleCount: Int
    var updatedAt: Date
}
```

파일 위치: `Application Support/Whispeep/voiceprints.json`.
`outputFormatting = .withoutEscapingSlashes`, 쓰기는 `.atomic`.

### 왜 SwiftData가 아닌가

- 벡터 하나가 256 float ≈ 1KB. 프로필 100개면 100KB 남짓 — DB가 과하다.
- 사용자가 "목소리 지문 전체 삭제"를 누를 때 **파일 하나 지우면 끝**이다.
- 디버깅할 때 `cat`으로 열어볼 수 있다.

### 매칭 규칙

```swift
let similarityThreshold: Float = 0.78

func suggestName(for embedding: [Float]?) -> String? {
    guard let match = bestMatch(for: embedding) else { return nil }
    return match.score >= similarityThreshold ? match.profile.name : nil
}
```

- 질의 벡터를 L2 정규화한 뒤, 저장된 벡터와 **내적**을 취한다.
  둘 다 단위 벡터이므로 내적 = 코사인 유사도다.
- `score > bestScore`로 최댓값을 찾고, **0.78 이상일 때만** 이름을 제안한다.
- 차원이 다른 프로필은 후보에서 제외한다(`normalizedEmbedding.count == query.count`).

### 등록 / 갱신

```swift
let alpha: Float = 0.35
updated[i] = (1 - alpha) * stored[i] + alpha * new[i]     // EMA
profiles[index].normalizedEmbedding = l2Normalize(updated)
profiles[index].sampleCount += 1
```

이름이 같은 프로필이 이미 있으면 **지수이동평균**으로 조금씩 섞는다.
새 녹음 하나가 지문을 통째로 덮어쓰면, 목이 쉰 날 한 번의 녹음으로
지문이 망가진다. α = 0.35는 새 표본에 35%만 반영한다는 뜻으로,
3~4번의 표본이면 절반 이상 새 값에 수렴한다.

정규화는 합성 후 **다시** 한다. 두 단위 벡터의 가중 평균은 단위 벡터가 아니기 때문이다.

### 저장 실패 정책

```swift
private func save() {
    do { ... } catch {
        // Local write failures are non-fatal: worst case a name isn't remembered.
    }
}
```

지문 저장이 실패해도 녹음과 대화록은 멀쩡하다. 사용자에게 알람을 띄우는 대신
조용히 넘어간다 — 다음에 이름을 다시 정하면 된다.

---

## 4. 파일 저장소

```
Application Support/
├── Recordings/            ← 원본 오디오 (Recording.audioFileName)
│   └── <UUID>.m4a
├── Whispeep/
│   └── voiceprints.json   ← 목소리 지문
└── WhispeepModels/        ← 온디바이스 모델 (MODELS.md 참조)
    ├── whisper/
    └── diarizer/
```

`RecordingStorage`가 디렉터리 생성을 담당하고, 접근할 때마다 존재를 보장한다.

```swift
static var audioDirectory: URL {
    let dir = base.appendingPathComponent("Recordings", isDirectory: true)
    if !FileManager.default.fileExists(atPath: dir.path) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    return dir
}
```

삭제 순서는 **DB 먼저, 파일 나중**이다. 반대로 하면 파일은 지웠는데 행이 남아
"재생할 수 없는 녹음"이 목록에 남는다. 행이 사라지면 사용자 입장에서
이미 없어진 것이므로, 파일 삭제가 실패해도(권한 등) 치명적이지 않다.

---

## 5. 마이그레이션

현재 `Schema` 버전은 1이고 마이그레이션 계획이 없다. 필드를 추가할 때 지켜야 할 규칙:

| 변경 | 안전한가 | 방법 |
| :--- | :--- | :--- |
| 옵셔널 필드 추가 | ✅ | 그냥 추가. 기존 행은 `nil` |
| 기본값 있는 필드 추가 | ✅ | `@Attribute` 기본값 또는 계산 프로퍼티 |
| 필드 이름 변경 | ⚠️ | `@Attribute(originalName:)` 필요 |
| 필드 타입 변경 | ❌ | 새 필드 + 마이그레이션 코드 |
| `TranscriptDocument` 필드 추가 | ✅ | **`var` + 기본값**이면 기존 JSON도 디코드된다 |

`TranscriptDocument`는 `Codable`이므로 **새 필드에 기본값을 주는 것**이
사실상의 마이그레이션이다. `let`으로 선언하고 기본값이 없으면
기존 녹음의 JSON 디코드가 실패해 대화록이 사라진다.

```swift
// 좋은 예 — 기존 JSON도 디코드된다
var summary: String? = nil

// 나쁜 예 — 기존 JSON 디코드 실패
let summary: String
```

---

## 6. 백업 / 초기화

| 대상 | 방법 |
| :--- | :--- |
| 녹음 | 라이브러리에서 스와이프 → 삭제 (행 + 오디오 파일 함께 제거) |
| 목소리 지문 | 설정 → 목소리 지문 목록에서 각 항목의 ✕ (`delete(id:)`) |
| 모델 | 설정 → 온디바이스 모델 → 삭제 (`ModelManager.deleteModels()`) |

전체 초기화가 필요하면 앱을 삭제하면 된다. iCloud 백업에는
`Application Support`가 포함되므로, 백업에서 복원하면 녹음과 지문이 함께 돌아온다
(모델 652MB도 함께 백업된다는 점은 주의).
