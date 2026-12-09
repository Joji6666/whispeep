# AGENT.md — 문서 운영 규칙

이 파일은 **Whispeep 저장소에서 일하는 사람(과 에이전트)이 문서를 어떻게 관리하는지**를
정의한다. 코드를 바꿨는데 문서가 낡아 있으면, 그 문서는 없느니만 못하다.
그래서 "무엇을 바꾸면 무엇을 고쳐야 하는가"를 여기에 못 박아 둔다.

> 코드가 기준이다. 문서와 코드가 다르면 **문서를 고친다.** 단, 아래 3절의
> "문서가 기준" 항목은 예외로, 문서를 먼저 고치고 코드를 맞춘다.

---

## 1. 읽는 순서

처음 이 저장소를 보는 사람(또는 에이전트)은 이 순서로 읽으면 된다.

| 순서 | 문서 | 왜 |
| -: | :--- | :--- |
| 1 | `README.md` | 무엇을 만드는지, 어떻게 실행하는지 |
| 2 | `Docs/ARCHITECTURE.md` | 계층·동시성·메모리 전략 |
| 3 | `Docs/PIPELINE.md` | 알고리즘의 실제 수치와 순서 |
| 4 | `Docs/DATA_MODEL.md` | 저장 구조와 마이그레이션 규칙 |
| 5 | `Docs/MODELS.md` | 모델 파일·LFS·무결성 검사 |
| 6 | `Docs/VERIFICATION.md` | 무엇이 검증됐고 무엇이 안 됐는지 |
| 7 | `Docs/TROUBLESHOOTING.md` | 빌드/런타임 함정 |
| 8 | `Docs/DESIGN_SYSTEM.md` | 색·타이포·컴포넌트 |

`Docs/reference/`는 **원본 기획 문서**다. 손대지 않는다(4절 참조).

---

## 2. 문서 지도

| 파일 | 다루는 것 | 갱신 트리거 |
| :--- | :--- | :--- |
| `README.md` | 제품 소개, 기능 표, 실행 방법, 구조 요약 | 기능 추가/삭제, 실행 절차 변경, 스크린샷 교체 |
| `Docs/ARCHITECTURE.md` | 계층, 파일 지도(줄 수), 동시성, 메모리, 설계 근거 | 파일 추가/삭제, 서비스 책임 변경, 메모리 전략 변경 |
| `Docs/PIPELINE.md` | 4단계 처리, 모든 임계값, 화자 재클러스터링 | 알고리즘·상수 변경 (가장 자주 갱신됨) |
| `Docs/DATA_MODEL.md` | SwiftData 모델, Codable 구조, 저장 경로, 마이그레이션 | `@Model`/`TranscriptDocument` 필드 변경 |
| `Docs/MODELS.md` | 모델 팩, 크기, 경로, LFS, 무결성, 교체 방법 | 모델 변형 변경, 크기 변경, LFS 패턴 변경 |
| `Docs/DESIGN_SYSTEM.md` | 팔레트, 타이포, 컴포넌트, 화면 구조, 모션 | 색/폰트 토큰 변경, 컴포넌트 추가, 레이아웃 개편 |
| `Docs/VERIFICATION.md` | 검증 환경, 재현 절차, 실행 기록, 한계 | 모든 기능 변경 후 (6절 체크리스트) |
| `Docs/TROUBLESHOOTING.md` | 실제로 부딪힌 문제와 해결 | 새 함정을 만났을 때 **즉시** |
| `AGENT.md` | 이 문서 | 문서 구조 자체가 바뀔 때 |
| `Docs/reference/*.md` | 원본 PRD/TDD/iOS 가이드 | 절대 수정 금지 (읽기 전용) |

---

## 3. 코드를 바꾸면 문서를 바꾼다

변경 종류별로 **반드시** 같이 고쳐야 하는 곳이다.

### 파이프라인 상수/알고리즘

`TranscriptMerger`의 임계값(1.5s / 4.0s / 0.015 / 1.35 / 1.2s), `splitBySpeaker`,
`cleanText`, `rekey` 로직을 건드리면:

