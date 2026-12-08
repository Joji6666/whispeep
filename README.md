# Whispeep

**듣고, 나누고, 남깁니다.** 100% 온디바이스 녹음 · 화자 분리 · 받아쓰기 iOS 앱.

<p align="center">
  <img src="Docs/screenshots/library.png" width="240" alt="라이브러리">
  <img src="Docs/screenshots/transcript.png" width="240" alt="받아쓰기">
  <img src="Docs/screenshots/setup.png" width="240" alt="모델 준비">
</p>

Whispeep은 서버에 아무것도 보내지 않습니다. 음성 인식(Whisper)과 화자 분리(pyannote + WeSpeaker)가
모두 기기 안에서 실행되고, 결과는 기기 로컬에만 저장됩니다. 서버 비용이 없으니 구독도 없습니다.

---

## 1. 무엇이 들어있나

| 기능 | 구현 |
| :--- | :--- |
| 온디바이스 받아쓰기 | `WhisperKit` + `whisper-large-v3-turbo` (CoreML / ANE) |
| 온디바이스 화자 분리 | `FluidAudio` + `pyannote_segmentation` + `wespeaker_v2` |
| 화자 이름 자동 제안 | 로컬 목소리 지문(Voiceprint) + 코사인 유사도(0.78) + EMA 갱신 |
| 화자 1-클릭 병합 / 순서 바꾸기 | 발화 재매핑 후 타임스탬프 유지한 채 재병합 |
| 특정 화자만 골라 듣기 | 화자별 재생 구간만 이어서 재생(구간 점프) |
| 침묵 · 뜸 표시 | 인접 발화 간격 + RMS 에너지로 실제 정적 검증 (1.5s / 4.0s) |
| 말속도 변화 감지 | 발화 시간 대비 음절 수(CPS) · WPM, 평균의 1.35배 이상 강조 |
| 가벼운 볼륨 보정 | 화자별 평균 RMS 비교 후 재생 게인 0.78~1.0 |
| 저장 | SwiftData(녹음/대화록) + JSON(목소리 지문), 오디오는 Application Support |

무거운 음성 분리(Speech Separation)나 온디바이스 LLM 요약은 PRD에 따라 의도적으로 넣지 않았습니다.

## 2. 파이프라인

```
오디오(녹음 .m4a / 파일 가져오기)
  │
  ├─ 1. AudioPreprocessor      16kHz mono PCM + 100ms RMS 배열 (한 번의 패스로 둘 다)
  ├─ 2. DiarizationService     FluidAudio pyannote + WeSpeaker → 화자 구간 + 임베딩
  │      (끝나면 모델 즉시 해제 — 피크 메모리를 모델 1개로 유지)
  ├─ 3. TranscriptionService   WhisperKit turbo, word timestamp 포함
  ├─ 4. TranscriptMerger       단어 타임스탬프로 화자 경계에서 문장 분할 → 병합
  │                            → 침묵 마커 → 말속도/CPS → 화자별 RMS
  └─ 5. VoiceprintStore        임베딩 L2 정규화 후 기존 지문과 비교해 이름 제안
```

핵심 설계 포인트 하나: Whisper 세그먼트는 20초가 넘기도 해서 한 세그먼트에 여러 화자가
섞입니다. 그래서 `wordTimestamps: true`로 단어 시각을 받아 **단어 중간 지점이 어느 화자 구간에
속하는지**로 문장을 정확히 자릅니다(`TranscriptMerger.splitBySpeaker`). 한 단어만 튀는 경우는
앞뒤 화자가 같으면 되돌리는 스무딩을 넣었습니다.

## 3. 모델

앱이 최초 실행 시 직접 내려받아 `Application Support/WhispeepModels/`에 보관합니다(총 약 670MB).
이후에는 완전 오프라인으로 동작합니다.

| 모델 | 크기 | 출처 |
| :--- | :--- | :--- |
| `openai_whisper-large-v3-v20240930_turbo_632MB` | 약 632MB | `argmaxinc/whisperkit-coreml` (MIT) |
| `pyannote_segmentation.mlmodelc` + `wespeaker_v2.mlmodelc` | 약 40MB | FluidAudio 모델 허브 (Apache-2.0 / CC-BY-4.0) |

