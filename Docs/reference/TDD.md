# Whispeep 기술 설계서 (TDD)

## 1. 시스템 아키텍처 개요

Whispeep은 iPhone 15 이상 기기의 **Apple Neural Engine(ANE)**과 로컬 스토리지만을 사용하는 100% 온디바이스 파이프라인으로 구성됩니다.

```text
[오디오 입력 (.m4a / 임포트)]
       │
       ▼
[1. 오디오 전처리기: 16kHz Mono 16-bit PCM WAV 변환 & RMS 계산]
       │
       ├──────────────────────────────────────┐
       ▼                                      ▼
[2. FluidAudio 화자 분리]              [3. WhisperKit STT]
(pyannote community-1, ANE)           (whisper-large-v3-turbo, ANE)
 - 화자 세그먼트(start, end, id)         - 세그먼트/단어 타임스탬프
 - 화자 임베딩 벡터(Speaker Embedding)  - 99개 언어 지원
       │                                      │
       ▼                                      ▼
[4. 로컬 목소리 지문(Voiceprint) 매칭] ──► [5. 타임스탬프 병합 & 지표 산출]
(로컬 임베딩 저장소와 코사인 유사도)        - 화자 할당 & 연속 발화 병합
                                         - 침묵 구간 마킹
                                         - 말속도(음절/초, WPM) 산출
                                                │
                                                ▼
                                   [6. 미니멀 UI & 오디오 싱크 재생]
                                    - 화자 1-클릭 스왑/병합
                                    - 특정 화자 필터링 재생
```

## 2. 라이선스 및 기술 스택

| 구성 요소 | 채택 기술 / 모델 | 라이선스 | 역할 |
| :--- | :--- | :--- | :--- |
| **음성 인식(STT)** | `WhisperKit` + `whisper-large-v3-turbo` | MIT | 온디바이스 다국어 음성 인식 및 타임스탬프 추출 |
| **화자 분리** | `FluidAudio` + `pyannote/speaker-diarization-community-1` | Apache-2.0 / CC-BY-4.0 | 화자 구간 분리 및 화자 임베딩 추출 |
| **오디오 처리** | `AVFoundation` (`AVAudioEngine`, `AVAudioConverter`, `AVAudioPlayer`) | Apple SDK | 녹음, 16kHz Mono 변환, RMS 에너지 계산, 재생 제어 |
| **로컬 저장소** | `SwiftData` / `FileManager` (또는 Keychain/로컬 DB) | Apple SDK | 녹음 메타데이터, 대화록, 로컬 목소리 지문 벡터 저장 |

## 3. 핵심 기능별 기술 구현 설계

### 3.1 메모리 안정성을 위한 순차 실행 전략
iPhone 15 이상 기기라도 장시간 오디오 처리 시 피크 메모리 상승과 열 쓰로틀링을 방지하기 위해 화자 분리와 STT를 순차 실행하며, 오디오 전처리 과정에서 샘플별 RMS(Root Mean Square) 에너지 배열을 함께 추출해 침묵 구간 판별에 재사용합니다.

### 3.2 로컬 목소리 지문(Voiceprint) 매칭 로직
1. **임베딩 추출 및 정규화:** 화자 분리 결과로 얻어진 화자별 임베딩 벡터 $\mathbf{v}$를 $L_2$ 정규화하여 저장합니다.
2. **유사도 계산:** 새 녹음의 화자 임베딩 $\mathbf{q}$와 로컬 저장소에 등록된 프로필 임베딩 $\mathbf{p}_i$ 간의 코사인 유사도를 계산합니다.
   $$\text{similarity}(\mathbf{q}, \mathbf{p}_i) = \frac{\mathbf{q} \cdot \mathbf{p}_i}{\|\mathbf{q}\| \|\mathbf{p}_i\|}$$
3. **자동 이름 제안 및 업데이트:** 미리 설정한 임계값(예: `0.78` 이상)을 넘으면 해당 화자 이름을 추천 라벨로 제안합니다. 사용자가 이름을 확정하면 이동 평균(EMA) 방식으로 임베딩 벡터를 갱신해 동일 화자의 목소리 변화를 반영합니다.

### 3.3 화자 1-클릭 스왑/병합 및 특정 화자 골라 듣기
* **화자 병합/치환:** `DiarizedUtterance` 배열에서 대상 `speakerId`를 변경하거나 병합한 뒤, 연속된 동일 화자 블록을 다시 합쳐 타임스탬프 일관성을 유지합니다.
* **특정 화자 골라 듣기:** UI에서 선택된 `speakerId`에 해당하는 발화 구간(`startTime` ~ `endTime`) 리스트를 추출하고, 재생 시 해당 구간이 끝나면 다음 선택 화자의 시작 시점으로 `AVAudioPlayer.currentTime`을 점프시킵니다.

### 3.4 침묵·뜸 들이기 구간 탐지 알고리즘
* **세그먼트 간 공백 계산:** 정렬된 발화 목록에서 $\Delta t_{\text{gap}} = \text{next.startTime} - \text{current.endTime}$을 계산합니다.
* **무음 에너지 검증:** 해당 구간 오디오 프레임의 RMS 값이 무음 임계값 이하인지 확인하여 단순 잡음과 실제 침묵을 구분합니다.
* **기준 마킹:** 예를 들어 $\Delta t_{\text{gap}} \ge 1.5\text{초}$인 경우 "짧은 뜸", $\Delta t_{\text{gap}} \ge 4.0\text{초}$인 경우 "긴 침묵" 이벤트로 기록해 타임라인과 목록에 표시합니다.

### 3.5 말속도(WPM / 음절 속도) 변화 감지 알고리즘
* **발화 속도 계산:** 각 발화 구간에 대해 발화 시간 $\Delta t_{\text{speech}} = \max(\text{endTime} - \text{startTime}, 0.1)$을 구합니다.
  * 한국어 등 음절 기반 텍스트: 공백·구두점을 제외한 글자 수 $C$를 기준으로 초당 음절 수 $\text{CPS} = C / \Delta t_{\text{speech}}$ 산출
  * 공백 구분 단어 기반 텍스트: 단어 수 $W$를 기준으로 분당 단어 수 $\text{WPM} = (W / \Delta t_{\text{speech}}) \times 60$ 산출
* **빠른 구간 표시:** 해당 녹음 전체의 평균 속도 대비 일정 비율(예: 평균의 `1.35배` 이상)을 초과하는 발화 블록에 "빠른 발화" 플래그를 부여합니다.

## 4. 오디오 재생 시 가벼운 볼륨 보정
* 녹음 원본 파일은 훼손하지 않고, 재생 단계에서 화자별 평균 RMS 레벨을 비교해 목소리가 유독 작은 화자 구간에만 `AVAudioPlayer` 또는 오디오 노드 게인을 완만하게 적용합니다.
* 시끄러운 환경의 정밀 소스 분리 모델은 제외하여 배터리 소모, 발열, 화자 임베딩 왜곡을 방지합니다.