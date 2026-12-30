#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
RUST_DIR="$ROOT_DIR/desktop-rust"
OUT_DIR="$ROOT_DIR/dist"
mkdir -p "$OUT_DIR"

if [[ "$(uname -s)" == "Darwin" ]]; then
  "$ROOT_DIR/scripts/build_macos.sh"
fi

echo "==> Cross-compiling Linux x64 & ARM64 (Rust + cargo-zigbuild)..."
cd "$RUST_DIR"
cargo zigbuild --release --target x86_64-unknown-linux-gnu.2.31
cargo zigbuild --release --target aarch64-unknown-linux-gnu.2.31
cp target/x86_64-unknown-linux-gnu/release/convx "$OUT_DIR/convx-linux-x64"
cp target/aarch64-unknown-linux-gnu/release/convx "$OUT_DIR/convx-linux-arm64"
chmod +x "$OUT_DIR/convx-linux-x64" "$OUT_DIR/convx-linux-arm64"

echo "==> Cross-compiling Windows x64 & ARM64 (Rust + cargo-zigbuild)..."
cargo zigbuild --release --target x86_64-pc-windows-gnullvm
cargo zigbuild --release --target aarch64-pc-windows-gnullvm
cp target/x86_64-pc-windows-gnullvm/release/convx.exe "$OUT_DIR/convx-windows-x64.exe"
cp target/aarch64-pc-windows-gnullvm/release/convx.exe "$OUT_DIR/convx-windows-arm64.exe"

echo "==> All targets built into $OUT_DIR"
ls -lh "$OUT_DIR"
