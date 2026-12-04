# PadDesk Host for Windows

iPad의 PadDesk 앱으로 Windows PC를 조작하는 호스트입니다. Mac용 PadDesk Host와 통신 방식이 완전히 같아서 **iPad 앱은 고치지 않아도 됩니다.** Mac과 Windows를 번갈아 접속할 수 있습니다.

## 설치와 실행

필요한 환경: Windows 10 1809 이상 또는 Windows 11 (64비트)

1. `PadDesk Host.exe`를 원하는 폴더에 넣고 실행합니다. 설치 과정은 없고 파일 하나로 동작합니다.
2. "Windows의 PC 보호" 창이 뜨면 **추가 정보 → 실행**을 누릅니다. 서명하지 않은 프로그램이라 나오는 창입니다.
3. 방화벽 창이 뜨면 **허용**을 누릅니다. 창이 안 떴는데 접속이 안 되면 앱의 **방화벽 허용 추가** 버튼을 누르세요.
4. iPad의 PadDesk 앱 목록에 PC 이름이 나타나면 누르고, 창에 표시된 비밀번호를 입력합니다. 목록에 없으면 **IP 주소 추가**로 창에 표시된 주소를 넣습니다.

창을 닫아도 알림 영역(시계 옆)에서 계속 실행됩니다. 완전히 끄려면 **종료**를 누르세요.

## Mac 호스트와 다른 점

| 기능 | Mac | Windows |
|---|---|---|
| iPad 전용 화면 | iPad와 같은 비율의 가상 디스플레이를 만듦 | 모니터가 지원하는 해상도 중 iPad 비율에 가장 가까운 값으로 잠시 변경. 끊고 8초 뒤 복원. 앱 창에서 끌 수 있음 |
| 확장 모니터 | 가상 모니터 추가 | 보조 모니터(또는 더미 플러그, 가상 디스플레이 드라이버)가 있으면 그 화면을 표시. 없으면 현재 화면 |
| 화면 선명도 | 2배수 Retina | 모니터 픽셀 그대로 |
| 잠금 화면, 관리자 확인 창 | 일부 가능 | 보이지 않음 (Windows 보안 제한) |

iPad 앱의 메뉴에는 "Mac"이라는 글자가 그대로 나오지만 동작에는 문제가 없습니다.

## 키보드

- **⌘ 키**: 기본은 Ctrl처럼 동작합니다. ⌘C로 복사하고, ⌘만 눌렀다 떼면 시작 메뉴가 열립니다. PC용 키보드를 iPad에 연결해 쓴다면 앱 창에서 "Windows 키로 쓰기"를 고르세요.
- **Option 키**는 Alt, **Control 키**는 Ctrl입니다.
- **툴바 버튼**: `⌘⇥`는 Alt+Tab, 미션 컨트롤 버튼은 작업 보기(Win+Tab), `한/A`는 한/영 전환입니다.
- **한글**: 키 입력을 PC로 그대로 보내 Windows 입력기가 조합합니다. Windows에 한국어 키보드가 설치되어 있어야 합니다.

## 문제 해결

- **iPad 목록에 PC가 안 보임**: 같은 Wi-Fi인지 확인하고, 앱의 주소를 **IP 주소 추가**로 직접 입력하세요. 그래도 안 되면 **방화벽 허용 추가**를 누르세요.
- **관리자 권한 프로그램이 조작되지 않음**: Windows가 일반 권한 프로그램의 입력을 막습니다. 앱의 **관리자 권한으로 실행**을 누르세요.
- **화면이 멈췄거나 끊김**: 앱 창에 표시되는 인코더와 캡처 방식을 확인하세요. `GDI`나 `OpenH264`가 보이면 GPU 경로를 쓰지 못해 느린 대체 경로로 동작 중인 것입니다.
- **원인을 모를 때**: 앱의 **로그 폴더**를 눌러 `host.log`를 확인하세요 (`%APPDATA%\PadDesk`).

## 내부 구조

캡처와 인코더는 PC마다 실패할 수 있어 되는 경로로 자동 전환합니다.

- **캡처**: DXGI Desktop Duplication → 안 되면 GDI
- **색 변환·축소**: D3D11 Video Processor → 안 되면 CPU
- **인코더**: GPU(표면 직접 전달) → GPU(메모리 복사) → Windows 내장 소프트웨어 → 내장 OpenH264. 첫 프레임이 2.5초 안에 안 나오면 다음 단계로 넘어갑니다.
- **코덱**: HEVC를 골랐는데 PC가 지원하지 않으면 H.264로 보냅니다.

```
src/            운영체제와 상관없는 부분: 프로토콜, 인증·암호화, 흐름 제어, 세션, 키 변환
src/win/        Windows 구현: 캡처, 인코더, 입력 주입, 소리, 클립보드, 커서, 해상도, mDNS, 창
src/mock.rs     리눅스에서 프로토콜을 시험하는 가짜 구현 (Windows 빌드에는 안 들어감)
tests/          iPad 통신 로직을 옮긴 시험 클라이언트
tools/          리눅스에서 Windows용 exe를 만드는 스크립트
```

## 빌드

- **Windows에서**: [Rust](https://rustup.rs)와 Visual Studio C++ 빌드 도구를 설치하고 `cargo build --release`
- **리눅스에서**: `tools/cross-build.sh` (Ubuntu 24.04)

## 시험

```
cargo test                                                    # 단위 시험 62개
python3 tests/test_protocol.py target/debug/paddesk-host test.h264   # 가짜 캡처로 세션 전체 40개
python3 tests/test_wine.py "PadDesk Host.exe" 결과폴더              # 실제 exe를 Wine에서 19개
```

Wine 시험은 GDI 캡처와 OpenH264 경로를 탑니다. Desktop Duplication, GPU 색 변환, GPU 인코더, 시스템 소리, 해상도 변경, Windows 내장 mDNS는 실제 Windows PC에서만 확인할 수 있습니다.
