# 디자인 시스템

Whispeep의 화면은 **종이 위에 받아쓴 노트**처럼 보이도록 만들었다. 색은 따뜻한
미색 계열로 통일하고, 채도 있는 색은 **한 가지 액센트(앰버)** 와 **화자 태그 6색**에만 쓴다.
그래서 대화록에서 색이 곧 정보가 된다.

모든 토큰은 `Whispeep/Core/AppTheme.swift` 한 파일에 있다.

---

## 1. 색 — `Ink`

| 토큰 | Light | Dark | 쓰임 |
| :--- | :--- | :--- | :--- |
| `paper` | `#FAF7F1` | `#111010` | 화면 배경 |
| `surface` | `#FFFDFA` | `#1B1917` | 카드, 말풍선 |
| `surfaceRaised` | `#FFFFFF` | `#232020` | 떠 있는 요소(플레이어 바) |
| `ink` | `#1E1B17` | `#F3EEE5` | 본문 텍스트 |
| `inkSecondary` | `#8C8378` | `#9C948A` | 보조 텍스트, 시간 |
| `inkTertiary` | `#B3AA9E` | `#6E665C` | 메타 라벨, 비활성 |
| `hairline` | `#E9E2D6` | `#2B2825` | 1px 테두리, 구분선 |
| `accent` | `#D9A03C` | `#EDB75A` | 주요 버튼, 재생 위치, 선택 상태 |
| `accentSoft` | `#F6E7C8` | `#3A2F1C` | 액센트 배경(배지, 강조 블록) |
| `beak` | `#E08148` | `#F09456` | 로고 부리, 경고성 강조 |
| `mint` | `#5E8C77` | `#7FB295` | 완료/성공 상태 |
| `danger` | `#B2543F` | `#D8775F` | 삭제, 실패 |

다크 모드는 **단순 반전이 아니라 별도 색상표**다. 미색 배경을 그대로 뒤집으면
탁한 회색이 되기 때문에, 어두운 쪽은 순수 검정 대신 살짝 따뜻한 `#111010`을 쓴다.

```swift
static let paper = Color(light: 0xFAF7F1, dark: 0x111010)
```

`Color(light:dark:)`는 `UIColor { traits in ... }`로 감싼 동적 색이라
시스템 다크 모드 전환에 자동으로 따라간다. 뷰 코드에는 분기가 없다.

---

## 2. 화자 색 — `SpeakerPalette`

화자 6명까지 서로 구분되도록 **저채도** 6색을 쓴다. 회의록에서 6명이 넘으면
색이 반복되지만, 이름 라벨이 함께 있으므로 문제되지 않는다.

| # | Light | Dark | 느낌 |
| -: | :--- | :--- | :--- |
| 0 | `#6F86A6` | `#8FA6C6` | 슬레이트 블루 |
| 1 | `#7A9A7E` | `#97B79B` | 세이지 |
| 2 | `#B47B63` | `#D0977E` | 테라코타 |
| 3 | `#96718F` | `#B48FAC` | 더스티 플럼 |
| 4 | `#5F938F` | `#7FB3AF` | 틸 |
| 5 | `#B39A5B` | `#CDB577` | 올리브 골드 |

색은 `speakerId` 문자열 해시(djb2)로 정해진다.

```swift
static func index(for speakerId: String) -> Int {
    var hash: UInt32 = 5381
    for scalar in speakerId.unicodeScalars { hash = (hash &* 33) &+ scalar.value }
    return Int(hash % UInt32(count))
}
```

**왜 해시인가**: `SPEAKER_00`은 앱을 껐다 켜도 같은 색이어야 한다. 배열 인덱스나
딕셔너리 순서에 의존하면 재실행마다 색이 바뀐다. 해시는 결정적이고 저장이 필요 없다.

부작용: `SPEAKER_00`과 `SPEAKER_01`이 우연히 같은 색이 될 수 있다.
6색 중 2개가 겹칠 확률은 1/6이고, 이름이 항상 함께 표시되므로 허용했다.

---

## 3. 타이포그래피 — `WType`

