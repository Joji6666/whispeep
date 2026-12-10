#!/bin/zsh
# 라이브 액티비티 디자인을 맥에서 PNG로 뽑는다. 폰에 설치하지 않아도 된다.
#
#   Scripts/render-activity.sh [출력디렉터리]
#
# 왜 되는가: RecordingActivityViews.swift는 ActivityKit을 import하지 않는다
# (WidgetKit 배선은 RecordingLiveActivityWidget.swift에만 있다). 그래서 순수
# SwiftUI 파일 세 개만 묶으면 맥에서 ImageRenderer로 그릴 수 있다.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
out="${1:-/tmp/activity}"
mkdir -p "$out"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

swiftc -O -o "$work/render" \
  "$root/Scripts/render-activity-main.swift" \
  "$root/Shared/ChickShapes.swift" \
  "$root/Shared/ChickGlyph.swift" \
  "$root/WhispeepWidget/RecordingActivityViews.swift"

"$work/render" "$out"
