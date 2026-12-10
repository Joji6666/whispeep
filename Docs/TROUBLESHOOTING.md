# 트러블슈팅

이 저장소에서 실제로 부딪힌 문제와 해결책만 모았다. 증상 → 원인 → 조치 순서로 읽으면 된다.

---

## 빌드

### `external macro implementation type 'SwiftMacros.StateMacro' could not be found`

```
error: external macro implementation type 'SwiftMacros.StateMacro' could not be found
       for macro 'State'
... swift-plugin-server produced malformed response
```

**원인**: Swift 매크로 플러그인은 별도 프로세스(`swift-plugin-server`)로 실행된다.
이 머신의 Xcode는 그 프로세스를 **샌드박스 안에서** 띄우려 하는데, 샌드박스 적용이
거부되어 플러그인이 죽는다. 그러면 `@State`, `@Model`, `@Attribute` 같은 매크로를
쓰는 모든 파일이 컴파일 실패한다 — SwiftUI 앱에서는 사실상 전부다.

**조치**: 플러그인 실행 샌드박스만 끈다.

```
OTHER_SWIFT_FLAGS = ("$(inherited)", "-Xfrontend", "-disable-sandbox")
```

`project.pbxproj`의 Debug/Release 양쪽 빌드 설정에 들어 있다.
검증: `@TaskLocal`만 쓰는 최소 파일을 같은 플래그로 컴파일해 통과를 확인했다.

> 이 플래그는 **빌드 도구**의 샌드박스를 끄는 것이지 앱의 런타임 샌드박스와 무관하다.
> 배포 빌드에는 영향이 없다.

### `PocketTtsSynthesizer.swift` 에서 매크로 오류

**원인**: FluidAudio를 통째로 의존하면 사용하지도 않는 TTS 모듈까지 컴파일된다.
그 모듈이 매크로를 쓰고, 위와 같은 이유로 실패한다.

**조치**: `Packages/FluidAudioCore` 얇은 래퍼 패키지를 두고 `Diarizer` trait만 켠다.

```swift
// Packages/FluidAudioCore/Package.swift
.product(name: "FluidAudio", package: "FluidAudio", condition: .when(traits: ["Diarizer"]))
```

```swift
// Sources/FluidAudioCore/Exports.swift
@_exported import FluidAudio
```

앱 코드는 `import FluidAudioCore`를 쓴다. TTS·ASR 등 나머지 모듈은 컴파일 대상에서 빠진다.

### `xcodegen` 설치가 막힌다

```
sandbox-exec: sandbox_apply: Operation not permitted
```

**조치**: 프로젝트 파일을 손으로 작성했다(`project.pbxproj`, objectVersion 77,
`PBXFileSystemSynchronizedRootGroup`). 폴더를 그대로 참조하므로 파일을 추가해도
pbxproj를 고칠 필요가 없다. 굳이 XcodeGen을 쓰려면 일반 터미널에서 설치하면 된다.

### `Destinations incompatible`

```
xcodebuild: error: Unable to find a destination matching the provided destination specifier
```

**원인**: 시뮬레이터 런타임과 프로젝트의 deployment target이 어긋나거나,
이름만으로 매칭할 때 여러 기기가 걸린다.

**조치**: UDID를 명시한다.

```bash
xcrun simctl list devices booted
xcodebuild -destination 'platform=iOS Simulator,id=D8989AF3-...' ...
```

---

## 모델

### Core ML: `Unable to load model` / `Error opening file`

**원인**: 다운로드가 중간에 끊기면 `.mlmodelc` 폴더는 남지만
`coremldata.bin`이나 `weights/weight.bin`이 없는 반쪽 번들이 된다.
게다가 HuggingFace 캐시는 "이미 받았다"고 판단해 재시도해도 고쳐지지 않는다.

**조치**: `ModelManager`가 번들 완성도를 검사하고, 불완전하면 루트를 지운 뒤 다시 받는다.

```swift
// 필수: coremldata.bin + (weights/weight.bin 또는 model.mil)
if locateWhisperModelFolder() == nil {
    try? FileManager.default.removeItem(at: whisperRoot)
}
```

수동으로 고치려면:

```bash
Scripts/install-models.sh          # 저장소 스냅샷으로 덮어쓰기
# 또는 앱에서: 설정 → 온디바이스 모델 → 삭제 → 다시 내려받기
```

