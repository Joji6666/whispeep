# 검증

Whispeep은 "돌아간다"를 눈으로 확인한 것만 문서에 적는다. 이 문서는 **무엇을 어떻게
확인했고, 무엇이 아직 안 되는지**를 기록한다. 새 기능을 넣으면 여기 한 줄을 추가한다.

---

## 1. 환경

| 항목 | 값 |
| :--- | :--- |
| Xcode | 27.1 (Swift 6.4 툴체인) |
| 시뮬레이터 | iPhone 16 Pro, iOS 18.6 (`D8989AF3-2C89-453D-966A-97D21F8FFFEA`) |
| 앱 | `com.whispeep.app`, Debug |
| 모델 | `Models/` 스냅샷을 `Scripts/install-models.sh`로 주입 (643MB) |
| 오디오 입력 | macOS `say` TTS를 합성한 픽스처 (`Scripts/make-fixture.swift`) |

시뮬레이터는 ANE가 없어 CPU/GPU로 떨어진다. **실기기보다 느리다** — 여기 적힌 시간은
상한선으로 읽어야 한다.

---

## 2. 재현 방법

```bash
# 1) 모델을 앱 컨테이너에 넣는다
Scripts/install-models.sh

# 2) 2화자 픽스처 생성 (앞 턴 5초 침묵, 뒤 턴 2초 침묵)
Scripts/make-fixture.swift /tmp/verify-2spk.m4a \
  "Albert|@0|Today we have three items on the agenda. Let me start with last week's progress." \
  "Daniel|@5|Sure. We finished the payment module integration and about half of the tests are done." \
  "Albert|@2|Great. Then this week we can wrap up the remaining tests and prepare the release."

# 3) 앱 Documents에 넣고 데모 훅으로 실행
C=$(xcrun simctl get_app_container booted com.whispeep.app data)
cp /tmp/verify-2spk.m4a "$C/Documents/"
xcrun simctl launch booted com.whispeep.app \
  -whispeep.language en -whispeep.speakers 2 -demo-audio verify-2spk.m4a

# 4) 60~90초 뒤 화면 확인
xcrun simctl io booted screenshot /tmp/result.png
```

`-whispeep.language`, `-whispeep.speakers`는 `UserDefaults` 인자 도메인이라
설정 화면을 건드리지 않고도 값을 넣을 수 있다. `-demo-audio <파일>`은 DEBUG 전용 훅으로,
Documents의 오디오를 새 녹음으로 등록하고 바로 대화록 화면을 연다.

> **TTS 주의**: 이 Mac에서 `say -v Eddy` 같은 한국어 음성은 파일로 거의 출력되지 않는다
> (음성 데이터 미설치). 검증은 영어 음성(`Albert`, `Daniel`)으로 했다. 한국어 전사는
> 이전 세션에서 별도로 확인했다(3절).

---

## 3. 실행 기록

| 날짜 | 입력 | 화자 수 | 결과 |
| :--- | :--- | :--- | :--- |
| 2026-12-08 | 36초 한국어 1인 | 자동 | 전사 정확, 문장 분리 정상, `긴 침묵 4.8초` 표시 |
| 2026-12-08 | 44초 영어 3인 | 자동 | 클러스터 2개(3명 중 1명 누락), 화자 태그·경계 분할 정상, `긴 침묵 5.2초` |
| 2026-12-08 | 26.1초 영어 2인 (5초 침묵) | 자동 | **화자 1명** — 두 목소리가 합쳐짐 |
| 2026-12-08 | 26.1초 영어 2인 (5초 침묵) | **2 지정** | **화자 2명, 배정 정확** |
| 2026-12-09 | 1분 23초 영어 2인 (9턴) | 2 지정 | `prewarm: true`로도 전사·화자·침묵 마커 정상, 62% 대신 경과 시간 표시 |
| 2026-12-09 | 12초 디지털 무음 | — | `noSpeech` 실패 카드, 길이 0:12 유지 (수정 전에는 `Thank you.` + 0:29) |
| 2026-12-09 | 19.8초 기기 녹음(무음) | 자동 | **`ready`, 발화 0건** — 62% 종료는 해소. 빈 문서는 실패 카드로 대체 |
| 2026-12-09 | 녹음 중 무음 경고 | — | 빌드만 확인. 시뮬레이터에 탭 주입이 없어 화면 확인은 실기기에서 |

