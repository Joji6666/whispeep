#!/usr/bin/env bash
#
# Copies the checked-in model packs from Models/ into the Whispeep app
# container so the app is usable offline without hitting HuggingFace.
#
# Usage:
#   Scripts/install-models.sh                 # booted simulator, com.whispeep.app
#   Scripts/install-models.sh <device-udid>   # a specific simulator
#   BUNDLE_ID=com.example.app Scripts/install-models.sh
#
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUNDLE_ID="${BUNDLE_ID:-com.whispeep.app}"
DEVICE="${1:-booted}"

SRC_WHISPER="$REPO_ROOT/Models/whisper"
SRC_DIARIZER="$REPO_ROOT/Models/speaker-diarization"

fail() { printf '\033[31m✗ %s\033[0m\n' "$1" >&2; exit 1; }
info() { printf '\033[36m→ %s\033[0m\n' "$1"; }
ok()   { printf '\033[32m✓ %s\033[0m\n' "$1"; }

# ---------------------------------------------------------------- preflight
[ -d "$SRC_WHISPER" ]   || fail "Models/whisper 가 없습니다. 'git lfs pull' 을 먼저 실행하세요."
[ -d "$SRC_DIARIZER" ]  || fail "Models/speaker-diarization 이 없습니다. 'git lfs pull' 을 먼저 실행하세요."

# Git LFS pointers are ~130 byte text files — catch that instead of copying junk.
if [ -f "$SRC_WHISPER/models/argmaxinc/whisperkit-coreml/openai_whisper-large-v3-v20240930_turbo_632MB/AudioEncoder.mlmodelc/weights/weight.bin" ]; then
  WEIGHT="$SRC_WHISPER/models/argmaxinc/whisperkit-coreml/openai_whisper-large-v3-v20240930_turbo_632MB/AudioEncoder.mlmodelc/weights/weight.bin"
  if [ "$(wc -c < "$WEIGHT" | tr -d ' ')" -lt 1000000 ]; then
    fail "모델 가중치가 LFS 포인터입니다. 'git lfs pull' 을 실행하세요."
  fi
fi

command -v xcrun >/dev/null || fail "xcrun 이 없습니다. Xcode 커맨드라인 도구를 설치하세요."

# ---------------------------------------------------------------- container
info "앱 컨테이너 찾는 중 ($BUNDLE_ID, $DEVICE)"
CONTAINER="$(xcrun simctl get_app_container "$DEVICE" "$BUNDLE_ID" data 2>/dev/null || true)"
[ -n "$CONTAINER" ] || fail "컨테이너를 찾지 못했습니다. 시뮬레이터에서 Whispeep 을 한 번 실행한 뒤 다시 시도하세요."

DEST_ROOT="$CONTAINER/Library/Application Support/WhispeepModels"
DEST_WHISPER="$DEST_ROOT/whisper"
DEST_DIARIZER="$DEST_ROOT/diarizer"

info "대상: $DEST_ROOT"
mkdir -p "$DEST_WHISPER" "$DEST_DIARIZER"

# ---------------------------------------------------------------- copy
info "Whisper 번들 복사 (638MB)"
ditto "$SRC_WHISPER/" "$DEST_WHISPER/"

info "화자 분리 번들 복사 (13MB)"
ditto "$SRC_DIARIZER/" "$DEST_DIARIZER/"

# ---------------------------------------------------------------- verify
# Same rules ModelManager uses: coremldata.bin plus weights (or a .mil program).
check_bundle() {
  local bundle="$1"
  [ -f "$bundle/coremldata.bin" ] || return 1
  [ -f "$bundle/weights/weight.bin" ] || [ -f "$bundle/model.mil" ] || return 1
  return 0
}

WHISPER_DIR="$DEST_WHISPER/models/argmaxinc/whisperkit-coreml/openai_whisper-large-v3-v20240930_turbo_632MB"
for name in MelSpectrogram AudioEncoder TextDecoder; do
  check_bundle "$WHISPER_DIR/$name.mlmodelc" || fail "$name.mlmodelc 가 불완전합니다."
done
check_bundle "$DEST_DIARIZER/pyannote_segmentation.mlmodelc" || fail "pyannote_segmentation.mlmodelc 가 불완전합니다."
check_bundle "$DEST_DIARIZER/wespeaker_v2.mlmodelc"       || fail "wespeaker_v2.mlmodelc 가 불완전합니다."

SIZE="$(du -sh "$DEST_ROOT" | cut -f1)"
ok "모델 설치 완료 ($SIZE)"
printf '\n앱을 다시 실행하면 설정 → 온디바이스 모델이 "준비됨" 으로 표시됩니다.\n'
