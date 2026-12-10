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
| 화자 중복 병합 | 전역 정리(`SpeakerRefiner`)로 갈라진 같은 목소리를 합치고, 유령 화자를 흡수 |
| 화자 수 지정 | 정리된 클러스터를 병합·분할해 자동/2~5명 강제 |
| 화자 이름 자동 제안 | 로컬 목소리 지문(Voiceprint) + 코사인 유사도(0.78) + EMA 갱신 |
| 화자 1-클릭 병합 / 순서 바꾸기 | 발화 재매핑 후 타임스탬프 유지한 채 재병합 |
| 특정 화자만 골라 듣기 | 화자별 재생 구간만 이어서 재생(구간 점프) |
| 침묵 · 뜸 표시 | 인접 발화 간격 + RMS 에너지로 실제 정적 검증 (1.5s / 4.0s) |
| 말속도 변화 감지 | 발화 시간 대비 음절 수(CPS) · WPM, 평균의 1.35배 이상 강조 |
| 가벼운 볼륨 보정 | 화자별 평균 RMS 비교 후 재생 게인 0.78~1.0 |
| 배경 녹음 | 화면 잠금·백그라운드에서도 계속 녹음(`UIBackgroundModes: audio`) |
| 배경 분석 | 잠금화면에서도 분석이 계속 돎 — 분석 중에만 무음 재생으로 세션 유지 |
| 라이브 액티비티 | 잠금화면·다이내믹 아일랜드에 녹음/분석 상태와 단계·경과 시간(위젯 확장) |
| 저장 | SwiftData(녹음/대화록) + JSON(목소리 지문), 오디오는 Application Support |

무거운 음성 분리(Speech Separation)나 온디바이스 LLM 요약은 PRD에 따라 의도적으로 넣지 않았습니다.

## 2. 파이프라인

```
오디오(녹음 .m4a / 파일 가져오기)
  │
  ├─ 1. AudioPreprocessor      16kHz mono PCM + 100ms RMS 배열 (한 번의 패스로 둘 다)
  ├─ 2. DiarizationService     FluidAudio pyannote + WeSpeaker → 화자 구간 + 임베딩
  │      (끝나면 모델·샘플 즉시 해제 — 피크 메모리를 모델 1개로 유지)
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

652MB짜리 모델 두 벌이 **저장소에 함께 들어 있습니다**(Git LFS). 클론하면 바로 오프라인으로
돌릴 수 있고, 앱 안에서 다시 내려받을 수도 있습니다.

| 모델 | 크기 | 출처 |
| :--- | ---: | :--- |
| `openai_whisper-large-v3-v20240930_turbo_632MB` | 638MB | `argmaxinc/whisperkit-coreml` (MIT) |
| `pyannote_segmentation.mlmodelc` + `wespeaker_v2.mlmodelc` | 13MB | FluidAudio 모델 허브 (CC-BY-4.0) |

```bash
git lfs install && git lfs pull   # 클론 직후 한 번
Scripts/install-models.sh         # 시뮬레이터 앱 컨테이너에 주입 → 다운로드 없이 실행
```

내려받은 번들이 중간에 끊기면 Core ML이 로드하지 못하므로, `ModelManager`가
`coremldata.bin` + 가중치 존재로 무결성을 검사하고 불완전하면 캐시를 지우고 다시 받습니다.
자세한 내용은 [Docs/MODELS.md](Docs/MODELS.md).

## 4. 실행

```bash
open Whispeep.xcodeproj      # Xcode 16 이상, iOS 18.0+, iPhone
```

- 실기기: Signing Team 지정 후 실행. 모델은 앱에서 다운로드하거나 `Models/`를 복사.
- 시뮬레이터: Core ML이 CPU로만 돌아 분석이 느립니다(26초 오디오 ≈ 1분). 기능 확인용.

### 디버그 훅 (DEBUG 빌드 전용)

```bash
xcrun simctl launch <UDID> com.whispeep.app -autodownload-models        # 모델 자동 다운로드
xcrun simctl launch <UDID> com.whispeep.app -demo-audio meeting.wav     # Documents의 오디오를 넣고 분석 화면으로
xcrun simctl launch <UDID> com.whispeep.app -show-settings              # 설정 시트 열기
xcrun simctl launch <UDID> com.whispeep.app -whispeep.speakers 2 -demo-audio a.m4a   # 화자 수 고정
xcrun simctl launch --console-pty <UDID> com.whispeep.app -whispeep.debug-speakers    # 화자 병합 판정 로그
xcrun simctl launch --console-pty <UDID> com.whispeep.app -whispeep.debug-timing      # 단계별 소요 시간
xcrun simctl launch <UDID> com.whispeep.app -show-recorder -whispeep.auto-record     # 녹음을 자동 시작(백그라운드 검증용)
xcrun simctl launch <UDID> com.whispeep.app -whispeep.auto-analyze                   # 최근 녹음을 즉시 분석(잠금화면 검증용)
xcrun simctl launch <UDID> com.whispeep.app -whispeep.reset-model-cache              # Core ML 캐시 전부 삭제
xcrun simctl launch <UDID> com.whispeep.app -whispeep.allow-low-space                # 저장 공간 가드 무시(실측용)
```

실기기에서는 `--console`을 붙이지 않는다 — 디버그 세션이 끊길 때 앱도 함께 죽어서
SIGKILL처럼 보인다([TROUBLESHOOTING.md](Docs/TROUBLESHOOTING.md)). 로그는
`Documents/whispeep-debug.log`에 남고 `devicectl device copy from`으로 꺼낸다.

### 라이브 액티비티 미리보기

위젯은 폰에 설치해야만 보인다. 디자인을 고칠 때 기기 왕복(재설치 1회 = 모델 재컴파일
3분)을 피하려고, 그림만 맥에서 렌더한다.

```bash
Scripts/render-activity.sh /tmp/activity
open /tmp/activity    # lock_recording.png, lock_processing.png, island_expanded.png …
```

### 검증용 픽스처

```bash
Scripts/make-fixture.swift /tmp/2spk.m4a \
  "Albert|@0|Today we have three items on the agenda." \
  "Daniel|@5|Sure. We finished the payment module integration." \
  "Albert|@2|Great. Then this week we can wrap up."
