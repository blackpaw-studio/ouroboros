#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Host (macOS arm64) build of LLVM+clang+lld, cmark and swift-frontend at swift-6.4.2-RELEASE. Provides tablegens and
# native tools for the iOS cross-builds. Run under `heavy` if you have it.
# The sources are expected in work/src, with Toolchain/patches applied (`git apply`) to llvm-project and swift.
#
# usage: build-host.sh [--dry-run]   (dry run writes work/host-cmake.txt)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
export SWIFT_BUILD_ROOT="$ROOT/work/build"
# CMake 4 dropped compatibility with cmake_minimum_required < 3.5.
export CMAKE_POLICY_VERSION_MINIMUM=3.5

ARGS=(
  --release --no-assertions
  --build-subdir=host
  --skip-ios --skip-tvos --skip-watchos --skip-xros
  --skip-build-osx --build-swift-dynamic-stdlib=0 --build-swift-static-stdlib=0
  --build-swift-dynamic-sdk-overlay=0
  --build-swift-libexec=0 --build-swift-remote-mirror=0
  --skip-early-swift-driver --skip-early-swiftsyntax
  --skip-build-benchmarks --skip-build-compiler-rt
  --skip-test-swift --no-llvm-include-tests
  --build-lld
  # 6.4.2 refuses to build without Swift-in-Swift (PassManager.cpp #error);
  # build SwiftCompilerSources with Xcode's swiftc.
  --bootstrapping=hosttools
  --llvm-targets-to-build=AArch64
  "--extra-cmake-options=-DSWIFT_BUILD_SWIFT_SYNTAX=ON -DSWIFT_INCLUDE_TESTS=OFF -DSWIFT_INCLUDE_DOCS=OFF -DSWIFT_BUILD_SOURCEKIT=OFF -DLLVM_ENABLE_ZSTD=OFF -DLLVM_ENABLE_ZLIB=OFF -DLLVM_ENABLE_LIBXML2=OFF -DLLVM_ENABLE_LIBEDIT=OFF -DLLVM_ENABLE_TERMINFO=OFF"
)

cd "$ROOT/work/src/swift"
if [ "${1:-}" = --dry-run ]; then
  ./utils/build-script "${ARGS[@]}" --dry-run > "$ROOT/work/host-cmake.txt" 2>&1
  echo "wrote work/host-cmake.txt"
else
  ./utils/build-script "${ARGS[@]}"
fi
