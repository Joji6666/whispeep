# 아키텍처

이 문서는 Whispeep이 **어떻게 조립되어 있는지**를 설명한다. 알고리즘 자체는
[PIPELINE.md](PIPELINE.md), 모델 파일은 [MODELS.md](MODELS.md)를 본다.

---

## 1. 한 줄 요약

> SwiftUI + SwiftData로 그린 iPhone 앱 하나. 오디오가 기기를 떠나는 코드 경로가 **없다**.
> WhisperKit(받아쓰기)과 FluidAudio(화자 분리)를 **순차 실행**해서 피크 메모리를 모델 1개분으로 유지한다.

---

## 2. 계층 구조

```
┌──────────────────────────────────────────────────────────────┐
│  Views (SwiftUI)                                             │
│  LibraryView · RecordView · TranscriptView · SettingsView    │
│  ModelSetupView · PlayerBar · WhispeepComponents             │
└───────────────────────────┬──────────────────────────────────┘
                            │ @EnvironmentObject / @Query
┌───────────────────────────┴──────────────────────────────────┐
│  AppEnvironment  (WhispeepApp.swift)                         │
│  ModelManager · VoiceprintStore · ProcessingService 주입        │
└───────────────────────────┬──────────────────────────────────┘
                            │
┌───────────────────────────┴──────────────────────────────────┐
│  Services                                                    │
│  ┌────────────┬──────────────┬──────────────┬──────────────┐ │
│  │ Audio      │ Pipeline     │ Model        │ Storage      │ │
│  │ Recorder   │ Processing   │ ModelManager │ Voiceprint   │ │
│  │ Preprocess │ Merger       │              │ (JSON)       │ │
│  │ Playback   │ Editor       │              │              │ │
│  └────────────┴──────────────┴──────────────┴──────────────┘ │
└───────────────────────────┬──────────────────────────────────┘
                            │
┌───────────────────────────┴──────────────────────────────────┐
│  Models (순수 값 타입 + SwiftData @Model)                      │
│  STTWord/STTSegment · SpeakerTurn · DiarizedUtterance        │
│  SilenceMarker · SpeakingPaceMetrics · TranscriptDocument    │
│  Recording(@Model) · SpeakerVoiceprintProfile                │
└───────────────────────────┬──────────────────────────────────┘
                            │
┌───────────────────────────┴──────────────────────────────────┐
│  Core (디자인/포맷 유틸)                                        │
│  AppTheme(색·타이포·카드) · TimeText(시간 포맷)                  │
└──────────────────────────────────────────────────────────────┘
```

**의존 방향은 항상 위 → 아래 한 방향이다.** `Models`는 아무것도 import하지 않고
(Foundation 제외), `Core`도 마찬가지다. 덕분에 병합·말속도 로직은 UI 없이도 검증할 수 있다.

---

## 3. 파일 지도

| 경로 | 줄 수 | 역할 |
| :--- | ---: | :--- |
| `Whispeep/App/WhispeepApp.swift` | 94 | `@main`, `AppEnvironment`, `RootView`, 기본 언어 등록 |
| `Whispeep/Core/AppTheme.swift` | 201 | `Ink` 팔레트, `SpeakerPalette`, `WType`, `.card()` |
| `Whispeep/Core/TimeText.swift` | 56 | `clock`, `summary`, `dayLabel`, `timeOfDay` |
| `Whispeep/Models/Recording.swift` | 130 | SwiftData `@Model`, `RecordingStatus`, 파일 저장소 |
| `Whispeep/Models/TranscriptModels.swift` | 180 | 파이프라인 값 타입 + `TranscriptDocument` |
| `Whispeep/Services/Audio/AudioPreprocessor.swift` | 201 | 16kHz 모노 변환 + 100ms RMS |
| `Whispeep/Services/Audio/AudioRecorder.swift` | 192 | AAC 44.1kHz 녹음, 일시정지, 레벨 미터 |
| `Whispeep/Services/Audio/PlaybackController.swift` | 242 | 재생, 화자 필터 점프, 게인 보정 |
| `Whispeep/Services/Model/ModelManager.swift` | 201 | 다운로드 + 무결성 검사 + 삭제 |
| `Whispeep/Services/Model/ModelCachePruner.swift` | 88 | 이전 설치가 남긴 Core ML 컴파일 캐시 정리 |
| `Whispeep/Services/Pipeline/ProcessingService.swift` | 561 | 4단계 오케스트레이션 |
| `Whispeep/Services/Pipeline/TranscriptMerger.swift` | 436 | 화자 분할·병합·침묵·말속도 |
| `Whispeep/Services/Pipeline/SpeakerRefiner.swift` | 655 | 전역 화자 정리(병합·흡수·지정 수 강제) |
| `Whispeep/Services/Pipeline/TranscriptEditor.swift` | 150 | 이름 변경·병합·스왑·내보내기 |
| `Whispeep/Services/Storage/VoiceprintStore.swift` | 157 | 목소리 지문 저장/매칭(코사인) |
| `Whispeep/Views/**` | 3,152 | 화면 5개 + 컴포넌트 |

