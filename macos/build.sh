#!/bin/bash
set -euo pipefail

if [[ "$(uname -s)" != Darwin ]]; then
  echo "LabHubBar 必须在 macOS 上构建（需要 Xcode Command Line Tools）。" >&2
  exit 1
fi

SOURCE_DIR="$(cd "$(dirname "$0")" && pwd)"
OUTPUT_DIR="${1:-$SOURCE_DIR/../dist}"
mkdir -p "$OUTPUT_DIR"
OUTPUT_DIR="$(cd "$OUTPUT_DIR" && pwd)"
if [[ -e "$OUTPUT_DIR/LabHubBar.app" ]]; then
  echo "目标已存在：$OUTPUT_DIR/LabHubBar.app。请先移走旧版本，或指定另一输出目录。" >&2
  exit 1
fi
BUILD_DIR="$(mktemp -d "${TMPDIR:-/tmp}/labhubbar.XXXXXX")"
STAGING_DIR=""
trap 'rm -rf "$BUILD_DIR"; if [[ -n "$STAGING_DIR" ]]; then rm -rf "$STAGING_DIR"; fi' EXIT
APP="$BUILD_DIR/LabHubBar.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$SOURCE_DIR/Info.plist" "$APP/Contents/Info.plist"
cp "$SOURCE_DIR/LabHub.icns" "$SOURCE_DIR/LabHubIcon.icon/Assets/LabHub.png" "$SOURCE_DIR/LabHubIcon.icon/Assets/LabHub-Dark.png" "$APP/Contents/Resources/"
cp "$SOURCE_DIR/Artwork/MenuBarWave.svg" "$APP/Contents/Resources/"
cp -R "$SOURCE_DIR/en.lproj" "$SOURCE_DIR/zh-Hans.lproj" "$APP/Contents/Resources/"
mkdir -p "$APP/Contents/Resources/DeviceIcons"
cp "$SOURCE_DIR/DeviceIcons/"*.svg "$APP/Contents/Resources/DeviceIcons/"
# Compile both architectures from the same local snapshot, including on SMB workspaces.
cp "$SOURCE_DIR/main.swift" "$SOURCE_DIR/Popover.swift" "$SOURCE_DIR/Console.swift" "$SOURCE_DIR/Alerts.swift" "$SOURCE_DIR/OverviewGrid.swift" "$SOURCE_DIR/AppLanguage.swift" "$SOURCE_DIR/LANDevices.swift" "$SOURCE_DIR/GettingStarted.swift" "$BUILD_DIR/"

SDK="$(xcrun --sdk macosx --show-sdk-path)"
# Full Xcode 26+ compiles the system's per-appearance icon for Finder and Dock.
# The bundled ICNS and the two AppKit images also work with Command Line Tools.
sdk_version="$(xcrun --sdk macosx --show-sdk-version)"
if [[ ${sdk_version%%.*} -ge 26 ]] && actool="$(xcrun --find actool 2>/dev/null)"; then
  resources="$APP/Contents/Resources"
  icon_info="$BUILD_DIR/icon-info.plist"
  "$actool" "$SOURCE_DIR/LabHubIcon.icon" --compile "$resources" \
    --app-icon LabHubIcon --platform macosx --target-device mac --minimum-deployment-target 13.0 \
    --bundle-identifier app.labhub.menubar --output-partial-info-plist "$icon_info" \
    --output-format human-readable-text --warnings --errors </dev/null
  [[ -s "$resources/Assets.car" ]]
  icon_name="$(plutil -extract CFBundleIconName raw "$icon_info")"
  [[ "$icon_name" == LabHubIcon ]]
  plutil -replace CFBundleIconName -string "$icon_name" "$APP/Contents/Info.plist"
fi
for ARCH in arm64 x86_64; do
  xcrun swiftc "$BUILD_DIR/main.swift" "$BUILD_DIR/Popover.swift" "$BUILD_DIR/Console.swift" "$BUILD_DIR/Alerts.swift" "$BUILD_DIR/OverviewGrid.swift" "$BUILD_DIR/AppLanguage.swift" "$BUILD_DIR/LANDevices.swift" "$BUILD_DIR/GettingStarted.swift" -D LABHUB_NATIVE_APP \
    -parse-as-library -swift-version 5 -O -sdk "$SDK" -target "${ARCH}-apple-macos13.0" \
    -framework AppKit -framework Foundation -framework Security \
    -o "$BUILD_DIR/LabHubBar-$ARCH"
done
xcrun lipo -create "$BUILD_DIR/LabHubBar-arm64" "$BUILD_DIR/LabHubBar-x86_64" \
  -output "$APP/Contents/MacOS/LabHubBar"

# Ad-hoc signing is for a locally built app. Public distribution needs a Developer
# ID signature and notarization. A stable real signature also improves Keychain UX.
codesign --force --sign "${LABHUB_SIGN_IDENTITY:--}" "$APP"
codesign --verify --deep --strict "$APP"
plutil -lint "$APP/Contents/Info.plist"

STAGING_DIR="$(mktemp -d "$OUTPUT_DIR/.labhubbar.XXXXXX")"
# Copy the signed files without resource forks. SMB servers can synthesize
# Finder metadata, so run strict verification on the local bundle above.
/bin/cp -RX "$APP" "$STAGING_DIR/"
codesign --verify --all-architectures "$STAGING_DIR/LabHubBar.app"
mv -n "$STAGING_DIR/LabHubBar.app" "$OUTPUT_DIR/"
[[ ! -e "$STAGING_DIR/LabHubBar.app" ]] || { echo "目标应用已存在。" >&2; exit 1; }
echo "已生成 universal app：$OUTPUT_DIR/LabHubBar.app"
echo "复制到 /Applications 后运行；这是本地构建版本，尚未公证。"