### `Models/**/weight.bin` 이 130바이트다

Git LFS 포인터만 받은 상태다.

```bash
git lfs install
git lfs pull
```

`Scripts/install-models.sh`는 이 상황을 감지해 `git lfs pull`을 안내하고 중단한다.

### 모델이 있는데 "필요"로 표시된다

`Application Support/WhispeepModels/` 아래 구조가 `ModelManager`가 찾는 모양과 달라야 한다.
정확한 경로는 [MODELS.md](MODELS.md) 2절. 흔한 실수는 `whisper/` 를 한 단계 더 감싸는 것.

---

## 녹음

### 9분 회의가 38초로 저장됐다 (길이는 590초라고 나온다)

**증상**: 9분 넘게 녹음했는데 대화록이 몇 마디뿐이다. 목록에는 `9:50`으로 뜨는데
실제 오디오는 38초에서 발화 중간에 뚝 끊긴다. 화자 분리도 11턴/30.8초만 잡는다.

**확인** (실측 2026-12-10, iPhone 17):

```
$ afinfo recording.m4a
estimated duration: 38.032834 sec
audio bytes: 445530

$ sqlite3 default.store "select round(ZDURATION,1) from ZRECORDING"
590.0
```

491KB짜리 AAC 파일에 9분이 들어갈 수 없다. 파일은 진짜 38초고, DB에 적힌 590초가
거짓말이다.

**원인 1 (녹음이 왜 끊겼나)**: `UIBackgroundModes`에 `audio`가 **없었다.** 화면이
잠기면 iOS가 앱을 서스펜드하고 `AVAudioRecorder`는 쓰기를 멈춘다. 38초는 대략 화면
자동 잠금이 걸리는 시점이다. 프로젝트에는 `INFOPLIST_KEY_UIBackgroundModes = audio`
빌드 설정이 있었지만 **생성된 Info.plist에는 들어가지 않았다** — Xcode의 자동 생성 키
목록에 없는 항목이라 조용히 무시된다. 그래서 `Config/Info.plist`를 실제 파일로 만들고
`INFOPLIST_FILE`로 연결했다(자동 생성 키는 그대로 병합된다).

```bash
# 확인: 빌드된 앱에 실제로 들어갔는지
plutil -p build-device/Build/Products/Debug-iphoneos/Whispeep.app/Info.plist \
  | grep -A2 UIBackgroundModes
```

**원인 2 (길이가 왜 590초인가)**: `AudioRecorder.stop()`이 길이를 **벽시계**로 계산했다.

```swift
// 이전
let total = currentElapsed   // accumulated + Date() - segmentStartedAt
```

`AVAudioRecorder`는 오디오 세션이 끊기거나(전화·다른 앱의 마이크 점유), 인코더가
에러를 내면 **조용히 쓰기를 멈춘다**. 그런데 `segmentStartedAt`은 계속 흐르므로
`currentElapsed`는 590초까지 올라간다. 게다가 앱이 백그라운드로 서스펜드되면
`Date()` 차이는 그 시간까지 포함한다. 그 결과 "파일 38초 / 표시 590초"가 된다.

**조치**

1. 길이는 **파일에서 읽는다** — `AVAudioFile(forReading:).length / sampleRate`.
   벽시계는 파일을 못 읽을 때만 쓰는 폴백이다.
2. 세션 중단(`AVAudioSession.interruptionNotification`)과 인코더 에러
   (`audioRecorderEncodeErrorDidOccur`)를 관찰해서, 그 순간 **벽시계를 멈춘다**.
   멈추지 않으면 같은 거짓말이 다시 만들어진다. 중단 뒤 `.ended` + resume이 오면
   이어서 녹음한다.
3. 두 값이 1초 이상 어긋나면 로그에 남긴다 — `recorder: 길이 불일치 — 파일 38.0s,
   벽시계 590.0s (중단됨: 예)`.

**교훈 1**: 빌드 설정에 값을 넣었다고 plist에 들어간 것이 아니다. `INFOPLIST_KEY_*`는
Xcode가 아는 키에만 동작하고, 모르는 키는 경고도 없이 사라진다. 권한·백그라운드 모드처럼
동작을 바꾸는 키는 **빌드 결과물에서 직접 확인**해야 한다.

