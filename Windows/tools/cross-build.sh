#!/bin/bash
# 리눅스(Ubuntu 24.04, x86-64)에서 Windows용 exe를 만드는 스크립트.
# rustup의 Windows 표준 라이브러리를 받을 수 없는 환경을 위해 apt의 Rust로 표준 라이브러리를 직접 빌드한다.
# Windows PC에서 직접 빌드한다면 이 스크립트는 필요 없다 (README 참고).
set -euo pipefail
cd "$(dirname "$0")/.."

RUST=1.91
SRC=$HOME/.rustsrc/library
SYSROOT=/usr/lib/rust-$RUST
TARGET=x86_64-pc-windows-gnu

if ! command -v x86_64-w64-mingw32-g++-win32 >/dev/null || [ ! -x "$SYSROOT/bin/cargo" ]; then
  apt-get update -qq
  apt-get install -y -qq --no-install-recommends \
    gcc-mingw-w64-x86-64 g++-mingw-w64-x86-64 binutils-mingw-w64-x86-64 nasm \
    rustc-$RUST cargo-$RUST rust-$RUST-src
fi

export PATH=$SYSROOT/bin:$PATH RUSTC=$SYSROOT/bin/rustc RUSTC_BOOTSTRAP=1

# Ubuntu 패키지는 Windows 의존성을 뺀 소스라 되돌린다
if [ ! -d "$SRC" ]; then
  mkdir -p "$(dirname "$SRC")"
  cp -r "$SYSROOT/lib/rustlib/src/rust/library" "$SRC"
  chmod -R u+w "$SRC"
  printf '\n[target.'"'"'cfg(windows)'"'"'.dependencies.windows-targets]\npath = "../windows_targets"\n' >> "$SRC/std/Cargo.toml"
fi
LIB=$SYSROOT/lib/rustlib/$TARGET/lib
if [ ! -f "$LIB/rsbegin.o" ]; then
  mkdir -p "$LIB"
  for f in rsbegin rsend; do
    rustc --target $TARGET --edition=2021 --emit=obj -C panic=abort -C opt-level=3 --crate-type=rlib \
      -o "$LIB/$f.o" "$SRC/rtstartup/$f.rs" 2>/dev/null || true
  done
fi

export __CARGO_TESTS_ONLY_SRC_ROOT=$SRC
export CC_x86_64_pc_windows_gnu=x86_64-w64-mingw32-gcc-win32
export CXX_x86_64_pc_windows_gnu=x86_64-w64-mingw32-g++-win32
export AR_x86_64_pc_windows_gnu=x86_64-w64-mingw32-ar
export CARGO_TARGET_X86_64_PC_WINDOWS_GNU_LINKER=x86_64-w64-mingw32-gcc-win32
# exe 하나로 실행되도록 런타임과 C++ 표준 라이브러리를 정적으로 링크한다
export CXXSTDLIB=
export CARGO_TARGET_X86_64_PC_WINDOWS_GNU_RUSTFLAGS="-C target-feature=+crt-static -C link-args=-Wl,-Bstatic -C link-args=-lstdc++ -C link-args=-Wl,--start-group -C link-args=-lgcc_eh -C link-args=-lgcc -C link-args=-lmingw32 -C link-args=-lmingwex -C link-args=-Wl,--end-group -C link-args=-Wl,-Bdynamic -C link-args=-lmsvcrt -C link-args=-lkernel32"

cargo build --release --target $TARGET -Zbuild-std=std,panic_abort
cp "target/$TARGET/release/paddesk-host.exe" "PadDesk Host.exe"
echo "완료: $(pwd)/PadDesk Host.exe"
x86_64-w64-mingw32-objdump -p "PadDesk Host.exe" | grep "DLL Name" | sort -u
