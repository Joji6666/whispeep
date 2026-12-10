# 모델

Whispeep은 서버를 쓰지 않는다. 대신 **652MB짜리 모델 두 벌**을 기기에 내려받아
Core ML로 돌린다. 이 문서는 그 두 벌이 무엇이고, 어디에 놓이고, 어떻게 검증되는지를 다룬다.

---

## 1. 무엇을 쓰는가

| 역할 | 모델 | 런타임 | 크기 | 연산 |
| :--- | :--- | :--- | ---: | :--- |
| 받아쓰기 | `openai_whisper-large-v3-v20240930_turbo_632MB` | WhisperKit 1.1.1 | **638MB** | ANE + CPU |
| 화자 분할 | `pyannote_segmentation` (community-1) | FluidAudio 0.18.6 | **5.5MB** | CPU |
| 화자 임베딩 | `wespeaker_v2` | FluidAudio 0.18.6 | **7.6MB** | CPU |

합계 **652MB**, 파일 37개.

### Whisper large-v3 turbo

- 인코더 32층 / 디코더 4층 (`config.json`: `encoder_layers: 32`, `decoder_layers: 4`)
- `d_model 1280`, `num_mel_bins 128`, `vocab_size 51866`, 가중치 `float16`
- 저장 정밀도는 `Mixed (Float16, Palettized 4bit, Sparse)` — Argmax의 turbo 변환이
  4bit 팔레트화와 희소화를 섞어 632MB로 줄인 결과다. 원본 large-v3(약 1.5GB)의 절반 이하.
- 번들 4개: `MelSpectrogram`(392KB) → `AudioEncoder`(417MB) → `TextDecoder`(209MB)
  + `TextDecoderContextPrefill`(12MB, 프롬프트 프리필 가속용)

> `TextDecoderContextPrefill`은 `usePrefillPrompt: true`일 때 쓰인다.
> 이걸 빼면 첫 토큰 생성이 느려진다. 무결성 검사에서는 필수로 보지 않지만
> (구버전 변형에 없을 수 있음) 있으면 확실히 빠르다.

### pyannote community-1 + WeSpeaker

- `pyannote_segmentation.mlmodelc` — "누가 언제 말하는가"를 프레임 단위로 잘라내는 분할기.
  출력은 화자 슬롯별 활성 확률(겹침 발화도 어느 정도 처리).
- `wespeaker_v2.mlmodelc` — 분할된 구간에서 **256차원 화자 임베딩**을 뽑는 인코더.
  이 벡터가 클러스터링과 목소리 지문 매칭의 재료다.
- 라이선스: **CC-BY-4.0** (`Models/speaker-diarization/provenance.json`)
- 원본: `pyannote/speaker-diarization-community-1`, FluidAudio가 Core ML로 변환
- 출처 기록: `provenance.json`에 변환 환경(coremltools 9.0b1, torch 2.8.0,
  pyannote-audio 4.0.0)과 각 파일 sha256이 남아 있다. 상태는
  `"historically-reconstructed"` — 원본 체크아웃 리비전이 완전히 증명된 것은 아니다.

---

## 2. 어디에 놓이는가