**교훈 2**: 녹음의 길이는 녹음기가 만든 **파일**이 답이다. 타이머는 UI용 표시일 뿐이고,
둘이 어긋나는 순간이 곧 "녹음이 죽었다"는 신호다. 어긋남을 감지하지 않으면
사용자는 9분을 녹음했다고 믿고 38초를 받는다.

## 처리 파이프라인

### 녹음 후 분석이 62%에서 멈추고 앱이 사라진다

**증상**: 녹음을 마치면 `받아쓰기 중` 62%까지 올라간 뒤, 에러 카드도 없이
앱이 **사라진다**. 다시 열어 같은 녹음을 열면 같은 지점에서 또 사라진다.
시뮬레이터에서는 재현되지 않는다. 녹음은 `processing` 상태로 남는다.

**원인**: 62%는 `ProcessingService`가 `.transcribing`으로 바꾸고 Whisper
모델(632MB)을 로드하는 지점이다. Core ML은 모델을 처음 로드할 때 기기 칩에 맞춰
specialize 하면서 **컴파일 결과를 디스크에 캐시**한다. 기기 저장 공간이 거의
없으면(실측: 256GB 중 **6.9MB 여유**) 이 컴파일이 실패하고, iOS가 프로세스를
**SIGKILL**로 정리한다.

SIGKILL이라 흔적이 남지 않는다 — 크래시 리포트도, `JetsamEvent`도 없다.
`xcrun devicectl device process launch --console`으로 붙여 보면 마지막 줄이
`App terminated due to signal 9.`다. 같은 지점에서 결정적으로 죽고, 시뮬레이터는
`ModelComputeOptions`가 모든 유닛을 `.cpuOnly`로 강제해 specialize 자체를 하지
않으므로 재현되지 않는다.

**조치 1 — 앱이 조용히 죽지 않게 한다** (`ensureDiskSpace`, 파이프라인 시작 시):

```swift
static let requiredFreeBytes: Int64 = 1_000_000_000
// volumeAvailableCapacity < 1GB → PipelineError.notEnoughSpace
```

이제 62%까지 갔다가 사라지는 대신, 시작 전에 "저장 공간이 부족합니다. … 6MB 남아
있습니다" 카드가 뜬다. 1GB는 specialize 캐시 + 16kHz WAV + 여유를 합한 값이다.
(처음엔 `forImportantUsage`로 판정했다가 같은 SIGKILL을 또 맞았다 — 바로 아래 항목.)

**조치 2 — 기기 저장 공간을 확보한다.** 근본 해결은 이쪽이다. 사진·동영상 정리
후 다시 시도한다. 앱 자체도 모델 643MB를 들고 있으므로, 설정 → 온디바이스 모델 →
삭제 후 재다운로드하면 캐시가 정리된다.

**함께 넣은 것**: `prewarm: true`(번들을 하나씩 로드·해제해 specialize 피크 메모리
절감), 유휴 시 메모리 경고에 모델 해제
(`AppEnvironment.releaseModelsOnMemoryPressure`). 디스크가 원인이었더라도 이 둘은
메모리 여유를 늘리는 방향이라 유지한다.

**확인**: 시뮬레이터(iPhone 16 Pro, iOS 18.6)에서 26초·1분 23초 2화자 픽스처 모두
`ready`(화자 2명, 침묵 마커 정상). 실기기(iPhone 17, iOS 26.6.2)에서는 저장 공간을
확보한 뒤 **같은 19.8초 녹음이 끝까지 실행돼 `ready`로 저장됐다**(SIGKILL 없음,
콘솔 `exit code 0`). 그 녹음은 발화가 0건이었고, 그 경우는 아래 무음 항목이 다룬다.

### `ensureDiskSpace`를 통과했는데도 5분 뒤 SIGKILL

**증상**: "저장 공간이 부족합니다" 카드가 뜨지 않았는데(즉 가드가 통과했는데),
분석을 시작한 지 5분쯤 뒤 `App terminated due to signal 9.`로 죽는다. 위 62% 항목과
증상은 같지만 **가드가 막지 못했다**는 점이 다르다.

**원인**: `volumeAvailableCapacityForImportantUsage`는 **iOS가 급하면 purge해서
만들어 줄 수 있는 공간까지 포함**한 낙관적 추정치다. Core ML의 specialize 캐시 쓰기는
"important usage"가 아니므로 그 공간을 실제로 받지 못한다. 2026-12-10 실기기에서
이 값이 1GB를 넘는다고 통과시킨 뒤, Whisper specialize가 426MB를 쓰다가 죽었다.
SIGKILL이라 크래시 리포트도 `JetsamEvent`도 남지 않는다 — 위 항목과 같은 이유다.

