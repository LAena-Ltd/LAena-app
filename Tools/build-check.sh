#!/bin/bash
# LAena 빌드 확인: Mac 호스트, iPad 앱(시뮬레이터·실기기)을 서명 없이 빌드해 봅니다.
# 빌드 결과물은 프로젝트 밖 임시 폴더에 둡니다 (외장 디스크에 ._ 파일이 생기지 않게).
set -u
cd "$(dirname "$0")/.."
DD="${TMPDIR:-/tmp}/laena-build-check"
status=0

build() {
  local scheme="$1" dest="$2"
  printf '%-12s %-32s ' "$scheme" "$dest"
  local out
  out=$(xcodebuild -project LAena.xcodeproj -scheme "$scheme" -configuration Debug \
    -destination "$dest" -derivedDataPath "$DD" CODE_SIGNING_ALLOWED=NO build 2>&1)
  if echo "$out" | grep -q "BUILD SUCCEEDED"; then
    echo "성공"
  else
    echo "실패"
    echo "$out" | grep -E "error:" | sort -u
    status=1
  fi
}

build "LAena Host" "platform=macOS"
build "LAena" "generic/platform=iOS Simulator"
build "LAena" "generic/platform=iOS"
exit $status