내려받은 번들이 중간에 끊기면 Core ML이 로드하지 못하므로, `ModelManager`가
`coremldata.bin` 존재 여부로 무결성을 검사하고 불완전하면 캐시를 지우고 다시 받습니다.

## 4. 실행

```bash
open Whispeep.xcodeproj      # Xcode 16 이상, iOS 18.0+, iPhone
```

- 실기기: Signing Team 지정 후 실행. 첫 실행에서 모델 다운로드(약 670MB, Wi-Fi 권장).
- 시뮬레이터: Core ML이 CPU로만 돌아 분석이 느립니다(44초 오디오 ≈ 90초). 기능 확인용으로만 권장.

### 디버그 훅 (DEBUG 빌드 전용)

```bash
xcrun simctl launch <UDID> com.whispeep.app -autodownload-models        # 모델 자동 다운로드
xcrun simctl launch <UDID> com.whispeep.app -demo-audio meeting.wav     # Documents의 오디오를 넣고 분석 화면으로
xcrun simctl launch <UDID> com.whispeep.app -show-settings              # 설정 시트 열기
```

## 5. 프로젝트 구조

```
Whispeep/
  App/            WhispeepApp, RootView, AppEnvironment
  Core/           AppTheme(색·타이포), TimeText
  Models/         TranscriptModels(발화·침묵·말속도), Recording(SwiftData)
  Services/
    Audio/        AudioRecorder, AudioPreprocessor, PlaybackController
    Model/        ModelManager(다운로드·무결성 검사)
    Pipeline/     ProcessingService, TranscriptMerger, TranscriptEditor
    Storage/      VoiceprintStore
  Views/          Library, Recorder, Transcript, Settings, Setup, Components
Packages/
  FluidAudioCore/ FluidAudio를 Diarizer 트레이트만 켜서 감싸는 로컬 패키지
```

## 6. 이 환경에서의 두 가지 우회

둘 다 이 머신의 Xcode 툴체인 문제를 피하기 위한 것이고, 일반 환경에서는 지워도 됩니다.

1. **`Packages/FluidAudioCore`** — FluidAudio 0.18.6의 `Package@swift-6.2.swift`는 트레이트를
   지원합니다. 이 Xcode(27.1)에서 `@TaskLocal` 매크로가 `swift-plugin-server` 오류로 확장되지
   않아, TTS 서브시스템을 끄고 `Diarizer` 트레이트만 켠 얇은 래퍼를 두었습니다. 우리가 쓰는 건
   화자 분리뿐이라 기능 손실은 없습니다.
2. **`OTHER_SWIFT_FLAGS = -Xfrontend -disable-sandbox`** — 이 환경에서는 매크로 플러그인이
   샌드박스를 적용하지 못해 SwiftUI/SwiftData 매크로까지 실패합니다. 정상 툴체인에서는 이 플래그를
   빼는 것이 좋습니다.

## 7. 검증한 것

- 모델 다운로드 → 무결성 검사 → `준비됨` 상태 전환 (시뮬레이터 실측)
- 36초 한국어 오디오: 한국어 받아쓰기, 문장 분리, `긴 침묵 4.8초` 마커, 재생 바
- 44초 3인 영어 오디오: 화자 2개로 분리·색상 구분, 화자 경계에서 말풍선 분할, `긴 침묵 5.2초`
- 화자 수를 직접 지정하는 옵션(자동/2~5명)과 어긋날 때의 복구 경로
- 화자 분리 임계값 튜닝: 0.7(기본)은 합쳐지는 경우가 많아 **0.65**로 조정

## 8. 알려진 제한

- 화자 분리는 합성 TTS 음성에서 특히 약합니다(같은 목소리의 피치만 바꾼 오디오는 한 사람으로
  묶입니다). 실제 회의 음성에서 훨씬 잘 나뉩니다.
- 90분을 넘는 오디오는 한 번에 처리하지 않습니다(메모리 보호).
- 화자 분리와 받아쓰기는 순차 실행이라 1시간 회의는 기기에서 수 분 걸립니다.
- 요약·번역·클라우드 동기화는 범위에서 제외했습니다(PRD 4장).

## 9. 라이선스

앱 코드는 이 저장소 기준이며, 사용한 모델과 라이브러리는 각 라이선스를 따릅니다.
WhisperKit(MIT), FluidAudio(Apache-2.0), pyannote(CC-BY-4.0), WeSpeaker(Apache-2.0).
