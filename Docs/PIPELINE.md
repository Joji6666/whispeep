# 처리 파이프라인

`ProcessingService`가 오디오 하나를 받아 대화록으로 바꾸는 전 과정. 모든 수치는
`TranscriptMerger` / `AudioPreprocessor`의 실제 상수이며, 여기 적힌 값이 코드와 다르면
**코드가 아니라 이 문서를 고친다**.

---

## 0. 단계 요약

| # | 단계 | `ProcessingStage` | 진행률 | 실행 위치 |
| -: | :--- | :--- | ---: | :--- |
| 0 | 여유 공간 확인 | — (시작 전) | — | 메인 액터 |
| 1 | 16kHz 모노 변환 + RMS | `.preparing` | 0.04 → 0.16 | GCD global |
| 2 | 화자 분리 | `.diarizing` | 0.20 → 0.54 | GCD global (ANE/CPU) |
| 3 | 받아쓰기 | `.transcribing` | 0.62 고정 (경과 시간 표시) | WhisperKit 내부 |
| 4 | 병합·주석 | `.assembling` | 0.88 → 1.0 | 메인 액터 (순수 계산) |

진행률이 단계 사이에서 **점프**하는 것은 의도적이다. 모델 로드 구간에는
믿을 만한 진행 신호가 없어서, 0.54 → 0.62처럼 건너뛰고 UI는
`.transcribing`에서 **불확정(indeterminate) 바**로 전환한다.

받아쓰기 단계는 퍼센트를 올리지 않는다. WhisperKit이 청크마다 별도 태스크로
디코딩해서 `totalDecodingWindows`가 콜백 시점에 항상 0이고, 청크 루프 카운터는
청크마다 리셋된다. 그래서 이 단계만 **경과 시간**(`stageStartedAt` 기준)을
표시하고, 바는 불확정으로 둔다. 이유는
[TROUBLESHOOTING.md](TROUBLESHOOTING.md) "받아쓰기 단계에서 퍼센트가 62%에 붙어 있다".

무음 판정은 1단계에서 한 번 더 한다. 100ms RMS 배열의 **최댓값**이
`silenceRMSThreshold`(0.015)보다 작으면 파일 전체가 들리지 않는 소리라는 뜻이므로
`noSpeech`로 끝낸다. Whisper는 무음에 "Thank you." 같은 문장을 지어내고, 증분 로더가
마지막 30초 윈도우를 0으로 채우기 때문에 파일 길이보다 뒤의 타임스탬프까지 만들기
때문이다. 화자 분리·받아쓰기를 통째로 건너뛰는 부수 효과도 있다.

0단계(`ensureDiskSpace`)는 여유 공간이 1GB 미만이면 **아무것도 시작하지 않고**
`notEnoughSpace`로 끝낸다. Core ML이 specialize 결과를 디스크에 캐시하는데,
공간이 없으면 iOS가 프로세스를 SIGKILL로 정리해 에러조차 보이지 않기 때문이다
([TROUBLESHOOTING.md](TROUBLESHOOTING.md) "녹음 후 분석이 62%에서 멈추고 앱이 사라진다").

---

## 1. 전처리 — `AudioPreprocessor.prepare`

### 하는 일

1. `AVAudioFile`로 입력을 열고 소스 포맷을 읽는다.
2. 길이가 **90분**을 넘으면 `tooLong` 에러로 즉시 중단(메모리 보호).
3. `AVAudioConverter`로 **16kHz · 모노 · Float32**로 변환한다.
4. 같은 버퍼에서 곧바로 `[Float]` 샘플을 모으고, **16-bit PCM WAV**로 디스크에 쓴다.
5. 모은 샘플로 **100ms 프레임 RMS 배열**을 만든다.

```swift
static let targetSampleRate: Double = 16_000
static let rmsWindowSamples = 1_600        // 1600 / 16000 = 100ms
static let maxDuration: TimeInterval = 90 * 60
```

### 왜 한 번의 패스로 둘 다?

