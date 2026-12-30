#!/bin/sh
set -eu

PLATFORM="${PLATFORM_NAME:-macosx}"
if [ "$PLATFORM" != "macosx" ]; then
  echo "Skipping the Rust XMage networking library for $PLATFORM."
  exit 0
fi

if [ -z "${SRCROOT:-}" ] || [ -z "${BUILT_PRODUCTS_DIR:-}" ]; then
  echo "error: SRCROOT and BUILT_PRODUCTS_DIR must be set by Xcode."
  exit 1
fi

CARGO_BIN="$(command -v cargo || true)"
RUSTUP_BIN="$(command -v rustup || true)"

if [ -z "$CARGO_BIN" ] && [ -x "$HOME/.cargo/bin/cargo" ]; then
  CARGO_BIN="$HOME/.cargo/bin/cargo"
fi
if [ -z "$RUSTUP_BIN" ] && [ -x "$HOME/.cargo/bin/rustup" ]; then
  RUSTUP_BIN="$HOME/.cargo/bin/rustup"
fi

if [ -z "$CARGO_BIN" ] || [ -z "$RUSTUP_BIN" ]; then
  echo "error: Rustup and Cargo are required to build xmage-ffi."
  exit 1
fi

"$RUSTUP_BIN" target add aarch64-apple-darwin x86_64-apple-darwin --toolchain stable

"$CARGO_BIN" build \
  --manifest-path "$SRCROOT/rust/Cargo.toml" \
  -p xmage-ffi --release --target aarch64-apple-darwin

"$CARGO_BIN" build \
  --manifest-path "$SRCROOT/rust/Cargo.toml" \
  -p xmage-ffi --release --target x86_64-apple-darwin

mkdir -p "$BUILT_PRODUCTS_DIR"
lipo -create \
  "$SRCROOT/rust/target/aarch64-apple-darwin/release/libxmage_ffi.a" \
  "$SRCROOT/rust/target/x86_64-apple-darwin/release/libxmage_ffi.a" \
  -output "$BUILT_PRODUCTS_DIR/libxmage_ffi.a"

test -s "$BUILT_PRODUCTS_DIR/libxmage_ffi.a"
lipo -verify_arch arm64 "$BUILT_PRODUCTS_DIR/libxmage_ffi.a"
lipo -verify_arch x86_64 "$BUILT_PRODUCTS_DIR/libxmage_ffi.a"
echo "Built universal Rust FFI archive: $BUILT_PRODUCTS_DIR/libxmage_ffi.a"