| 토큰 | 정의 | 쓰임 |
| :--- | :--- | :--- |
| `display(size)` | `.system(size:, weight: .semibold, design: .rounded)` | 화면 제목, 큰 숫자 |
| `numeral(size, weight:)` | rounded + `.monospacedDigit()` | 재생 시간, 발화 수 |
| `label(size, weight:)` | `.system(size:, weight:)` | 버튼, 칩 |
| `body` | 16pt regular | 발화 본문 |
| `bodyTight` | 15pt regular | 밀집 목록 |
| `caption` | 12pt | 보조 설명 |
| `mono` | 11pt monospaced | 타임스탬프 |

숫자는 반드시 `numeral`을 쓴다. 재생 시간이 0.1초마다 갱신될 때
비례폭 숫자는 자리 너비가 흔들려 텍스트가 떨린다. `monospacedDigit()`이 이를 막는다.

`.rounded` 디자인은 곡선이 많고 딱딱하지 않아 "종이 노트" 컨셉과 맞는다.
본문만 시스템 기본(비례폭)을 써서 읽기 편하게 뒀다.

### 메타 라벨

```swift
Text("화자").metaLabel()
```

10.5pt · semibold · 자간 0.8 · **대문자 변환** · `inkTertiary`.
값 위에 붙는 작은 라벨은 전부 이걸 쓴다. 자간을 벌리고 색을 죽여서
"정보의 제목"임을 크기가 아니라 밀도로 표현한다.

---

## 4. 표면 — `.card()`

```swift
func card(padding: CGFloat = 16, radius: CGFloat = 20) -> some View
```

`surface` 채우기 + `hairline` 1px 테두리 + 20pt 연속 곡선. 그림자는 쓰지 않는다.

**그림자를 안 쓰는 이유**: 미색 배경에서 그림자는 쉽게 지저분해진다.
대신 1px 테두리로 경계를 만들면 라이트/다크 모두에서 동일하게 읽힌다.
떠 있는 요소(플레이어 바)만 `surfaceRaised`로 한 단계 밝게 해서 분리한다.

---

## 5. 컴포넌트

`Whispeep/Views/Components/WhispeepComponents.swift`

| 컴포넌트 | 역할 |
| :--- | :--- |
| `ChickMark` | 로고. 알 모양 + 부리(`BeakShape`). 스플래시/빈 화면 |
| `WaveformView` | 녹음 중 실시간 파형 (44개 막대 롤링) |
| `MiniWaveform` | 라이브러리 행의 정적 미니 파형 |
| `SpeakerDot` | 화자 색 점 (8pt) |
| `SpeakerPill` | 화자 이름 칩. 색 배경 12% + 색 텍스트 |
| `PaceBadge` | "빠름" 배지. `accentSoft` 배경 |
| `SilenceRow` | 침묵 표시 줄. "긴 침묵 4.8초" / "침묵 1.9초" |
| `ThinProgressBar` | 2pt 진행 바. 다운로드/처리 진행률 |
| `PrimaryButtonStyle` | 액센트 채우기 버튼. 눌림 시 0.97 스케일 |
| `QuietButtonStyle` | 테두리만 있는 보조 버튼 |
| `EmptyLibraryView` | 녹음 0개일 때의 안내 |

### 침묵 줄의 시각 언어

```
     ┆  긴 침묵 4.8초
```

세로 점선 + 작은 회색 텍스트. 말풍선과 같은 무게를 주지 않으면서
"여기 시간이 비어 있다"는 사실만 전달한다. 4초 이상은 문구가 `긴 침묵`으로 바뀐다.

### 말속도 배지

평균의 1.35배 이상인 발화에만 `빠름` 배지가 붙는다. **모든 발화에 숫자를 붙이지 않는다** —
CPS 값은 사용자에게 의미가 없고, 이상치만 표시하는 편이 스캔하기 쉽다.

---

## 6. 화면별 구조

### 라이브러리 (`LibraryView`)

```
┌─────────────────────────────┐
│ Whispeep            ⚙︎      │  큰 제목 + 설정
│ 3개의 기록 · 12분 40초        │  요약
├─────────────────────────────┤
│ ▁▂▃▅▇ 녹음 제목              │  MiniWaveform + 제목
│ 오늘 14:02 · 4분 12초 · 화자 2 │  메타
├─────────────────────────────┤
│ ...                         │
├─────────────────────────────┤
│      ●  녹음 시작            │  하단 고정 recordBar
└─────────────────────────────┘
```