마지막 두 줄이 이번 세션의 핵심이다. 같은 오디오인데 자동 모드는 합치고,
화자 수를 지정하면 정확히 나뉜다. 그 원인과 수정은 5절.

---

## 4. 상세 — 26.1초 2화자 픽스처

**입력 구성**

| 턴 | 화자(TTS) | 시작 | 앞 침묵 |
| -: | :--- | ---: | ---: |
| 1 | Albert | 0.0s | 0s |
| 2 | Daniel | 12.0s | **5.0s** |
| 3 | Albert | 18.0s | 2.0s |

**출력 (화자 수 = 2)**

| 시각 | 화자 | 표시 | 텍스트 |
| ---: | :--- | :--- | :--- |
| 0:00 | 화자 1 | — | Today we have 3 items on the agenda. Let me start with last week's progress. |
| 0:12 | 화자 2 | 앞에 `긴 침묵 5.3초` | Sure, we finished the payment module integration and about half of the tests are done. |
| 0:18 | 화자 1 | 앞에 `짧은 침묵 2.0초` | Great. Then this week we can wrap up the remaining tests and prepare the release. |

확인된 것:

- **전사 정확도**: 세 문장 모두 원문과 일치. `three` → `3` 숫자 정규화만 발생.
- **화자 배정**: 턴 1·3이 화자 1, 턴 2가 화자 2 — 실제 발화자와 정확히 일치.
- **침묵 마커**: 삽입한 5.0초가 **5.3초**로 측정됐다. TTS 파일 앞뒤의 무음 패딩이
  더해진 값이라 정상. 4.0초 기준을 넘어 `긴 침묵`으로 분류됨.
- **짧은 침묵**: 2.0초는 1.5초 기준을 넘고 4.0초 미만이라 `짧은 침묵`으로 표시.
- **문장 병합**: 턴 3의 두 문장이 1.2초 이내로 이어져 한 말풍선에 들어감.
- **화자 스트립**: `화자 2명` + 칩 2개, 색이 서로 다름(해시 기반).

**소요 시간** (시뮬레이터, 콜드 스타트)

| 단계 | 관측 |
| :--- | :--- |
| 전처리 + 화자 분리 | 실행 후 25초 시점에 이미 `.transcribing` 62% 진입 |
| 받아쓰기 | 25초 → 70초 사이 완료 (Whisper 콜드 로드 포함) |
| 전체 | 26초 오디오 기준 **약 1분** |

**화면**: `Docs/screenshots/verify-2speakers.png` (2명),
`Docs/screenshots/verify-auto.png` (자동 모드에서 1명으로 합쳐진 모습)

---

## 5. 이번 검증에서 발견하고 고친 것

### 5.1 화자 수 설정이 동작하지 않았다

**증상**: 설정에서 화자 수를 2로 고정해도 결과가 `화자 1명`으로 나왔다.

**원인**: `DiarizerConfig.numClusters`는 FluidAudio의 **오프라인** 파이프라인에서만
읽힌다. 우리가 쓰는 `DiarizerManager.performCompleteDiarization`은 이 필드를
참조하지 않고, `clusteringThreshold`를 코사인 거리 임계값으로 바꿔 증분 클러스터링만 한다.

```swift
// FluidAudio DiarizerManager.init
speakerThreshold = config.clusteringThreshold * 1.2   // 0.65 → 0.78
```

거리 임계값 0.78은 꽤 관대해서, 음색이 다른 두 TTS 음성도 하나로 묶였다.

**수정**: `SpeakerReclusterer`를 추가해, 화자 수가 지정되면 턴 임베딩을
**코사인 k-means**로 다시 클러스터링하고 `SPEAKER_00…`을 재부여한다.
결정적 초기화(farthest-first)라 같은 입력은 항상 같은 결과가 나온다.

**결과**: 같은 오디오가 화자 2명으로 정확히 분리됐다(4절).

### 5.2 메모리: 화자 분리 후 샘플 배열 해제

`PreprocessedAudio.samples`는 16kHz float32라 1시간 오디오에서 230MB가 넘는다.
화자 분리가 끝난 직후 `prepared.samples = []`로 버리고 Whisper를 로드하도록 바꿨다.
Whisper는 WAV 경로로 읽으므로 영향이 없고, 두 모델 + 샘플이 동시에 존재하는
순간이 사라졌다. 빌드·실행 모두 정상 확인.

### 5.3 실기기 62% 종료 — 원인 확정 (저장 공간)