RMS를 따로 계산하려면 오디오를 두 번 읽어야 한다. 변환 루프에서 나오는
출력 버퍼를 그대로 재사용하면 I/O와 디코딩이 절반으로 줄어든다.
`PreprocessedAudio`는 그 결과 묶음이다.

```swift
struct PreprocessedAudio: Sendable {
    let wavURL: URL          // Whisper가 경로로 읽는다
    var samples: [Float]     // 화자 분리 후 해제
    let rmsFrameDuration: TimeInterval   // 0.1
    let rmsEnergies: [Float]
    let duration: TimeInterval
}
```

### WAV를 남기는 이유

WhisperKit은 `audioPath` 기반 API를 쓰고, `audioLoadingMode = .incremental`이면
파일을 스트리밍으로 읽는다. 메모리에 있는 배열을 넘기는 것보다
**디스크에 두고 경로만 주는 편이 피크 메모리가 낮다**.

### RMS 정의

```
RMS[i] = sqrt( (1/N) · Σ sample² )     N = 1600 (마지막 프레임은 더 짧을 수 있음)
```

값 범위는 대략 0…0.5. 말소리가 있는 구간은 보통 0.05 이상, 조용한 방은 0.003~0.01.

---

## 2. 화자 분리 — FluidAudio

### 설정

```swift
DiarizerConfig(
    clusteringThreshold: 0.65,   // FluidAudio 기본값 0.7 → 낮춤
    minSpeechDuration: 0.6,      // 0.6초 미만 발화는 무시
    minSilenceGap: 0.4           // 0.4초 이상 끊기면 별개 턴
)
```

`DiarizerManager`는 이 값을 그대로 쓰지 않는다. 내부적으로
**코사인 거리** 임계값으로 바꿔 쓴다.

```swift
// FluidAudio DiarizerManager.init
speakerThreshold = config.clusteringThreshold * 1.2   // 0.65 → 0.78
embeddingThreshold = config.clusteringThreshold * 0.8 // 0.65 → 0.52
```

`speakerThreshold`는 "기존 화자에게 붙일 최대 거리"다. 즉 **값이 클수록 잘 합쳐지고,
작을수록 잘 나뉜다**. FluidAudio 기본 0.7은 0.84가 되어 목소리가 비슷한 두 사람을
하나로 뭉개는 일이 잦았다. 0.65(→0.78)에서 실제 회의체 오디오가 안정적으로 갈라졌다.

> **`numClusters`는 이 경로에서 동작하지 않는다.**
> `DiarizerConfig.numClusters`는 FluidAudio의 **오프라인** 파이프라인
> (`OfflineDiarizerManager`)에서만 읽힌다. `performCompleteDiarization`은 값을
> 무시하고 위 임계값으로 증분 클러스터링만 한다(소스 확인:
> `Diarizer/Core/DiarizerTypes.swift`에 필드만 있고 참조 없음).
> 그래서 사용자가 지정한 화자 수는 **자체 재클러스터링**으로 강제한다(2.5절).

### 결과 변환

FluidAudio의 `TimedSpeakerSegment`를 `SpeakerTurn`으로 옮긴다.

| FluidAudio | Whispeep |
| :--- | :--- |
| `speakerId` | `speakerId` |
| `startTimeSeconds` (`Float`) | `startTime` (`TimeInterval`) |
| `endTimeSeconds` | `endTime` |
| `embedding` (`[Float]`, 비어 있을 수 있음) | `embedding: [Float]?` |

무음 파일이면 턴이 0개일 수 있다. 이때는 전체 구간을 덮는 단일 화자로 폴백해서
**대화록이 아예 안 뜨는 상황을 피한다**.

```swift
if turns.isEmpty {
    turns = [SpeakerTurn(speakerId: "SPEAKER_00", startTime: 0, endTime: prepared.duration, embedding: nil)]
}
```

### 즉시 해제

분리가 끝나면 `diarizer = nil`, `diarizerModels = nil`. 다음 단계의 Whisper가
630MB를 요구하기 때문이다.

