#!/usr/bin/env bash
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CHECK_DIR="$(mktemp -d)"
trap 'rm -rf "$CHECK_DIR"' EXIT
SRC="$ROOT_DIR/Sources/CameraFileSortSwift"
files=("$SRC"/{Domain,Application,Infrastructure}/*.swift "$SRC"/Presentation/App*.swift
       "$ROOT_DIR/Tests/RegressionChecks.swift")
compile() {
  xcrun swiftc -g -module-cache-path "$ROOT_DIR/.build/checks-module-cache" \
    "$@" "${files[@]}" -o "$CHECK_DIR/checks"
}
case "${1:-}" in
  --coverage)
    compile -Onone -profile-generate -profile-coverage-mapping
    LLVM_PROFILE_FILE="$CHECK_DIR/test.profraw" "$CHECK_DIR/checks"
    xcrun llvm-profdata merge "$CHECK_DIR/test.profraw" -o "$CHECK_DIR/test.profdata"
    xcrun llvm-cov report "$CHECK_DIR/checks" -instr-profile="$CHECK_DIR/test.profdata" -ignore-filename-regex='Tests/'
    ;;
  --benchmark)
    compile -O
    for run in 1 2 3; do
      /usr/bin/time -l "$CHECK_DIR/checks" --performance
    done
    ;;
  *)
    compile "${CAMERA_CHECK_OPTIMIZATION:--O}"
    "$CHECK_DIR/checks" "$@"
    ;;
esac
