#!/bin/bash
# Mac에서 두 번 클릭해 iPad에 업데이트합니다. --check는 압축/서명/대상 검증만 수행합니다.
set -euo pipefail
cd "$(dirname "$0")/.."
temp_dir=$(mktemp -d -t laena-ipad)
trap 'rm -rf "$temp_dir"' EXIT
archive="$PWD/build/iPad/LAena.zip"
bundle="com.mclusky0626.laena"
if [[ ! -f "$archive" ]]; then
    echo "build/iPad/LAena.zip을 찾을 수 없습니다. LAena 프로젝트에서 다시 빌드해 주세요."
    exit 1
fi
/usr/bin/unzip -q "$archive" -d "$temp_dir"
app="$temp_dir/LAena.app"

check_product() {
    codesign --verify --strict --deep -R='identifier "com.mclusky0626.laena" and certificate leaf[subject.OU] = "9XPYMS72TP"' "$app"
    security cms -D -i "$app/embedded.mobileprovision" > "$temp_dir/signing.plist"
    version=$(plutil -extract CFBundleShortVersionString raw -o - "$app/Info.plist")
    build=$(plutil -extract CFBundleVersion raw -o - "$app/Info.plist")
    expiry=$(plutil -extract ExpirationDate raw -o - "$temp_dir/signing.plist")
    expires=$(date -j -u -f '%Y-%m-%dT%H:%M:%SZ' "$expiry" '+%s')
    echo "LAena $version ($build) · 서명 만료 $(date -r "$expires" '+%Y-%m-%d %H:%M %Z')"
}
check_product
device=$(plutil -extract ProvisionedDevices.0 raw -o - "$temp_dir/signing.plist")
if plutil -extract ProvisionedDevices.1 raw -o - "$temp_dir/signing.plist" >/dev/null 2>&1; then
    echo "서명된 기기가 여러 대입니다. Xcode에서 설치할 iPad를 선택하세요."
    exit 1
fi
if [[ "$device" = "" ]]; then exit 1; fi
if [[ "$*" == "--check" ]]; then
    echo "압축 해제 및 앱 서명 확인 완료. iPad에는 설치하지 않았습니다."
    exit 0
fi

echo "iPad를 Mac과 같은 Wi-Fi 또는 USB로 연결하고 잠금을 풀어 주세요."
if ! xcrun devicectl device info apps --device "$device" --timeout 25 \
        --filter 'bundleIdentifier == "com.mclusky0626.laena"' --json-output "$temp_dir/apps.json" >/dev/null; then
    echo "연결하지 못했습니다. iPad 연결과 잠금 상태를 확인한 뒤 다시 실행해 주세요."
    exit 1
fi
if (( expires <= $(date +%s) )); then
    echo "개발 서명이 만료되어 Xcode로 다시 빌드합니다."
    xcodebuild -quiet -project LAena.xcodeproj -scheme LAena -configuration Debug \
        -destination "id=$device" -derivedDataPath "$temp_dir/DD" -allowProvisioningUpdates build
    app="$temp_dir/DD/Build/Products/Debug-iphoneos/LAena.app"
    check_product
fi
previous=$(plutil -extract result.apps.0.bundleVersion raw -o - "$temp_dir/apps.json" 2>/dev/null || true)
if [[ "$previous" =~ ^[0-9]+$ && "$build" =~ ^[0-9]+$ ]] && (( previous > build )); then
    echo "이미 더 최신 빌드가 설치되어 있습니다. 설치를 건너뜁니다."
    exit 0
fi
echo "기존 앱을 삭제하지 않고 업데이트합니다."
xcrun devicectl device install app --device "$device" "$app" --timeout 180
xcrun devicectl device info apps --device "$device" --timeout 25 --filter 'bundleIdentifier == "com.mclusky0626.laena"'
echo "설치 완료. AI 탭을 엽니다."
xcrun devicectl device process launch --device "$device" --timeout 25 "$bundle" -- -laena.lastTab ai