**조치**: 가드는 **`volumeAvailableCapacity`(진짜 여유)** 로 판정하고,
`forImportantUsage`는 진단 로그로만 남긴다. 두 값이 크게 벌어져 있으면 그 기기는
지금 실제로 쓸 수 있는 공간이 거의 없다는 뜻이다.

```swift
// ensureDiskSpace — 로그는 -whispeep.debug-timing 없이도 DEBUG에서 항상 찍힌다
// space: 가용 812MB (important 2431MB)
```

**교훈**: 저장 공간 가드는 "iOS가 만들어 줄 수 있는 공간"이 아니라 "지금 쓸 수 있는
공간"으로 걸어야 한다. 전자는 사용자에게 거짓말을 하고, 그 거짓말의 대가는 5분 뒤의
조용한 죽음이다.

### `--console`로 띄우면 앱이 죽는다 (실기기)

**증상**: `devicectl device process launch --console …`으로 붙여서 분석하면 45초~5분
사이에 `App terminated due to signal 9.`로 죽는다. 크래시 리포트도 `JetsamEvent`도
없다. 같은 빌드를 콘솔 없이 띄우면 176.6초짜리 분석을 **끝까지 완주**한다.

**측정** (iPhone 17, 2026-12-10):

| 실행 | 콘솔 | 여유 공간 | 메모리 여유 | 결과 |
| :--- | :--- | ---: | ---: | :--- |
| 09:57 | 붙임 | 1,417MB | ? | 45초에 SIGKILL |
| 11:20 | 붙임 | 1,417MB | ? | 45초에 SIGKILL |
| 13:21 | **안 붙임** | 14,652MB | 3,415MB | **완주 (176.6초)** |

**원인 후보**: 콘솔 실행은 디버그 세션을 열고, 그 세션이 기기 잠금 같은 이벤트에
끊기면 앱도 함께 정리된다. 다만 콘솔 실행 때마다 기기가 잠겨 있었어서 "잠금이
세션을 끊었다"와 "콘솔이 끊었다"를 분리하지 못했다.

**조치**: 실기기 검증은 **콘솔 없이** 하고, 로그는 파일로 받는다.

```bash
xcrun devicectl device process launch --terminate-existing \
  --device <UDID> com.whispeep.app -- -open-latest -reprocess -whispeep.debug-timing
# 로그는 Documents/whispeep-debug.log 로 남는다 (DebugLog, DEBUG 전용)
xcrun devicectl device copy from --domain-type appDataContainer \
  --domain-identifier com.whispeep.app --source "Documents/whispeep-debug.log" \
  --destination /tmp/dl.log
```

**교훈**: SIGKILL의 원인을 디스크·메모리로만 좁히면 안 된다. 이번엔 여유 공간
14.6GB, 메모리 3.4GB가 남은 상태에서도 죽었고, 바꾼 것은 관찰 방법 하나뿐이었다.

### 화면을 잠그면 분석이 멈춘다

**증상**: 녹음을 마치고 분석이 시작되면, 폰을 잠그거나 다른 앱으로 넘어가는 순간
진행이 멈춘다. 다시 열면 이어서 돌지만, 그 사이에 iOS가 앱을 정리하면 녹음이
`processing` 상태로 영원히 남는다. 콜드 스타트(모델 로드 172초)에서는 거의 항상
이 구간에 걸린다.

**원인**: `UIBackgroundModes: audio`는 "오디오를 재생·녹음하는 **동안**"만 프로세스를
살려둔다. 녹음이 끝나면 `AudioRecorder.reset()`이 `setActive(false)`로 세션을 반납하고,
그 순간부터 앱은 서스펜드 대상이 된다. 분석은 정확히 그 다음에 시작한다.

**조치**: `BackgroundKeepAlive`가 분석이 도는 동안만 무음을 재생해 세션을 유지한다
(`AVAudioSourceNode`가 0으로 채운 버퍼를 계속 흘려보낸다). `.mixWithOthers`라서
사용자가 음악을 듣고 있어도 끊기지 않는다. `ProcessingService.process`가 시작할 때
`begin`, `defer`에서 `end`를 부른다. 보조로 `beginBackgroundTask`도 함께 건다 —
세션이 어떤 이유로 안 열려도 30초는 벌 수 있다.