앱은 모델을 **Application Support/WhispeepModels/** 아래에서 찾는다.

```
<앱 컨테이너>/Library/Application Support/WhispeepModels/
├── whisper/
│   └── models/argmaxinc/whisperkit-coreml/
│       └── openai_whisper-large-v3-v20240930_turbo_632MB/
│           ├── MelSpectrogram.mlmodelc/
│           ├── AudioEncoder.mlmodelc/
│           ├── TextDecoder.mlmodelc/
│           ├── TextDecoderContextPrefill.mlmodelc/
│           ├── config.json
│           └── generation_config.json
└── diarizer/
    ├── pyannote_segmentation.mlmodelc/
    ├── wespeaker_v2.mlmodelc/
    ├── plda-parameters.json
    ├── xvector-transform.json
    └── .fluidaudio-revision
```

저장소의 `Models/`는 **위 구조를 그대로 복제해 둔 스냅샷**이다.

```
Models/
├── whisper/models/argmaxinc/whisperkit-coreml/<variant>/...   ← whisperRoot에 대응
└── speaker-diarization/...                                    ← diarizerRoot에 대응
```

이름만 다르고 내부는 동일하다. 그래서 복사만 하면 오프라인으로 바로 동작한다.

### 오프라인 설치

```bash
# 시뮬레이터에 이미 설치된 앱의 컨테이너를 찾아 모델을 밀어 넣는다
Scripts/install-models.sh
```

스크립트가 하는 일:

1. `Models/` 존재 확인 (없으면 안내 후 종료)
2. `xcrun simctl get_app_container booted com.whispeep.app data` 로 컨테이너 경로 획득
3. `Application Support/WhispeepModels/whisper` ← `Models/whisper`
   `Application Support/WhispeepModels/diarizer` ← `Models/speaker-diarization`
4. 앱을 재실행하면 설정 화면이 즉시 "준비됨"으로 표시된다

실기기라면 Xcode의 Devices 창에서 컨테이너를 열어 같은 경로에 복사하거나,
그냥 앱 안에서 **모델 내려받기**를 누르면 된다(네트워크 필요).

---

## 3. 왜 Git LFS인가

`AudioEncoder/weights/weight.bin`이 402MB, `TextDecoder/weights/weight.bin`이 194MB다.
GitHub는 100MB가 넘는 파일을 일반 커밋으로 받지 않는다. `.gitattributes`가
바이너리만 LFS로 보낸다.

```gitattributes
Models/**/weights/*.bin     filter=lfs
Models/**/coremldata.bin    filter=lfs
Models/**/analytics/*.bin   filter=lfs
Models/**/*.mil             filter=lfs
Models/**/plda-parameters.json filter=lfs
```

`config.json`, `metadata.json`, `xvector-transform.json`, `.fluidaudio-revision`은
텍스트라서 일반 git에 남는다. 결과적으로 LFS 객체 25개 / 약 660MB.

```bash
git lfs install            # 클론한 사람이 한 번
git lfs pull               # 포인터만 받았다면 실제 바이너리 내려받기
```

> 클론 직후 `Models/**/weight.bin`이 130바이트짜리 텍스트 포인터라면 `git lfs pull`을
> 안 한 것이다. 앱은 그 파일을 "불완전한 번들"로 판정하고 다시 받으라고 안내한다.

---

## 4. 무결성 검사 — `ModelManager`

다운로드가 중간에 끊기면 **폴더는 있는데 Core ML이 로드에 실패**하는 상태가 된다.
이때 "모델이 있다"고 판단하면 사용자는 원인 모를 실패를 보게 된다.
그래서 `locateWhisperModelFolder()`는 존재 여부가 아니라 **번들 완성도**를 본다.

```swift
private func isCompleteModelBundle(_ bundle: URL) -> Bool {
    let hasCoreMLData = exists(bundle/coremldata.bin)
    let hasPayload = exists(bundle/weights/weight.bin) || exists(bundle/model.mil)
    return hasCoreMLData && hasPayload
}
```

Whisper는 `MelSpectrogram`, `AudioEncoder`, `TextDecoder` **셋 다** 통과해야 한다.
화자 분리는 `pyannote_segmentation` + `wespeaker_v2` 둘 다.

검사에 실패하면 상태는 `.missing`으로 돌아가고, `downloadWhisper()`가
`whisperRoot`를 통째로 지운 뒤 다시 받는다. 반쯤 받은 캐시를 남겨두면
HuggingFace 캐시가 "이미 있다"고 착각해 영원히 실패하기 때문이다.

```swift
if locateWhisperModelFolder() == nil {
    try? FileManager.default.removeItem(at: whisperRoot)   // 반드시 지우고 시작
}
```

---

## 5. 다운로드 흐름

```
ModelSetupView.task
  └─ ModelManager.refresh()                 상태: checking → missing | ready
       └─ downloadAll()
            ├─ downloadWhisper()
            │    WhisperKit.download(variant:downloadBase:progressCallback:)
            │      downloadBase = Application Support/WhispeepModels/whisper
            │      → 진행률 콜백이 0…1 프랙션을 @Published로 갱신
            └─ downloadDiarizer()
                 DiarizerModels.download(to: diarizerRoot, progressHandler:)
