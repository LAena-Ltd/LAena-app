#!/bin/sh
# iPad용 Python(BeeWare Python-Apple-support)을 ThirdParty/Python.xcframework에 받습니다.
# 저장소에는 넣지 않으므로(118 MB) 처음 한 번, 또는 버전을 바꿀 때 실행하세요.
#   sh Tools/fetch-python.sh              # GitHub에서 받기
#   sh Tools/fetch-python.sh 파일.tar.gz   # 이미 받은 파일 쓰기
set -e

VERSION=3.12
BUILD=b14
SHA256=60eea051ebccdca4fd87121ac61e901fcb1fdfca4220b74f8b743e57afe82d8c
NAME="Python-$VERSION-iOS-support.$BUILD.tar.gz"
URL="https://github.com/beeware/Python-Apple-support/releases/download/$VERSION-$BUILD/$NAME"

cd "$(dirname "$0")/.."
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

if [ -n "$1" ]; then
    cp "$1" "$WORK/$NAME"
else
    echo "받는 중: $URL"
    curl -fL --retry 2 -o "$WORK/$NAME" "$URL"
fi

ACTUAL=$(shasum -a 256 "$WORK/$NAME" | cut -d " " -f 1)
if [ "$ACTUAL" != "$SHA256" ]; then
    echo "체크섬이 다릅니다: $ACTUAL" >&2
    exit 1
fi

mkdir -p "$WORK/x"
tar -xzf "$WORK/$NAME" -C "$WORK/x"
rm -rf ThirdParty/Python.xcframework
mkdir -p ThirdParty
mv "$WORK/x/Python.xcframework" ThirdParty/
cp "$WORK/x/VERSIONS" ThirdParty/Python-VERSIONS.txt
echo "완료: ThirdParty/Python.xcframework ($(head -1 ThirdParty/Python-VERSIONS.txt))"