**검증** (iPhone 17, 2026-12-10). 하트비트를 2초마다 로그에 찍고, 앱을 백그라운드로
보낸 뒤(설정 앱을 앞으로 올림) 로그에 구멍이 생기는지 봤다.

| 실행 | 백그라운드 진입 | 모델 로드 | 끝 | 결과 |
| :--- | :--- | ---: | :--- | :--- |
| 14:01 | 14:01:45 | 14:01:32 시작 | 14:06:04 로그 끊김 | **죽음** (271초, 리포트 없음) |
| 14:08 | 14:08:54 | 222초 | 14:12:53 | **완주** — 10발화, 하트비트 40줄 무구멍 |

두 번째 실행은 전 구간이 백그라운드였다(포그라운드 구간 5초). `backgroundTimeRemaining`은
내내 `무제한`으로 찍혔다 — iOS가 30초 예산을 적용하지 않는다는 뜻이고, 배경 모드가
실제로 먹었다는 증거다. 244초짜리 분석이 잠금 상태에서 끝까지 돌았다.

**남은 문제**: 첫 실행이 271초에 죽은 원인은 확정하지 못했다. 같은 조건의 두 번째
실행은 완주했으므로 상시 재현은 아니다. 크래시 리포트도 `JetsamEvent`도 없어서,
백그라운드 메모리 한도(포그라운드보다 낮다)에 걸렸을 가능성을 의심하고 있다.
재현되면 `beginBackgroundTask` 만료 로그와 `os_proc_available_memory()`를 함께 본다.

**한계(문서화해 둘 것)**: Apple은 배경 오디오를 "실제로 들리는 오디오"에 쓰라고
안내한다. 이 앱은 배경에서 녹음·재생을 실제로 하므로 설명할 여지는 있지만 무음
재생은 회색지대다. `UserDefaults`의 `whispeep.backgroundAnalysis`를 `false`로 두면
이 기능만 꺼진다(분석은 포그라운드에서만 진행되고, 잠그면 서스펜드된다).

### 마지막 발화가 파일 길이를 넘어간다

**증상**: 38.03초짜리 파일의 대화록에 `37.16–50.88`짜리 발화가 나온다. 그 뒤
텍스트는 실제로 없던 소리다(`-뭔가 좀. -네.` 같은 조각).

**원인**: WhisperKit의 증분 로더(`audioLoadingMode: .incremental`)는 마지막 30초
윈도우를 **0으로 채워** 넘긴다. Whisper는 그 무음 위에서도 문장을 지어낸다.

**조치**: `TranscriptMerger.merge`에 `audioDuration`을 넘기고, 시작이 파일 끝을
넘는 발화는 버리고 끝나는 시각은 파일 길이로 자른다. 존재하지 않는 구간의 텍스트는
화면에 올리지 않는다.

### 첫 분석만 4분 넘게 걸린다 (그 뒤로는 7초)

**증상**: 앱을 새로 설치·업데이트한 뒤 처음 분석하면 12초짜리 녹음에도 4~5분이 걸린다.
그 다음부터는 같은 녹음이 몇 초 만에 끝난다.

**원인**: Whisper 632MB 모델을 기기용으로 컴파일(Core ML specialize)하는 비용이다.
추론이 아니다. 실측(아이폰 17, iOS 26.6.2), 단위 초:

| 오디오 | 구분 | 전처리 | 화자 분리 | **모델 로드** | 디코딩 | 합계 |
| :--- | :--- | ---: | ---: | ---: | ---: | ---: |
| 12.2초 | 콜드 | — | 20.4 | (받아쓰기 257.3에 포함) | — | 277.9 |
| 12.2초 | 웜 | — | 3.2 | — | — | 7.4 |
| **38.0초** | 콜드 | 0.2 | 1.4 | **172** | 3.1 | **178.5** |
| **38.0초** | 웜 | 0.2 | 0.5 | **3.3** | 7.6 | **11.6** |

마지막 두 줄이 핵심이다. **모델 로드 172초 → 3.3초.** 같은 파일, 같은 빌드, 재설치 없이
연속 실행한 결과다. 콜드/웜 차이는 전부 컴파일 한 번이고, 38초 오디오의 화자 분리는
0.5~1.4초로 애초에 병목이 아니다.