```

진행률이 UI에 살아 있으려면 뷰가 `ModelManager`를 **직접** `@EnvironmentObject`로
받아야 한다. 초기 구현은 `AppEnvironment`를 통해서만 노출했는데, 그 경우
`@Published` 변경이 뷰까지 전파되지 않아 진행률이 "필요"에서 멈춰 보였다.

`diskUsage()`는 Application Support 전체를 순회해 실제 점유 바이트를 돌려주고,
설정 화면이 이를 MB로 표시한다.

### 삭제

`deleteModels()`는 `WhispeepModels` 루트를 지우고 빈 폴더를 다시 만든다.
녹음과 목소리 지문은 다른 경로라 함께 지워지지 않는다.

---

## 6. 모델 교체하기

다른 Whisper 변형(예: `openai_whisper-small`)으로 바꾸려면:

1. `ModelManager.whisperVariant` 상수를 바꾼다.
2. 앱에서 모델을 다시 받는다(또는 `Models/`에 같은 구조로 넣는다).
3. `whisperApproxSize` / `whisperDisplayName` 문구를 맞춘다.
4. `Docs/MODELS.md`의 표를 갱신한다 — 이 문서가 기준이다.

`TranscriptDocument.modelVariant`에 처리 당시 변형 이름이 저장되므로,
나중에 모델을 바꿔도 기존 대화록이 어느 모델로 만들어졌는지 추적할 수 있다.

---

## 6.5 컴파일 캐시 — 실사용 1.1GB의 정체

모델 파일만 638MB인데, 실기기 컨테이너는 그보다 훨씬 크다. Core ML이 모델을 기기용으로
컴파일한 결과를 `Library/Caches/<bundle-id>/com.apple.e5rt.e5bundlecache/<os>/<hash>`에
남기기 때문이다. 이 캐시는 **모델 파일 해시**로 키가 잡히므로, 빌드가 바뀌면 새 항목이
생기고 **이전 항목은 지워지지 않는다**.

실측(아이폰 17, 2026-12-10):

| 항목 | 크기 |
| :--- | ---: |
| `Library/Application Support` (모델 638MB + 녹음) | 663MB |
| `Library/Caches` — 컴파일 캐시 | 1,279MB → **426MB** (정리 후) |
| 기타(SplashBoard, huggingface, tmp) | 11MB |
| **합계** | 1,976MB → **1,118MB** |

컴파일 캐시 안에는 **Whisper 번들이 426.2MB씩 세 벌** 쌓여 있었다(설치 3회분).

`ModelCachePruner`가 앱 시작 시 한 세대만 남기고 지운다. 같은 설치가 만드는 항목들은
수십 초 안에 쓰이므로, 가장 최근 항목에서 10분(`generationWindow`)보다 오래된 것은
이전 설치의 잔여물로 본다. 지워진 항목은 다음 로드에서 다시 컴파일되므로 손실은
"한 번 느린 로드"뿐이다.

> 첫 분석이 4분 걸리는 것도 같은 뿌리다. 컴파일이 끝나면 이후 로드는 빠르다
> ([TROUBLESHOOTING.md](TROUBLESHOOTING.md) "첫 분석만 4분 넘게 걸린다").

---

## 7. 알려진 제약

| 제약 | 설명 |
| :--- | :--- |
| 합성 TTS 음성 | 같은 목소리로 피치만 올린 합성음은 임베딩이 거의 움직이지 않아 화자 분리가 되지 않는다. 실제 회의 녹음에서는 정상 동작한다. |
| 겹침 발화 | 두 사람이 동시에 말하는 구간은 한 명으로 귀속된다(Whisper도 한 줄만 만든다). |
| 90분 상한 | `AudioPreprocessor.maxDuration` — 초과 시 명시적 에러. |
| 메모리 | 화자 분리와 받아쓰기를 순차 실행해도 1시간 오디오에서 피크 ~700MB. iPhone 12 이하에서는 30분 단위 분할을 권장. |
| 재배포 | diarizer는 CC-BY-4.0(출처 표기 필요), Whisper 가중치는 MIT. 앱 정보 화면에 출처를 표기한다. |
