# Xcode 빌드 단계 'Install Python'(LAena 대상)에서 불립니다.
# Python 표준 라이브러리를 앱 안 python/lib에 넣고, 확장 모듈(.so)을 iOS가 읽을 수 있는 framework로 바꿔 서명합니다.
XC=ThirdParty/Python.xcframework
if [ ! -d "$PROJECT_DIR/$XC" ]; then
    echo "error: $XC 가 없습니다. 터미널에서 sh Tools/fetch-python.sh 를 먼저 실행하세요."
    exit 1
fi
. "$PROJECT_DIR/$XC/build/utils.sh"

# 시뮬레이터용 범용 빌드(ARCHS에 둘 이상)일 때는 첫 아키텍처만 넣음 (실행 빌드는 늘 하나)
ALL_ARCHS="$ARCHS"
for A in $ALL_ARCHS; do ARCHS=$A; break; done
install_stdlib "$XC"
ARCHS="$ALL_ARCHS"

LIB="$CODESIGNING_FOLDER_PATH/python/lib/python3.12"
# 앱에서 쓰지 않는 테스트·GUI 모듈은 빼서 크기를 줄임
rm -rf "$LIB/test" "$LIB/idlelib" "$LIB/tkinter" "$LIB/turtledemo" "$LIB/lib2to3/tests" \
       "$LIB/unittest/test" "$LIB/ctypes/test" "$LIB/sqlite3/test"
find "$LIB/lib-dynload" \( -name "_test*" -o -name "_xxtestfuzz*" -o -name "_ctypes_test*" \
       -o -name "xxlimited*" -o -name "_xx*" \) -exec rm -f {} +

process_dylibs "$XC" python/lib/python3.12/lib-dynload