> **재설치하면 다시 콜드다.** 위 "웜"은 앱을 지우지 않고 연속 실행한 경우다. 빌드를
> 다시 설치할 때마다 컴파일이 새로 일어난다(캐시 키가 모델 해시라 설치마다 새 항목이
> 생긴다 — MODELS 6.5절). 개발 중에는 재설치 1회 = 3분으로 계산해야 한다.

**조치(현재)**: 웜 상태를 유지한다 — `ProcessingService`가 Whisper를 붙잡고 있으므로
앱이 살아 있는 동안은 두 번째 분석부터 빠르다.

**남은 문제**: 첫 1회 비용이 여전히 사용자 대기 시간에 붙는다. 화면에도 `받아쓰기 중`으로만
표시돼 4분을 버티게 만든다. 모델 준비(`준비됨`) 직후나 앱 유휴 시점에 미리 컴파일해 두는
것이 맞는 방향이고, 아직 구현하지 않았다. 단 이 컴파일에는 1GB 안팎의 여유 공간이 필요하다
(아래 "저장 공간" 항목과 같은 뿌리).

### 분석 도중 앱을 강제 종료한 뒤로 계속 크래시한다

**증상**: 화자 분리가 끝나고 Whisper 모델을 로드하는 시점에 앱이 사라진다. 콘솔에
아래 두 줄이 남는다. `default.store`를 지우고 다시 실행해도 같은 지점에서 재현된다.

```
Whispeep(...) malloc: Incorrect checksum for freed object 0x1070c0200: probably modified after being freed.
Whispeep(...) malloc: *** set a breakpoint in malloc_error_break to debug
```

**원인(추정)**: Core ML은 specialize 결과를 앱 컨테이너 캐시에 남긴다. 모델 로드·컴파일
도중 프로세스가 죽으면 그 캐시가 반쯤 쓰인 상태로 남고, 다음 실행에서 손상된 버퍼를
읽는다. 관측은 이랬다 — 분석 중 `simctl terminate`로 앱을 죽인 뒤로 **2회 연속 재현**,
`xcrun simctl uninstall`로 컨테이너를 통째로 지우고 재설치하니 **같은 빌드가 정상 동작**.
근본 원인은 확정하지 못했다(캐시 경로를 특정하지 못함). 두 번의 재현에서
`Corrupt value: 0x7a00420014008400` 이 **동일**했다 — 무작위 힙 오염이 아니라 같은
버퍼를 같은 값으로 덮어쓴다는 뜻이라, 캐시 파일 쪽 문제로 보는 근거가 된다.

**조치**: 분석 중에는 앱을 강제 종료하지 않는다. 이미 걸렸으면 앱을 지우고 다시 설치한다.

```bash
xcrun simctl uninstall booted com.whispeep.app
xcrun simctl install booted build/Build/Products/Debug-iphonesimulator/Whispeep.app
Scripts/install-models.sh
```

### 받아쓰기 단계에서 퍼센트가 62%에 붙어 있는다

**증상**: 앱은 살아 있는데 진행률이 62%에서 전혀 움직이지 않아 멈춘 것처럼 보인다.

**원인**: WhisperKit은 WAV를 VAD 경계로 잘라 청크마다 **별도 태스크**로 디코딩한다.
`timings.totalDecodingWindows`는 청크가 끝난 뒤에야 증가하고, 콜백이 불릴 때는
항상 0이다. 청크 루프 카운터는 청크마다 0으로 리셋된다. 즉 이 단계에는 믿을 만한
진행 신호가 없다.

**조치**: 퍼센트 대신 **경과 시간**을 보여준다(`ProcessingCard`의 `TimelineView`,
`ProcessingService.stageStartedAt`). 진행 바는 불확정(indeterminate)으로 둔다.
숫자를 지어내지 않는다.

### 무음 녹음이 "Thank you."로 나온다

**증상**: 아무 말도 하지 않고 녹음했는데 대화록에 `Thank you.` 같은 문장이 뜬다.
파일이 12초인데 발화 시각이 0:26으로 표시되고, 녹음 길이까지 0:29로 늘어난다.