```

`voice|pause|text` 형식으로 TTS 턴을 이어 붙여 다화자 오디오를 만듭니다.
자세한 재현 절차는 [Docs/VERIFICATION.md](Docs/VERIFICATION.md).

## 5. 프로젝트 구조

```
Whispeep/
  App/            WhispeepApp, RootView, AppEnvironment
  Core/           AppTheme(색·타이포), TimeText
  Models/         TranscriptModels(발화·침묵·말속도), Recording(SwiftData)
  Services/
    Audio/        AudioRecorder, AudioPreprocessor, PlaybackController, RecordingLiveActivity, BackgroundKeepAlive
    Model/        ModelManager(다운로드·무결성 검사)
    Pipeline/     ProcessingService, TranscriptMerger, TranscriptEditor, SpeakerRefiner
    Storage/      VoiceprintStore
  Views/          Library, Recorder, Transcript, Settings, Setup, Components
WhispeepWidget/   라이브 액티비티 위젯 확장 (잠금화면 + 다이내믹 아일랜드)
Shared/           앱과 위젯이 **각자 컴파일**해 공유하는 ActivityAttributes
Config/           Info.plist (앱·위젯). 빌드 설정으로는 안 들어가는 키를 여기서 넣는다
Packages/
  FluidAudioCore/ FluidAudio를 Diarizer 트레이트만 켜서 감싸는 로컬 패키지