총 6,696줄. 외부 의존성은 `WhisperKit`과 `FluidAudio` 둘뿐이다.

---

## 4. 동시성 모델

이 앱에서 가장 조심해야 하는 부분이다. 규칙은 세 가지다.

### 4.1 서비스는 `@MainActor`

`ModelManager`, `VoiceprintStore`, `ProcessingService`, `PlaybackController`,
`AudioRecorder` 전부 `@MainActor final class ... ObservableObject`다.
`@Published` 값을 뷰가 직접 읽으므로, 갱신 지점을 한 액터로 모으는 편이 안전하다.

### 4.2 무거운 작업은 `offMain`으로 탈출

`ProcessingService`의 블로킹 작업(변환·화자분리)은 메인 액터에서 돌리면 안 된다.
`Task.detached`나 `Task { }`는 협조적 스레드 풀을 굶길 수 있으므로 GCD를 쓴다.

```swift
private func offMain<T>(_ work: @escaping () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async {
            do { continuation.resume(returning: try work()) }
            catch { continuation.resume(throwing: error) }
        }
    }
}
```

`Sendable` 경계를 넘는 값은 `[Float]`, `PreprocessedAudio`, `STTSegment`처럼
전부 값 타입이다. 클래스 참조를 넘기지 않는다.

### 4.3 모델 인스턴스는 한 번에 하나

```swift
// ProcessingService
private var whisper: WhisperKit?
private var diarizer: DiarizerManager?
private var diarizerModels: DiarizerModels?
```

화자 분리가 끝나면 `diarizer = nil; diarizerModels = nil`로 즉시 해제하고,
그 다음 Whisper를 로드한다. Whisper는 이후 재사용을 위해 따뜻하게 유지한다
(같은 폴더면 `ensureWhisper`가 캐시를 돌려준다).

---

## 5. 메모리 전략

| 시점 | 상주하는 것 | 대략 |
| :--- | :--- | ---: |
| 대기 | 없음 | ~40MB |
| 전처리 | 16kHz float 샘플 배열 | 90분 ≈ 345MB |
| 화자 분리 | 샘플 + diarizer(≈13MB) | 360MB |
| 화자 분리 직후 | **샘플 해제** (`prepared.samples = []`) | 13MB |
| 받아쓰기 | Whisper(≈630MB) | 670MB |
| 완료 | Whisper 캐시만 | 670MB |

핵심은 **`prepared.samples = []`** 한 줄이다. 16kHz float32는 분당 약 3.8MB라
1시간 회의면 230MB가 넘는다. 이 배열은 화자 분리에만 쓰이므로,
Whisper가 로드되기 전에 버려서 두 모델 + 샘플이 동시에 존재하는 순간을 없앤다.
WAV 파일은 디스크에 남아 있으니 Whisper는 경로로 읽는다.

표의 숫자는 **상주량**이고, 피크는 따로 봐야 한다. Core ML은 모델을 처음 로드할 때
기기 칩에 맞춰 specialize 하며, 그 순간의 피크는 가중치보다 크고 **결과를 디스크에
캐시**한다. 그래서 `WhisperKitConfig(prewarm: true)`로 세 번들을 하나씩 로드·해제하고,
파이프라인 시작 전에 여유 공간 1GB를 확인한다(`ensureDiskSpace`). 공간이 없으면
specialize 캐시를 쓰지 못해 iOS가 프로세스를 SIGKILL로 정리한다 —
[TROUBLESHOOTING.md](TROUBLESHOOTING.md) 참조.

또한 `AudioInputOptions.audioLoadingMode = .incremental`을 써서 WhisperKit이
WAV 전체를 한 번에 메모리에 올리지 않게 한다.

---

## 6. 데이터 흐름 (한 번의 녹음)

