#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
MAC_DIR="$ROOT_DIR/macos"
OUT_DIR="$ROOT_DIR/dist"
ICNS_SRC="$ROOT_DIR/desktop-rust/assets/AppIcon.icns"

mkdir -p "$OUT_DIR"
cd "$MAC_DIR"

echo "==> Building macOS Apple Silicon (arm64)..."
swift build -c release --arch arm64

echo "==> Building macOS Intel (x86_64)..."
swift build -c release --arch x86_64

RES_BUNDLE="$(find .build/x86_64-apple-macosx/release -maxdepth 2 -name "Convx_Convx.bundle" | head -n 1)"

package_macos_app() {
  local app_path="$1"
  local bin_src="$2"
  rm -rf "$app_path"
  mkdir -p "$app_path/Contents/MacOS" "$app_path/Contents/Resources"
  cp "$bin_src" "$app_path/Contents/MacOS/Convx"
  chmod +x "$app_path/Contents/MacOS/Convx"
  if [ -n "$RES_BUNDLE" ] && [ -d "$RES_BUNDLE" ]; then
    cp -R "$RES_BUNDLE" "$app_path/Contents/Resources/"
  fi
  if [ -f "$ICNS_SRC" ]; then
    cp "$ICNS_SRC" "$app_path/Contents/Resources/AppIcon.icns"
  fi
  cat > "$app_path/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleExecutable</key><string>Convx</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleIdentifier</key><string>com.convx.music.macos</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleName</key><string>Convx</string>
    <key>CFBundleDisplayName</key><string>Convx</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>2.0.4</string>
    <key>CFBundleVersion</key><string>204</string>
    <key>LSMinimumSystemVersion</key><string>26.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>LSApplicationCategoryType</key><string>public.app-category.music</string>
</dict>
</plist>
PLIST
  codesign --force --deep --sign - "$app_path"
  codesign --verify --deep --strict "$app_path"
}

ARM_BIN=".build/arm64-apple-macosx/release/Convx"
X64_BIN=".build/x86_64-apple-macosx/release/Convx"
lipo -create "$ARM_BIN" "$X64_BIN" -output ".build/Convx-universal"

package_macos_app "$OUT_DIR/Convx-macos-arm64.app" "$ARM_BIN"
package_macos_app "$OUT_DIR/Convx-macos-x64.app" "$X64_BIN"
package_macos_app "$OUT_DIR/Convx-macos-universal.app" ".build/Convx-universal"

echo "==> Packaged macOS apps into $OUT_DIR"
lipo -info "$OUT_DIR/Convx-macos-universal.app/Contents/MacOS/Convx"