**원인**: Whisper는 무음 입력에서 문장을 **지어낸다**(hallucination). 게다가
`AudioLoadingMode.incremental`은 마지막 윈도우를 0으로 채워 30초를 만들기 때문에,
모델이 파일 끝 너머 구간에서도 문장을 만들 수 있다. 예전 코드는 이걸 그대로 저장해
`ready`로 표시했고, 사용자는 빈 화면이나 엉뚱한 문장을 보게 됐다.

**조치**: 두 겹으로 막는다.

1. 전처리 직후 RMS 최댓값이 `silenceRMSThreshold`(0.015) 미만이면 `noSpeech`로 중단.
   화자 분리·받아쓰기를 아예 돌리지 않는다.
2. 병합 결과가 비어 있어도 `noSpeech`(`guard !utterances.isEmpty`).

길이는 파일에서 읽은 값을 신뢰한다(`TranscriptView.runPipeline`). 프로브가 실패해
0일 때만 마지막 발화 시각으로 대체한다.

**확인**: 12초 디지털 무음 → `failed` + "말소리를 찾지 못했습니다" 카드, 길이 0:12
유지. 26초 2화자 픽스처는 그대로 `ready`(화자 2명).

### 진행률이 "필요"에서 멈춘다

**원인**: 뷰가 `AppEnvironment`를 통해서만 서비스를 받으면, `@Published` 변경이
뷰까지 전파되지 않는다.

**조치**: `ModelManager`/`ProcessingService`/`VoiceprintStore`를 `@EnvironmentObject`로
직접 주입한다.

```swift
// WhispeepApp
.whispeepEnvironment(env)   // 세 서비스를 environmentObject로 등록
```

### 받아쓰기가 영어로 나온다

**원인**: `detectLanguage: true`로 두면 짧은 한국어 클립을 영어로 판정하는 경우가 있다.

**조치**: 기본 언어를 `ko`로 등록하고, 지정된 언어가 있으면 감지를 끈다.

```swift
UserDefaults.standard.register(defaults: ["whispeep.language": "ko"])
// DecodingOptions(detectLanguage: languageCode == nil)
```

### `DecodingOptions` 인자 순서 에러

```
error: argument 'temperature' must precede argument 'detectLanguage'
```

**원인**: 멤버와이즈 이니셜라이저라 **선언 순서**가 곧 인자 순서다.

**조치**: `task → language → temperature → temperatureFallbackCount →
usePrefillPrompt → detectLanguage → skipSpecialTokens → withoutTimestamps →
wordTimestamps → concurrentWorkerCount → chunkingStrategy` 순서를 지킨다.

### 같은 사람이 화자 2, 화자 3으로 갈라진다

**원인**: `DiarizerManager`의 클러스터링은 **더하기만 한다**. 새 턴이 기존 화자와의
거리 임계값(0.65 → 0.78)을 넘으면 새 화자를 만들고, 그 뒤에 다시 합치는 단계가 없다.
잡음이 섞인 짧은 턴 하나가 임베딩을 살짝 밀어내면 유령 화자가 영구히 남는다.
임계값을 올리면 반대로 두 사람이 하나로 뭉개진다 — 임계값 하나로 두 문제를 동시에
잡을 수 없다.

**조치**: `SpeakerRefiner`가 분리 직후 전역으로 정리한다. 중심 유사도 0.80 이상인
클러스터를 합치고, 1턴 또는 2.5초 미만의 약한 클러스터를 0.72 이상이면 가장 가까운
화자에 흡수한다([PIPELINE.md 2.5절](PIPELINE.md)). 그래도 남는 중복은 대화록에서
화자를 길게 눌러 병합한다.

### 화자가 1명만 나온다

**원인 1**: `clusteringThreshold`가 높아 코사인 거리 임계값이 관대해진 것.
`DiarizerManager`는 `threshold * 1.2`를 거리 기준으로 쓴다(0.65 → 0.78).

**조치 1**: 설정 → 화자 수를 실제 인원으로 지정한다. `SpeakerRefiner`가 정리된
클러스터를 병합·분할해 그 수에 맞춘다.

**원인 2**: 합성 TTS 음성. 같은 엔진으로 만든 목소리는 임베딩이 가까워 잘 합쳐진다.

**조치 2**: 실제 마이크 녹음으로 검증한다. TTS로 화자 분리를 판정하지 않는다.

### 한 세그먼트가 통째로 한 화자에게 간다

**원인**: `wordTimestamps`가 꺼져 있으면 화자 경계를 알 수 없다.