스와이프: 왼쪽으로 밀면 **공유**, 끝까지 밀면 **삭제**(확인 알림).

### 녹음 (`RecordView`)

- 상단: 큰 경과 시간(`numeral`)
- 중앙: `WaveformView` 44막대
- 하단: 일시정지 / 중지 2버튼
- 배경: `paper` 유지. 녹음 중에만 파형이 `accent`로 물든다.

### 대화록 (`TranscriptView`)

```
┌─────────────────────────────┐
│ ←  회의록            ⋯      │
│ 12:40 · 화자 3 · 한국어       │
├─────────────────────────────┤
│ ● 김민수 62%  ● 이서연 28% … │  화자 스트립(길게 눌러 이름 변경)
├─────────────────────────────┤
│  ┆ 긴 침묵 4.8초               │
│ ┌───────────────────────┐   │
│ │ 김민수  [빠름]  0:12    │   │
│ │ 오늘 안건은 크게 세 가지인데 │   │
│ └───────────────────────┘   │
├─────────────────────────────┤
│ ▶ ─────●────── 0:24 / 12:40 │  PlayerBar
└─────────────────────────────┘
```

- 말풍선 좌측에 화자 색 3pt 세로 띠 → 색 + 이름을 이중으로 인코딩
- 재생 중인 말풍선은 배경이 `accentSoft`로 바뀌고 자동 스크롤
- 말풍선 탭 → 해당 시점으로 점프 재생
- 화자 칩 길게 누르기 → 이름 변경 / 병합 / 순서 바꾸기

### 설정 (`SettingsView`)

`Form` 대신 카드 스택. 항목: 언어(자동+7개), 화자 수(자동/2~5), 온디바이스 모델
(상태·용량·다시 확인·삭제), 목소리 지문 사용 여부, 정보.

### 모델 준비 (`ModelSetupView`)

첫 실행에서만 뜨는 전면 화면. 두 모델의 상태를 각각 카드로 보여주고
진행률·용량·재시도를 제공한다. 준비가 끝나면 버튼 하나(`시작하기`)만 남는다.

---

## 7. 모션

| 상황 | 애니메이션 |
| :--- | :--- |
| 말풍선 하이라이트 | `.easeInOut(duration: 0.18)` 배경색 |
| 자동 스크롤 | `ScrollViewReader.scrollTo(anchor: .center)` |
| 버튼 눌림 | `scaleEffect(0.97)` + `opacity 0.9` |
| 파형 | `TimelineView(.animation)` 기반, 30fps |
| 진행률 | `ThinProgressBar`의 width 보간 |

전환 효과는 넣지 않았다. 화면 이동은 시스템 기본 push/pop을 쓰고,
"정보가 나타나는" 순간에만 짧은 페이드를 쓴다.

---

## 8. 접근성

- 모든 버튼에 `accessibilityLabel`(아이콘만 있는 경우 필수)
- 화자 색은 **단독 정보가 아니다** — 항상 이름 텍스트가 함께 있다(색각 이상 대응)
- 본문 16pt, 최소 터치 영역 44×44pt
- `Dynamic Type`: 고정 크기 폰트를 쓰므로 `.dynamicTypeSize(...Large)`까지만 허용
- 침묵/빠름 표시는 아이콘 + 텍스트 조합이라 색 없이도 읽힌다

---

## 9. 스크린샷

| 파일 | 화면 |
| :--- | :--- |
| `Docs/screenshots/library.png` | 라이브러리 (녹음 3개) |
| `Docs/screenshots/transcript.png` | 대화록 (침묵·말속도·화자 태그) |
| `Docs/screenshots/setup.png` | 모델 준비 |
| `Docs/screenshots/settings.png` | 설정 |

재촬영은 DEBUG 실행 인자로 각 화면을 직접 띄운다.

```bash
xcrun simctl launch booted com.whispeep.app -show-settings
xcrun simctl io booted screenshot Docs/screenshots/settings.png
```