**증상**: 실기기(iPhone 17, iOS 26.6.2)에서 녹음 후 분석이 62%에서 멈추고 앱이
사라진다. 19.8초짜리 짧은 녹음에서도 동일. 시뮬레이터는 같은 오디오로 정상 완료.

**조사 순서와 결과**

| 확인 | 결과 |
| :--- | :--- |
| 기기 크래시 리포트(`systemCrashLogs`) | Whispeep `.ips` **없음** |
| `JetsamEvent` | 당일 **없음** → 메모리 초과 아님 |
| 콘솔 부착 실행(`devicectl … --console`) | `App terminated due to signal 9.` (SIGKILL) |
| 앱 재설치 | 실패 — `6890786 bytes available` (256GB 기기에 **6.9MB 여유**) |
| SwiftData 상태 | 녹음이 `processing`으로 남음 |

**결론**: 62%는 Whisper 모델 로드 지점이고, Core ML이 specialize 결과를 디스크에
캐시하는 단계다. 저장 공간이 없어 컴파일이 실패하면 iOS가 프로세스를 SIGKILL로
정리한다. 크래시 리포트도 젯샘 로그도 남지 않아 "앱이 저절로 꺼진" 것처럼 보인다.

**조치**: `ensureDiskSpace`(여유 1GB 미만이면 시작 전에 에러 카드), `prewarm: true`,
유휴 시 메모리 경고에 모델 해제. 받아쓰기 단계 퍼센트는 경과 시간으로 교체.

**한계**: 저장 공간을 확보한 뒤의 해소는 아직 확인하지 못했다. 기기 여유가 6.9MB라
새 빌드 설치 자체가 불가능했다.

---

## 6. 알려진 한계

| 한계 | 근거 / 대응 |
| :--- | :--- |
| 합성 TTS 음성은 자동 모드에서 잘 합쳐진다 | 같은 엔진으로 만든 음성은 임베딩이 가깝다. 화자 수를 지정하면 해결(4절) |
| 3인 오디오에서 1명이 누락될 수 있다 | 44초 3인 클립에서 클러스터 2개. 화자 수를 3으로 지정하는 편이 안전 |
| 겹침 발화 | 두 사람이 동시에 말하면 한 명으로 귀속(Whisper도 한 줄만 만든다) |
| 90분 상한 | `AudioPreprocessor.maxDuration`. 초과 시 명시적 에러 |
| 시뮬레이터 성능 | ANE 미지원이라 실기기보다 느리다. 위 시간은 상한선 |
| 한국어 TTS 미검증(이번 세션) | 이 Mac의 한국어 음성 데이터가 없어 영어로 대체. 한국어 전사는 3절 첫 줄에서 확인 |

---

## 7. 회귀 체크리스트

기능을 건드린 뒤 최소한 이 순서로 확인한다.

- [ ] `xcodebuild ... build` 성공 (경고 0 목표)
- [ ] 모델 준비 화면: 두 카드가 `준비됨`, 용량 표시(≈638MB / ≈15MB)
- [ ] `Scripts/install-models.sh` 후 앱 재실행 → 다운로드 없이 바로 사용 가능
- [ ] 2화자 픽스처 + 화자 수 2 → 화자 2명, 배정 정확
- [ ] 침묵 마커: 5초 구간이 `긴 침묵`, 2초 구간이 `짧은 침묵`
- [ ] 말풍선 탭 → 해당 시점으로 점프
- [ ] 화자 칩 필터 → 그 화자 구간만 이어서 재생
- [ ] 화자 이름 변경 → 말풍선 이름 갱신 + 목소리 지문 등록
- [ ] 화자 병합/스왑 → 인접 발화가 자연스럽게 합쳐지고 타임스탬프 유지
- [ ] 라이브러리 스와이프 삭제 → 목록과 오디오 파일 모두 제거
- [ ] 설정 → 모델 삭제 → 상태가 `필요`로 돌아가고 재다운로드 가능

---

## 8. 자동화하지 않은 것

| 항목 | 이유 |
| :--- | :--- |
| UI 단위 테스트 | 테스트 타깃이 없다. 현재는 스크린샷 + 실행 인자 훅으로 대체 |
| 파이프라인 단위 테스트 | `TranscriptMerger`는 순수 함수라 테스트하기 쉽다. 다음 작업 후보 1순위 |
| 실기기 측정 | ANE 유무에 따라 시간이 크게 달라진다. 기기 확보 후 별도 기록 필요 |
| 다국어 전사 | 한국어/영어만 확인. 나머지 6개 언어는 미검증 |
