#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RUST_DIR="$ROOT_DIR/rust"
OUT_DIR="$ROOT_DIR/ios/Frameworks"
XCFRAMEWORK="$OUT_DIR/EffectCraftCore.xcframework"
INCLUDE_DIR="$RUST_DIR/include"

DEVICE_ONLY=false
PROFILE="release"

for arg in "$@"; do
  case "$arg" in
    --device-only) DEVICE_ONLY=true ;;
    --debug) PROFILE="debug" ;;
    *) echo "Unknown argument: $arg" >&2; exit 1 ;;
  esac
done

CARGO_FLAGS=()
if [[ "$PROFILE" == "release" ]]; then
  CARGO_FLAGS+=(--release)
fi

echo "==> Ensuring iOS Rust targets are installed..."
rustup target add aarch64-apple-ios
if [[ "$DEVICE_ONLY" == "false" ]]; then
  rustup target add aarch64-apple-ios-sim
fi

echo "==> Building libeffectcraft_ios.a for aarch64-apple-ios ($PROFILE)..."
(cd "$RUST_DIR" && cargo build "${CARGO_FLAGS[@]}" --target aarch64-apple-ios)
IOS_LIB="$RUST_DIR/target/aarch64-apple-ios/$PROFILE/libeffectcraft_ios.a"

mkdir -p "$OUT_DIR"
rm -rf "$XCFRAMEWORK"

XC_ARGS=(
  -library "$IOS_LIB"
  -headers "$INCLUDE_DIR"
)

if [[ "$DEVICE_ONLY" == "false" ]]; then
  echo "==> Building libeffectcraft_ios.a for aarch64-apple-ios-sim ($PROFILE)..."
  (cd "$RUST_DIR" && cargo build "${CARGO_FLAGS[@]}" --target aarch64-apple-ios-sim)
  SIM_LIB="$RUST_DIR/target/aarch64-apple-ios-sim/$PROFILE/libeffectcraft_ios.a"
  XC_ARGS+=(
    -library "$SIM_LIB"
    -headers "$INCLUDE_DIR"
  )
fi

echo "==> Creating EffectCraftCore.xcframework..."
xcodebuild -create-xcframework \
  "${XC_ARGS[@]}" \
  -output "$XCFRAMEWORK"

echo "==> Done: $XCFRAMEWORK"