```
RecordView
  └─ AudioRecorder.start()             AAC .m4a → Application Support/Recordings/<uuid>.m4a
       └─ stop() → Recording(status: .processing) 저장 (SwiftData)

TranscriptView.task
  └─ ProcessingService.process(audioURL:languageCode:expectedSpeakers:modelManager:)
       ├─ 1. AudioPreprocessor.prepare       → PreprocessedAudio(samples, rms, wavURL)
       ├─ 2. DiarizerManager.performCompleteDiarization(samples)  → [SpeakerTurn]
       │      └─ samples 해제, diarizer 해제
       │      └─ SpeakerRefiner.refine  (자동/지정 모두: 병합 → 조각·조용한 턴 흡수 → 수 맞춤)
       ├─ 3. TranscriptMerger.canonicalize   → SPEAKER_00… 재키잉 + 평균 임베딩
       ├─ 4. WhisperKit.transcribe(wav, wordTimestamps: true)     → [STTSegment]
       └─ 5. TranscriptMerger.merge          → [DiarizedUtterance]
              · splitBySpeaker   (단어 타임스탬프로 화자 경계 절단)
              · 침묵 마커        (gap ≥ 1.5s AND RMS ≤ 0.015)
              · 말속도          (CPS / WPM, 평균×1.35 이상이면 fast)
              · speakerLevels   (재생 게인 0.78~1.0)
              · rekey           (텍스트를 만든 화자만 남기고 화자 1,2,3… 재번호)
  └─ TranscriptDocument → JSON blob → recording.transcriptData
```

`transcriptData`는 단일 `Data` 블롭이다. 라이브러리 목록은 `Recording`의 가벼운 필드만
읽고, 상세 화면에 들어갈 때만 디코드한다. 1,000개 녹음이 쌓여도 목록 스크롤이
무거워지지 않는 이유다.

---

## 7. 왜 이 구조인가

| 결정 | 대안 | 이유 |
| :--- | :--- | :--- |
| 화자 분리 → 받아쓰기 **순차** | 병렬 | 동시에 올리면 피크가 1.3GB를 넘어 iPhone에서 jetsam 위험. 순차면 ~700MB |
| 전사 결과를 **JSON 블롭**으로 저장 | 발화별 SwiftData 행 | 수백 행 마이그레이션/쿼리 비용보다, 한 번에 읽고 쓰는 편이 단순하고 빠름 |
| 화자 ID를 `SPEAKER_00`으로 **재키잉** | FluidAudio 원본 ID | 원본 클러스터 ID는 임의값이라 색·이름·정렬이 흔들린다 |
| 침묵을 **RMS로 재검증** | 시간 간격만 사용 | 시끄러운 카페에서 5초 간격이 "침묵"으로 잘못 표시되는 것을 막는다 |
| 말속도를 **계산으로** | 별도 모델 | 모델 없이 CPS/WPM만으로 PRD가 원하는 수준을 충족 |
| 볼륨 보정을 **재생 게인**으로 | 오디오 파형 재작성 | 원본을 건드리지 않아 되돌릴 수 있고, 화자 필터와 독립적으로 동작 |
| 목소리 지문을 **로컬 JSON** | Keychain / DB | 벡터 하나에 수 KB. 파일 하나가 디버깅·백업·삭제 모두 쉽다 |

---

## 8. 환경 제약 (이 저장소 특유의 두 가지)

빌드가 특이하게 보이는 데는 이유가 있다. 자세한 증상과 해결은
[TROUBLESHOOTING.md](TROUBLESHOOTING.md)에 있다.

1. **`Packages/FluidAudioCore`** — FluidAudio를 그대로 의존하면 `PocketTts` 쪽
   매크로 플러그인이 이 툴체인에서 실패한다. `traits: [.trait(name: "Diarizer")]`만
   켠 얇은 래퍼 패키지를 두고 `import FluidAudioCore`로 쓴다.
2. **`OTHER_SWIFT_FLAGS = -Xfrontend -disable-sandbox`** — Swift 매크로 플러그인이
   샌드박스 안에서 실행되지 못해 `@Model`, `@State` 등이 전부 컴파일 실패한다.
   플래그로 플러그인 실행 샌드박스를 끈다.

---

## 9. 확장 지점

- **모델 교체**: `ModelManager.whisperVariant` 상수만 바꾸면 다른 WhisperKit 변형으로 전환.
  `Models/`의 폴더 구조도 같은 규칙을 따른다.
- **언어 추가**: `LanguageOption.all`에 항목 추가 + `UserDefaults["whispeep.language"]`.
- **새 주석(annotation)**: `TranscriptMerger.merge`에서 `DiarizedUtterance`에 필드를 더하고
  `TranscriptView/UtteranceRow`에 렌더링만 붙이면 된다.
- **요약 기능**: PRD에서 의도적으로 제외했다. 넣는다면 `ProcessingService`의
  `assembling` 단계 뒤에 순수 텍스트 단계로 추가하는 것이 자연스럽다(모델 메모리 영향 없음).

---

더 읽기: [PIPELINE.md](PIPELINE.md) · [DATA_MODEL.md](DATA_MODEL.md) ·
[MODELS.md](MODELS.md) · [DESIGN_SYSTEM.md](DESIGN_SYSTEM.md) ·
[VERIFICATION.md](VERIFICATION.md) · [TROUBLESHOOTING.md](TROUBLESHOOTING.md)