---

## 2.5 화자 수 강제 — `SpeakerReclusterer`

설정에서 **화자 수**를 2~5로 지정하면, 분리 결과의 턴 임베딩을 다시 클러스터링해
정확히 그 수로 맞춘다. `numClusters`가 동작하지 않기 때문에 필요해진 단계다.

```
[SpeakerTurn(embedding)] ──L2 정규화──► 코사인 k-means (k = 지정값)
                                          │
                                          ▼
                             클러스터 → SPEAKER_00… (첫 등장 순서)
```

| 결정 | 이유 |
| :--- | :--- |
| **코사인** k-means | 임베딩이 단위 벡터라 내적 = 유사도. 유클리드보다 스케일 안정 |
| **farthest-first 초기화** | `random`이면 실행마다 화자 1/2가 뒤바뀌어 색 태그가 요동친다. 결정적 초기화 필수 |
| 최대 40회 반복, 변화 없으면 조기 종료 | 보통 5~10회에서 수렴 |
| 빈 클러스터 재배정 | 가장 안 맞는 점을 옮겨 `k`를 유지. 빈 클러스터를 두면 화자 수가 줄어든다 |
| 임베딩 없는 턴 | 시간상 가장 가까운 턴의 클러스터를 물려받는다 |
| 턴 수 < k | 재클러스터링하지 않고 원본 유지(나눌 근거가 없음) |

자동 모드(화자 수 = 자동)에서는 이 단계를 건너뛰고 FluidAudio 결과를 그대로 쓴다.

**언제 써야 하나**: 자동 모드가 두 사람을 한 명으로 합쳤을 때. 실제 회의처럼
참석자를 아는 녹음이면 처음부터 지정하는 편이 결과가 좋다.

---

## 3. 화자 ID 정규화 — `canonicalize`

FluidAudio의 클러스터 ID는 `"0"`, `"SPEAKER_03"` 등 실행마다 달라질 수 있는 값이다.
그대로 쓰면 색상 해시, 정렬, "화자 N" 이름이 흔들린다. 그래서 **첫 등장 순서**로
`SPEAKER_00`, `SPEAKER_01`…을 다시 부여한다.

```swift
for turn in turns.sorted(by: { $0.startTime < $1.startTime }) {
    let canonical = idMap[turn.speakerId] ?? String(format: "SPEAKER_%02d", idMap.count)
    ...
}
```

동시에 화자별 임베딩을 **평균**해서 `[speakerId: [Float]]`를 만든다.
이 평균 벡터가 목소리 지문 매칭과 이름 저장에 쓰인다.

---

## 4. 받아쓰기 — WhisperKit

### 디코딩 옵션

```swift
DecodingOptions(
    task: .transcribe,
    language: languageCode,            // nil이면 자동 감지
    temperature: 0,
    temperatureFallbackCount: 3,
    usePrefillPrompt: true,
    detectLanguage: languageCode == nil,
    skipSpecialTokens: true,
    withoutTimestamps: false,
    wordTimestamps: true,              // ← 화자 경계 절단의 전제
    concurrentWorkerCount: 1,
    chunkingStrategy: nil
)
```

> **주의**: `DecodingOptions`는 멤버와이즈 이니셜라이저라 **인자 순서가 곧 선언 순서**다.
> `temperature`는 `detectLanguage`보다 앞, `usePrefillPrompt`도 `detectLanguage`보다 앞이어야
> 컴파일된다. 순서를 바꾸면 "argument 'x' must precede argument 'y'" 에러가 난다.

### 언어 기본값이 `ko`인 이유

`detectLanguage: true`로 두면 짧은 한국어 클립을 영어로 전사하는 경우가 있었다.
그래서 앱 시작 시 기본값을 등록한다.

```swift
// WhispeepApp.init
UserDefaults.standard.register(defaults: ["whispeep.language": "ko"])
```

`languageCode`가 있으면 `detectLanguage: false` + `language: "ko"`로 고정,
사용자가 "자동"을 고르면 `language: nil` + `detectLanguage: true`.