**조치**: `DecodingOptions(wordTimestamps: true)` + `TranscriptMerger.splitBySpeaker`.
단어가 1개 이하인 세그먼트는 자를 수 없으므로 최대 겹침 화자에게 배정하는 폴백을 탄다.

### 실패한 녹음이 열 때마다 다시 처리된다

**원인**: `.task`에서 상태를 확인하지 않고 무조건 파이프라인을 돌린 것.

**조치**: `status == .processing`일 때만 자동 실행. `.failed`는 `errorText`만 보여준다.

### 90분 넘는 파일이 실패한다

의도된 동작이다. `AudioPreprocessor.maxDuration = 90분`. 16kHz float32 샘플이
1시간에 230MB를 넘어 저사양 기기에서 jetsam 위험이 있다. 나눠서 넣도록 안내한다.

---

## 재생

### 화자 필터에서 소리가 중간에 끊긴다

정상 동작이다. 필터가 켜지면 다른 화자 구간을 **건너뛰며** 재생한다
(`PlaybackController.tick`이 `rangeIndex`를 넘긴다). 필터를 끄면 연속 재생된다.

### 볼륨이 갑자기 작아진다

`applyGain`이 화자별 레벨 비율로 게인을 0.78~1.0 사이에서 조정한다.
가장 큰 목소리를 1.0으로 두고 나머지를 낮추는 방식이라, 작은 목소리는 1.0 그대로다.
증폭하지 않는 이유는 잡음까지 커지기 때문.

---

## 도구 / 환경

### UI를 자동으로 조작할 수 없다 (AppleScript, `simctl` 탭)

시뮬레이터에는 탭 주입 API가 없다. 이 프로젝트는 **DEBUG 실행 인자 훅**으로 대체한다.

| 인자 | 동작 |
| :--- | :--- |
| `-show-settings` | 설정 시트 열기 |
| `-show-recorder` | 녹음 화면 열기 |
| `-show-setup` | 모델 준비 화면 열기 |
| `-demo-audio <파일>` | Documents의 오디오를 녹음으로 등록하고 대화록 열기 |
| `-autodownload-models` | 모델 자동 다운로드 시작 |

`UserDefaults` 인자 도메인도 그대로 쓸 수 있다:
`-whispeep.language en -whispeep.speakers 2`

### `say`로 한국어 파일을 만들면 거의 무음이 된다

**증상**: `say -v Eddy -o out.aiff "안녕하세요"` → 0.1초짜리 파일.

**원인**: 해당 음성의 데이터가 설치되어 있지 않다. 목록에는 보이지만 합성이 안 된다.

**조치**: 시스템 설정 → 손쉬운 사용 → 콘텐츠 말하기 → 시스템 음성 → 음성 관리에서
한국어 음성을 내려받거나, 검증에는 영어 음성을 쓴다(`Scripts/make-fixture.swift`).

### `git add -A` 가 엉뚱한 파일을 스테이징한다

**원인**: 홈 디렉터리(`/Users/jin`) 자체가 git 저장소인 환경에서는 상위 저장소가
하위 파일까지 삼킨다.

**조치**: 항상 저장소 루트에서 실행하고, `git rev-parse --show-toplevel`로
현재 저장소 경로를 먼저 확인한다.

```bash
cd /Users/jin/whispeep && git rev-parse --show-toplevel
```

### LFS 업로드가 오래 걸린다

652MB(객체 25개)라 첫 푸시는 회선에 따라 수 분 걸린다. 진행률은 `git push`가
`Uploading LFS objects`로 표시한다. 중간에 끊겨도 다시 `git push`하면
이미 올라간 객체는 건너뛴다.

---

## 여전히 열린 문제

| 문제 | 상태 |
| :--- | :--- |
| 테스트 타깃 없음 | `TranscriptMerger`, `SpeakerRefiner`는 순수 함수라 테스트 대상 1순위. `SpeakerRefiner`는 저장소 밖 임시 하네스로만 검증했다([VERIFICATION.md 3.1절](VERIFICATION.md)) |
| 실기기 성능 미측정 | ANE 사용 시 시간이 크게 달라진다 |
| 한국어 TTS 검증 불가 | 이 머신에 한국어 음성 데이터 없음 |
| 3인 이상 자동 분리 정확도 | 3인 클립에서 1명 누락 사례. 화자 수 지정으로 우회 |