- [ ] `Docs/PIPELINE.md` 해당 절의 **숫자와 예시**를 함께 수정
- [ ] `Docs/VERIFICATION.md` 7절 체크리스트를 실제로 다시 돌리고 3절 표에 한 줄 추가
- [ ] 화면에 보이는 문구가 바뀌면 `Docs/DESIGN_SYSTEM.md` 5절

### 모델 관련

`ModelManager.whisperVariant`, 다운로드 경로, 무결성 규칙을 건드리면:

- [ ] `Docs/MODELS.md` 1·2·4절 표와 경로
- [ ] `Models/` 스냅샷을 새 변형으로 교체했는지 확인 (아니면 6절 "교체하기" 절차)
- [ ] `.gitattributes`의 LFS 패턴이 새 파일 확장자를 덮는지 확인

### 데이터 모델

`Recording` 또는 `TranscriptDocument`에 필드를 더하면:

- [ ] `Docs/DATA_MODEL.md` 필드 표 + **마이그레이션 규칙**(5절) 준수 확인
- [ ] 새 필드는 `var` + 기본값 (기존 JSON 디코드 실패 방지)
- [ ] 목록에 쓰이는 값이면 `document` setter에서 비정규화도 갱신

### UI/디자인

색·폰트·간격 토큰이나 새 컴포넌트를 넣으면:

- [ ] `Docs/DESIGN_SYSTEM.md` 팔레트/타이포 표 또는 컴포넌트 표
- [ ] `Docs/screenshots/` 스크린샷 재촬영 (아래 명령)
- [ ] `README.md` 상단 스크린샷 3장이 여전히 대표성 있는지 확인

```bash
xcrun simctl launch booted com.whispeep.app -show-settings
xcrun simctl io booted screenshot Docs/screenshots/settings.png
```

### 파일 추가/삭제

- [ ] `Docs/ARCHITECTURE.md` 3절 파일 지도(줄 수 포함) 갱신
- [ ] 계층이 바뀌면 2절 다이어그램도

### 새 함정을 만났을 때

- [ ] `Docs/TROUBLESHOOTING.md`에 **증상 → 원인 → 조치** 형식으로 추가
- [ ] 재발 방지 코드가 있으면 해당 코드에 주석으로 이유를 남긴다
  (예: `DecodingOptions` 인자 순서, `-disable-sandbox`)

---

## 4. 문서가 기준인 항목

아래는 반대로 **문서를 먼저 고치고 코드를 맞춘다.**

| 항목 | 이유 |
| :--- | :--- |
| 화면에 보이는 한국어 문구 | UX 검토를 거친 문장이다. 코드가 아니라 문구가 기준 |
| 침묵/말속도 판정 기준 (1.5 / 4.0 / 1.35) | PRD에서 온 제품 요구사항 |
| 화자 색 개수(6)와 순서 | 디자인 확정 사항. 늘리려면 DESIGN_SYSTEM 먼저 |
| `Docs/reference/` 3개 문서 | 원본 기획안. 수정하지 않고, 변경은 새 문서에서 논의 |

---

## 5. 작성 규칙

**언어**

- 본문은 한국어. 코드·타입·경로·명령은 원문 그대로(영어).
- 코드 주석은 영어(기존 코드베이스와 일치), 문서는 한국어.

**구조**

- 모든 문서는 `# 제목` → `## 1. …` 번호 절로 시작한다. 번호가 있으면 인용이 쉽다.
- 표를 우선한다. 문단보다 표가 스캔하기 빠르다.
- 수치는 **단위를 붙인다**(`1.5초`, `0.015`, `638MB`). 단위 없는 숫자는 쓰지 않는다.
- 코드 인용은 실제 파일에서 복사한다. 기억으로 쓰지 않는다.

**금지**

- 확인하지 않은 성능 수치를 쓰지 않는다. 측정했으면 환경을 함께 적는다
  (예: "시뮬레이터, 콜드 스타트").