### 단어 타임스탬프

`wordTimestamps: true`일 때 `segment.words`에 `(word, start, end)`가 채워진다.
이게 없으면 20초짜리 Whisper 세그먼트 전체를 한 화자에게 몰아줘야 한다.
있으면 **단어 중간점**이 어느 화자 턴에 속하는지로 정확히 자를 수 있다.

---

## 5. 병합 — `TranscriptMerger.merge`

이 단계가 Whispeep의 부가가치 대부분을 만든다. 순서가 중요하다.

### 5.1 화자 경계로 세그먼트 절단 — `splitBySpeaker`

```
Whisper 세그먼트:  "그래서 우리가 이번에 준비한 게 있는데"   [12.0 – 31.4]
Diarization 턴:    SPEAKER_00 [11.8–18.2]  SPEAKER_01 [18.4–31.0]

→ Piece 1: SPEAKER_00  "그래서 우리가 이번에"      [12.0 – 18.1]
→ Piece 2: SPEAKER_01  "준비한 게 있는데"          [18.5 – 31.0]
```

알고리즘:

1. 단어가 1개 이하거나 턴이 없으면 → **세그먼트 전체**를 최대 겹침 화자에게 배정(폴백).
2. 각 단어의 **중간점** `(start + end) / 2`이 속한 턴의 화자를 찾는다.
   턴 사이 공백에 있으면 **가장 가까운 턴**의 화자를 쓴다.
3. 같은 화자가 연속되면 텍스트를 이어 붙인다.
4. **1단어 스무딩**: 런이 3개 이상일 때, 가운데 런이 `0.45초 미만 && 단어 1개`이고
   앞뒤 화자가 같으면 가운데를 앞쪽으로 흡수시킨다. 화자 분리의 순간적 튐(blip) 보정.
5. 스무딩으로 같아진 이웃을 다시 합친다.

### 5.2 같은 화자 연속 발화 묶기

```swift
static let maxPauseGap: TimeInterval = 1.2
```

같은 화자이고 간격이 1.2초 이하면 한 말풍선으로 합친다. 1.2초보다 길면
말풍선을 나누고, 그 사이가 1.5초 이상이면 침묵 마커 후보가 된다.

### 5.3 침묵 마커 — 2단 검증

```swift
static let minSilenceThreshold: TimeInterval = 1.5   // 표시 최소 간격
static let longSilenceThreshold: TimeInterval = 4.0  // "긴 침묵"
static let silenceRMSThreshold: Float = 0.015        // 실제 무음 판정
```

```swift
guard gap >= 1.5 else { continue }                      // 1) 시간 조건
guard isQuiet(previousEnd, currentStart, rms) else { continue }  // 2) 에너지 조건
merged[index].silenceBefore = SilenceMarker(
    duration: gap, startTime: previousEnd, endTime: currentStart,
    isLongSilence: gap >= 4.0
)
```

`isQuiet`는 해당 구간의 RMS 프레임 **평균 ≤ 0.015**를 확인한다.
RMS 배열이 비어 있으면(이론상 없음) 시간 조건만으로 판정한다.

**왜 2단인가**: 회의 중 3초 멈춤은 침묵이지만, 카페에서 3초 동안 다른 테이블이
떠들면 침묵이 아니다. 시간만 보면 후자를 침묵으로 표시해 대화록이 거짓말을 한다.

### 5.4 말속도 — 모델 없이

```swift
static let fastPaceMultiplier: Double = 1.35

cps = countSyllables(text) / max(duration, 0.2)
wpm = countWords(text) / max(duration, 0.2) * 60
averageCPS = 평균(cps)
isFast = averageCPS > 0 && cps >= averageCPS * 1.35
```

`countSyllables`는 **공백·구두점·기호를 제외한 유니코드 스칼라 수**다.
한국어에서는 이것이 곧 음절 수에 가깝고, 영어에서는 글자 수에 가깝다.
언어별로 형태소 분석을 하지 않는 대신, **같은 녹음 안에서의 상대 비교**만 한다 —
"이 사람이 평소보다 35% 이상 빠르게 말했다"는 판단에는 절대값이 필요 없다.

