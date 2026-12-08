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

## 처리 파이프라인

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

### 화자가 1명만 나온다

**원인 1**: `clusteringThreshold`가 높아 코사인 거리 임계값이 관대해진 것.
`DiarizerManager`는 `threshold * 1.2`를 거리 기준으로 쓴다(0.65 → 0.78).

**조치 1**: 설정 → 화자 수를 실제 인원으로 지정한다. `SpeakerReclusterer`가
턴 임베딩을 코사인 k-means로 다시 나눈다.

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
| 테스트 타깃 없음 | `TranscriptMerger`, `SpeakerReclusterer`는 순수 함수라 테스트 대상 1순위 |
| 실기기 성능 미측정 | ANE 사용 시 시간이 크게 달라진다 |
| 한국어 TTS 검증 불가 | 이 머신에 한국어 음성 데이터 없음 |
| 3인 이상 자동 분리 정확도 | 3인 클립에서 1명 누락 사례. 화자 수 지정으로 우회 |