- "잘 동작한다" 같은 모호한 표현. 무엇을 어떻게 확인했는지 쓴다.
- 스크린샷을 코드로 대체하지 않는다. 레이아웃은 이미지가 유일한 근거다.

**링크**

- 문서 간 링크는 상대 경로(`PIPELINE.md`, `../README.md`).
- 코드 참조는 `Whispeep/Services/Pipeline/ProcessingService.swift` 처럼 루트 기준 경로.

---

## 6. 변경 전 체크리스트

커밋 직전에 이 순서로 확인한다.

1. `xcodebuild -project Whispeep.xcodeproj -scheme Whispeep -destination 'platform=iOS Simulator,id=<UDID>' build`
2. 3절의 해당 항목 문서 수정
3. `Docs/VERIFICATION.md` 7절 회귀 체크리스트 중 영향받는 항목 실행
4. 문서에 적힌 수치가 코드와 일치하는지 `grep`으로 확인

```bash
# 문서에 적힌 임계값이 코드와 맞는지
grep -n "static let" Whispeep/Services/Pipeline/TranscriptMerger.swift
grep -n "1.5\|4.0\|0.015\|1.35" Docs/PIPELINE.md
```

5. 커밋 메시지에 문서 변경을 포함했는지 확인. 코드만 바꾼 커밋에서 문서가
   어긋나면, 다음 사람이 잘못된 문서를 믿는다.

---

## 7. 커밋 규칙

- 한 커밋 = 한 의도. 코드 + 그에 딸린 문서를 함께 넣는다.
- 본문에 **왜** 바꿨는지 적는다. 무엇을 바꿨는지는 diff가 말해준다.
- 모델 파일을 바꾸면 LFS 객체가 함께 올라갔는지 확인한다.

```bash
git lfs status          # 커밋될 LFS 객체 확인
git push                # LFS 업로드는 push 시점에 일어난다
```

---

## 8. 문서 변경 기록

| 날짜 | 변경 |
| :--- | :--- |
| 2026-12-08 | 초기 문서 세트 작성: ARCHITECTURE, PIPELINE, DATA_MODEL, MODELS, DESIGN_SYSTEM, VERIFICATION, TROUBLESHOOTING, AGENT |
| 2026-12-08 | `Docs/reference/`에 원본 PRD/TDD/iOS 가이드 편입 |
| 2026-12-08 | 검증 중 발견: `numClusters` 무효 → `SpeakerReclusterer` 추가, PIPELINE 2.5절 신설 |
| 2026-12-09 | 실기기 62% 종료 원인 확정: 저장 공간 부족 → Core ML specialize 실패 → SIGKILL. `ensureDiskSpace`(1GB), `prewarm: true`, 받아쓰기 단계는 퍼센트 대신 경과 시간 (TROUBLESHOOTING 2건, ARCHITECTURE 5절, PIPELINE 0절, DESIGN_SYSTEM 5절, VERIFICATION 5.3) |

새 항목은 **맨 아래에** 추가한다(최신이 아래). 한 줄에 하나씩, 무엇이 바뀌었는지 구체적으로.

---

## 9. 에이전트에게

이 저장소에서 작업하는 AI 에이전트는 다음을 지킨다.

1. **코드를 고치기 전에** 3절 표에서 영향받는 문서를 확인한다.
2. 검증하지 않은 것을 "검증됨"으로 쓰지 않는다. 실행하지 못했으면 그렇게 적는다.
3. `Docs/reference/`는 읽기 전용이다. 원본 기획을 고치려 하지 않는다.
4. 수치를 인용할 때는 파일에서 다시 읽는다. 기억에 의존하지 않는다.
5. 새 함정을 만나면 `TROUBLESHOOTING.md`에 먼저 적고, 그 다음 코드를 고친다.
6. 빌드가 필요한 검증은 이 머신에서 `-disable-sandbox` 플래그가 이미 설정되어 있으므로
   그대로 `xcodebuild`를 실행하면 된다. 실패하면 `TROUBLESHOOTING.md` 빌드 절을 본다.