`duration`의 하한을 0.2초로 둔 이유: 0.05초짜리 발화에서 CPS가 수십으로 폭발하는 것을 막는다.

### 5.5 화자별 레벨 → 재생 게인

```swift
levels[speakerId] = 평균(발화 구간 RMS 평균)
gain = clamp(level / max(levels), 0.78, 1.0)
```

가장 큰 목소리를 1.0으로 두고 나머지를 비율로 낮춘다. 하한 0.78은
"작은 목소리를 키우지 않는다"는 뜻이다 — 증폭하면 잡음도 같이 커지기 때문.
결과는 `TranscriptDocument.speakerLevels`에 저장되고 `PlaybackController`가 쓴다.

### 5.6 텍스트 정리 — `cleanText`

Whisper는 `(박수)`, `[음악]`, `♪` 같은 주석을 뱉는다. 괄호·기호를 걷어낸 뒤
**알파벳/숫자 또는 한글(0xAC00–0xD7A3)이 하나도 없으면 버린다**.
"…" 나 "—" 만 있는 발화가 말풍선으로 남는 것을 막는다.

### 5.7 최종 재번호 — `rekey`

병합 후 텍스트를 실제로 만든 화자만 남기고, 첫 등장 순서로 다시 `SPEAKER_00…`을
부여한다. 화자 분리가 3명을 찾았는데 한 명이 "네" 한 마디만 했다면,
그 화자가 사라져도 번호가 `화자 1, 화자 3`처럼 비지 않게 하기 위해서다.
임베딩과 레벨 딕셔너리도 같은 매핑으로 옮긴다.

---

## 6. 편집 연산 — `TranscriptEditor` / `TranscriptMerger`

| 연산 | 구현 | 특징 |
| :--- | :--- | :--- |
| 이름 변경 | `rename` | 발화 전체의 `speakerName` 교체 + 지문 등록 |
| 화자 병합 | `merge` | 두 ID → 하나로 매핑 후 `remap` |
| 순서 스왑 | `swap` | `{A: B, B: A}` 매핑 후 `remap` |
| 압축 | `compact` | 빈 발화 제거 + 재번호 |
| 내보내기 | `plainText` | `이름 [mm:ss] 텍스트` 줄바꿈 목록 |

`remap`은 ID를 바꾼 뒤 **다시 병합**한다. A와 B를 합치면 A 발화와 B 발화가
이웃이 되어 한 말풍선이 되어야 자연스럽기 때문이다. 병합 후에는
`maxPauseGap` 조건을 다시 적용하고, **말속도를 재계산**한다(텍스트가 길어졌으므로).
합쳐진 경계의 `silenceBefore`는 `nil`로 지운다 — 같은 사람이 말을 이은 것이라
그 사이에 침묵 마커가 남으면 이상하다.

타임스탬프는 절대 건드리지 않는다. 그래서 병합/스왑 후에도
재생 구간과 하이라이트가 그대로 맞는다.

---

## 7. 실패 처리

| 상황 | 결과 |
| :--- | :--- |
| 90분 초과 | `AudioPreprocessorError.tooLong` — "90분 이하로 나눠 주세요" |
| 샘플 0개 | `PipelineError.emptyAudio` — "오디오에서 소리를 찾지 못했습니다" |
| 모델 미준비 | `PipelineError.modelsMissing` |
| 이미 처리 중 | `PipelineError.busy` |
| 화자 0명 | 단일 화자 폴백(에러 아님) |
| Whisper 세그먼트 0개 | `utterances = []` — 화면은 "인식된 발화가 없습니다" |

실패한 `Recording`은 `status = .failed` + `errorText`로 저장된다.
`TranscriptView.task`는 `status == .processing`일 때만 파이프라인을 자동 실행하므로,
실패한 녹음을 다시 열어도 무한 재시도에 빠지지 않는다.
