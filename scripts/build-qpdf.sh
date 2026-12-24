#!/usr/bin/env bash
# Builds qpdf, the program PageBay changes PDF files with, from the unmodified
# sources in ThirdParty, for the architectures Xcode is building. Run by the app
# target's "Build qpdf" phase, which declares the sources and this script as
# inputs and $BUILT_PRODUCTS_DIR/qpdf as the output, so it runs again only when
# one of them changes. Run by hand, it makes build/qpdf for the tests of
# PageBayCore. Needs CMake.
set -euo pipefail

SRCROOT="${SRCROOT:-$(cd "$(dirname "$0")/.." && pwd)}"
ARCHS="${ARCHS:-$(uname -m)}"
BUILT_PRODUCTS_DIR="${BUILT_PRODUCTS_DIR:-$SRCROOT/build}"
export MACOSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-14.0}"

QPDF=qpdf-12.4.4
JPEG=libjpeg-turbo-3.2.2
# As published on github.com/qpdf/qpdf and github.com/libjpeg-turbo/libjpeg-turbo.
SUMS="a01a144904e591f075ffb9e9e559efb52996279badd88ac46d662d3bbc5e36ef  $SRCROOT/ThirdParty/qpdf/$QPDF.tar.gz
6d47c2b56790451c118a7a5d6a905c7a0f0ca51ba7adeaf5321f576d95ed385a  $SRCROOT/ThirdParty/libjpeg-turbo/$JPEG.tar.gz"
shasum -a 256 -c - <<<"$SUMS" >/dev/null || { echo "error: a source in ThirdParty does not match its SHA-256" >&2; exit 1; }

# Xcode's PATH has no Homebrew.
export PATH="$PATH:/opt/homebrew/bin:/usr/local/bin:/Applications/CMake.app/Contents/bin"
command -v cmake >/dev/null || { echo "error: PageBay needs CMake to build qpdf: brew install cmake" >&2; exit 1; }

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
tar -xf "$SRCROOT/ThirdParty/qpdf/$QPDF.tar.gz" -C "$WORK"
tar -xf "$SRCROOT/ThirdParty/libjpeg-turbo/$JPEG.tar.gz" -C "$WORK"
cd "$WORK"

# Xcode sets variables CMake and clang would follow, among them the SDK of the app's build.
unset SDKROOT CC CXX CFLAGS CXXFLAGS LDFLAGS LIBRARY_PATH CPATH || true
SDK=$(xcrun --sdk macosx --show-sdk-path)
JOBS=$(sysctl -n hw.activecpu)

build() { # architecture
  local arch=$1 prefix="$WORK/prefix-$1"
  local common=(-DCMAKE_OSX_ARCHITECTURES="$arch" -DCMAKE_OSX_SYSROOT="$SDK" -DCMAKE_OSX_DEPLOYMENT_TARGET="$MACOSX_DEPLOYMENT_TARGET" -Wno-dev)
  # Without SIMD, which would need an assembler for Intel: qpdf only reads a
  # JPEG here to tell its size and colours.
  cmake -S "$JPEG" -B "jpeg-$arch" "${common[@]}" -DCMAKE_BUILD_TYPE=Release -DCMAKE_SYSTEM_NAME=Darwin -DCMAKE_SYSTEM_PROCESSOR="$arch" \
    -DENABLE_SHARED=OFF -DWITH_SIMD=OFF -DWITH_TURBOJPEG=OFF -DWITH_TOOLS=OFF -DWITH_TESTS=OFF -DCMAKE_INSTALL_PREFIX="$prefix"
  cmake --build "jpeg-$arch" -j "$JOBS"
  cmake --install "jpeg-$arch"
  # Its own cryptography, and no library from the machine it is built on.
  PKG_CONFIG=/usr/bin/false cmake -S "$QPDF" -B "qpdf-$arch" "${common[@]}" -DCMAKE_BUILD_TYPE=MinSizeRel -DBUILD_SHARED_LIBS=OFF \
    -DUSE_IMPLICIT_CRYPTO=OFF -DREQUIRE_CRYPTO_NATIVE=ON -DDEFAULT_CRYPTO=native -DBUILD_DOC=OFF -DBUILD_TESTING=OFF \
    -DLIBJPEG_H_PATH="$prefix/include" -DLIBJPEG_LIB_PATH="$prefix/lib/libjpeg.a" -DCMAKE_EXE_LINKER_FLAGS=-Wl,-dead_strip
  cmake --build "qpdf-$arch" --target qpdf -j "$JOBS"
}

BUILT=()
for ARCH in $ARCHS; do
  build "$ARCH" >"$ARCH.log" 2>&1 || { tail -40 "$ARCH.log" >&2; echo "error: qpdf did not build for $ARCH" >&2; exit 1; }
  BUILT+=("qpdf-$ARCH/qpdf/qpdf")
done
# lipo writes a temporary file beside its output, which Xcode's script sandbox
# refuses next to the declared output: join here, then copy just the result.
lipo -create -output "$WORK/joined" "${BUILT[@]}"
strip "$WORK/joined"
codesign --force --sign - "$WORK/joined"
otool -L "$WORK/joined" | tail -n +2 | grep -v "/usr/lib/\|architecture" && { echo "error: qpdf uses a library that is not part of macOS" >&2; exit 1; }
mkdir -p "$BUILT_PRODUCTS_DIR"
cp "$WORK/joined" "$BUILT_PRODUCTS_DIR/qpdf"
