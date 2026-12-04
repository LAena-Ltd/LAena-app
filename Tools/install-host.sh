#!/bin/bash
# LAena Host를 서명해서 빌드하고 /Applications에 설치한 뒤 실행합니다.
# 같은 인증서로 서명하므로 화면 기록·손쉬운 사용 권한이 다시 설치해도 유지됩니다.
set -euo pipefail
cd "$(dirname "$0")/.."
DD="${TMPDIR:-/tmp}/laena-host-release"
APP="$DD/Build/Products/Release/LAena Host.app"
DEST="/Applications/LAena Host.app"

echo "▶ 빌드 (Release, Apple Development 서명)"
xcodebuild -project LAena.xcodeproj -scheme "LAena Host" -configuration Release \
  -destination 'platform=macOS' -derivedDataPath "$DD" -allowProvisioningUpdates build \
  | grep -E "error:|BUILD (SUCCEEDED|FAILED)" || true
codesign --verify --deep --strict "$APP"

echo "▶ 실행 중인 LAena Host 종료"
osascript -e 'tell application id "com.mclusky0626.laena.host" to quit' 2>/dev/null || true
sleep 1

echo "▶ $DEST 에 설치"
rm -rf "$DEST"
ditto "$APP" "$DEST"

echo "▶ 실행"
open "$DEST"
echo "완료"