Models/           모델 스냅샷 (Git LFS) — 앱 컨테이너 구조와 동일
Scripts/          install-models.sh, make-fixture.swift
Docs/             설계·파이프라인·모델·검증 문서 + reference(원본 기획)
```

## 6. 문서

| 문서 | 내용 |
| :--- | :--- |
| [AGENT.md](AGENT.md) | 문서 운영 규칙 — 무엇을 바꾸면 무엇을 고치는가 |
| [Docs/ARCHITECTURE.md](Docs/ARCHITECTURE.md) | 계층, 동시성, 메모리 전략, 설계 근거 |
| [Docs/PIPELINE.md](Docs/PIPELINE.md) | 4단계 처리와 모든 임계값 |
| [Docs/DATA_MODEL.md](Docs/DATA_MODEL.md) | SwiftData, Codable, 저장 경로, 마이그레이션 |
| [Docs/MODELS.md](Docs/MODELS.md) | 모델 팩, LFS, 무결성 검사, 교체 방법 |
| [Docs/DESIGN_SYSTEM.md](Docs/DESIGN_SYSTEM.md) | 팔레트, 타이포, 컴포넌트, 화면 구조 |
| [Docs/VERIFICATION.md](Docs/VERIFICATION.md) | 검증 환경·기록·한계, 회귀 체크리스트 |
| [Docs/TROUBLESHOOTING.md](Docs/TROUBLESHOOTING.md) | 실제로 부딪힌 문제와 해결 |
| [Docs/reference/](Docs/reference/) | 원본 PRD / TDD / iOS 구현 가이드 (읽기 전용) |

## 7. 이 환경에서의 두 가지 우회

둘 다 이 머신의 Xcode 툴체인 문제를 피하기 위한 것이고, 일반 환경에서는 지워도 됩니다.
증상과 진단은 [Docs/TROUBLESHOOTING.md](Docs/TROUBLESHOOTING.md).

1. **`Packages/FluidAudioCore`** — FluidAudio 0.18.6의 `Package@swift-6.2.swift`는 트레이트를
   지원합니다. 이 Xcode(27.1)에서 `@TaskLocal` 매크로가 `swift-plugin-server` 오류로 확장되지
   않아, TTS 서브시스템을 끄고 `Diarizer` 트레이트만 켠 얇은 래퍼를 두었습니다. 우리가 쓰는 건
   화자 분리뿐이라 기능 손실은 없습니다.
2. **`OTHER_SWIFT_FLAGS = -Xfrontend -disable-sandbox`** — 이 환경에서는 매크로 플러그인이
   샌드박스를 적용하지 못해 SwiftUI/SwiftData 매크로까지 실패합니다. 정상 툴체인에서는 이 플래그를
   빼는 것이 좋습니다.

## 8. 검증한 것

- 모델 다운로드 → 무결성 검사 → `준비됨` 상태 전환 (시뮬레이터 실측)
- 36초 한국어 오디오: 한국어 받아쓰기, 문장 분리, `긴 침묵 4.8초` 마커, 재생 바
- 26초 2화자 영어 오디오(5초 침묵 삽입): **화자 2명 정확 배정**, `긴 침묵 5.3초` / `짧은 침묵 2.0초`
- 화자 수 지정이 실제로 동작함을 확인 — 이 과정에서 `numClusters`가 무시되는 FluidAudio 동작을
  발견하고 자체 클러스터링으로 대체 ([VERIFICATION.md 5절](Docs/VERIFICATION.md))
- 전역 정리(`SpeakerRefiner`)를 합성 임베딩 10가지 경우로 검증 — 유령 화자 흡수, 3인 유지,
  지정 수 강제 ([VERIFICATION.md 3.1절](Docs/VERIFICATION.md))
- 화자 분리 임계값 튜닝: 0.7(기본)은 합쳐지는 경우가 많아 **0.65**로 조정

## 9. 알려진 제한

- 자동 모드는 합성 TTS 음성을 잘 합칩니다. 화자 수를 지정하면 정확히 나뉩니다.
  실제 회의 음성에서 훨씬 잘 나뉩니다.
- 목소리가 아주 비슷한 두 사람은 자동 모드에서 하나로 합쳐질 수 있습니다. 화자 수를
  지정하면 분리됩니다. 반대로 한 번만 짧게 말한 사람은 병합되지 않도록 유사도 하한(0.72)을
  두었습니다.
- 3인 이상 오디오에서 한 명이 누락될 수 있습니다(44초 3인 클립 → 클러스터 2개).
- 90분을 넘는 오디오는 한 번에 처리하지 않습니다(메모리 보호).
- 화자 분리와 받아쓰기는 순차 실행이라 1시간 회의는 기기에서 수 분 걸립니다.
- 요약·번역·클라우드 동기화는 범위에서 제외했습니다(PRD 4장).

## 10. 라이선스

앱 코드는 이 저장소 기준이며, 사용한 모델과 라이브러리는 각 라이선스를 따릅니다.
WhisperKit(MIT), FluidAudio(Apache-2.0), pyannote(CC-BY-4.0), WeSpeaker(Apache-2.0).
