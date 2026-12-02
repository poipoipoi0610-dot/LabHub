#!/bin/bash
# Exercise the native credential store without using LabHubBar's production item.
set -euo pipefail
SRC="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/labhub-credentials.XXXXXXXX")"
trap 'rm -rf "$WORK"' EXIT
APP="$WORK/LabHubCredentials.app"
ID="app.labhub.test.credentials.$(uuidgen)"
mkdir -p "$APP/Contents/MacOS"
plutil -create xml1 "$APP/Contents/Info.plist"
plutil -insert CFBundleIdentifier -string "$ID" "$APP/Contents/Info.plist"
plutil -insert CFBundleExecutable -string LabHubCredentials "$APP/Contents/Info.plist"
plutil -insert CFBundlePackageType -string APPL "$APP/Contents/Info.plist"
xcrun swiftc -swift-version 5 -parse-as-library "$SRC/macos/main.swift" "$SRC/macos/Popover.swift" "$SRC/macos/Console.swift" "$SRC/macos/Alerts.swift" "$SRC/macos/OverviewGrid.swift" "$SRC/macos/AppLanguage.swift" "$SRC/macos/LANDevices.swift" "$SRC/macos/GettingStarted.swift" \
  "$SRC/tests/MacCredentials.swift" -o "$APP/Contents/MacOS/LabHubCredentials"
codesign --sign - "$APP"
"$APP/Contents/MacOS/LabHubCredentials"
