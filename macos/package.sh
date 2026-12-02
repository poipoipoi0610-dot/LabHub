#!/bin/bash
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
out=${1:-"$root/dist"}
go_bin=${GO_BIN:-go}
command -v "$go_bin" >/dev/null || { echo '请安装 Go，或通过 GO_BIN 指定其绝对路径。' >&2; exit 1; }
mkdir -p "$out"
out=$(cd "$out" && pwd)
target="$out/LabHub-macOS.zip"
if [[ -e "$target" || -L "$target" ]]; then
  echo "目标已存在：${target}。请指定另一个输出目录。" >&2
  exit 1
fi

work=$(mktemp -d "${TMPDIR:-/tmp}/labhub-macos.XXXXXX")
archive=''
trap 'rm -rf "$work"; if [[ -n "$archive" ]]; then rm -f "$archive"; fi' EXIT
package="$work/package"
cd "$root"
bash macos/build.sh "$package"
for arch in arm64 amd64; do
  CGO_ENABLED=0 GOOS=darwin GOARCH="$arch" "$go_bin" build -trimpath -ldflags='-s -w' -o "$work/labhub-$arch" ./cmd/labhub
done
xcrun lipo -create "$work/labhub-arm64" "$work/labhub-amd64" -output "$package/labhub"
codesign --force --sign "${LABHUB_SIGN_IDENTITY:--}" --identifier app.labhub.cli "$package/labhub"
codesign --verify --all-architectures --strict "$package/labhub"
for arch in arm64 x86_64; do
  xcrun lipo "$package/labhub" -verify_arch "$arch"
  xcrun lipo "$package/LabHubBar.app/Contents/MacOS/LabHubBar" -verify_arch "$arch"
done

mkdir -p "$package"/{macos,scripts,docs}
install -m 755 "macos/Start LabHub.command" "$package/Start LabHub.command"
install -m 644 README.md "$package/README.md"
install -m 644 macos/README.md "$package/macos/README.md"
install -m 644 scripts/README.md "$package/scripts/README.md"
install -m 755 scripts/install-service.sh "$package/scripts/install-service.sh"
install -m 644 docs/QUICKSTART.en.md docs/VALIDATION.md docs/rtx4090-tailscale.png "$package/docs/"

# Stage the ZIP on the destination filesystem so readers only see a complete file.
archive=$(mktemp "$out/LabHub-macOS.XXXXXX")
ditto -c -k --norsrc --noextattr --noacl "$package" "$archive"
chmod 644 "$archive"
mv -n "$archive" "$target"
[[ ! -e "$archive" ]] || { echo "目标已存在：$target" >&2; exit 1; }
echo "已生成 $target"
