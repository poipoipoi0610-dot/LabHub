#!/usr/bin/env bash
set -euo pipefail
version=${1:-0.3.3}
[[ $version =~ ^[0-9A-Za-z][0-9A-Za-z._-]*$ ]] || { printf 'Invalid version\n' >&2; exit 2; }
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
go_bin=${GO_BIN:-go}
command -v "$go_bin" >/dev/null || { printf 'Install Go, or set GO_BIN to its absolute path.\n' >&2; exit 1; }
command -v python3 >/dev/null || { printf 'Python 3 is required to package ZIP files and checksums.\n' >&2; exit 1; }
cd "$root"
mkdir -p dist
stage=$(mktemp -d "$root/dist/.release.XXXXXX")
trap 'rm -rf -- "$stage"' EXIT
for target in linux/amd64 linux/arm64 darwin/amd64 darwin/arm64 windows/amd64 windows/arm64; do
  os=${target%/*}
  arch=${target#*/}
  name="labhub_${version}_${os}_${arch}"
  package="$stage/$name"
  mkdir -p "$package/scripts" "$package/docs" "$package/macos"
  suffix=''
  [[ $os != windows ]] || suffix='.exe'
  printf 'Building %s\n' "$name"
  CGO_ENABLED=0 GOOS=$os GOARCH=$arch "$go_bin" build -trimpath -ldflags='-s -w' -o "$package/labhub$suffix" ./cmd/labhub
  cp README.md "$package/README.md"
  cp scripts/README.md "$package/scripts/README.md"
  cp -R docs/. "$package/docs/"
  # Native sources and docs are small; keep all README links useful in each archive.
  # A runnable .app is built separately on macOS, never implied by cross compilation.
  cp macos/*.swift macos/*.plist macos/*.sh macos/LabHub.icns macos/README.md "$package/macos/"
  project=LabHub.xcodeproj
  schemes="$project/xcshareddata/xcschemes"
  mkdir -p "$package/macos/$schemes" "$package/macos/Artwork"
  cp "macos/$project/project.pbxproj" "$package/macos/$project/"
  cp "macos/$schemes/LabHub.xcscheme" "$package/macos/$schemes/"
  cp macos/Artwork/DrawIcon.swift macos/Artwork/LabHub.png macos/Artwork/LabHub-Dark.png "$package/macos/Artwork/"
  cp macos/Artwork/MenuBarWave.svg "$package/macos/Artwork/"
  cp -R macos/LabHubIcon.icon "$package/macos/"
  cp -R macos/en.lproj macos/zh-Hans.lproj "$package/macos/"
  mkdir -p "$package/macos/DeviceIcons"
  cp macos/DeviceIcons/*.svg "$package/macos/DeviceIcons/"
  if [[ $os == windows ]]; then
    cp scripts/install-service.ps1 "$package/scripts/"
    python3 - "$stage" "$name" "$root/dist/$name.zip" <<'PY'
import pathlib, sys, zipfile
base, name, output = pathlib.Path(sys.argv[1]), sys.argv[2], sys.argv[3]
with zipfile.ZipFile(output, 'w', compression=zipfile.ZIP_DEFLATED) as archive:
    for path in sorted((base / name).rglob('*')):
        if path.is_file():
            archive.write(path, path.relative_to(base))
PY
  else
    cp scripts/install-service.sh "$package/scripts/"
    chmod 755 "$package/labhub" "$package/scripts/install-service.sh"
    tar -C "$stage" -czf "dist/$name.tar.gz" "$name"
  fi
done
python3 - "$root/dist" "$version" <<'PY'
import hashlib, pathlib, sys
directory, version = pathlib.Path(sys.argv[1]), sys.argv[2]
files = sorted(p for p in directory.glob(f'labhub_{version}_*') if p.suffix in {'.gz', '.zip'})
output = directory / f'SHA256SUMS-{version}.txt'
output.write_text(''.join(f'{hashlib.sha256(p.read_bytes()).hexdigest()}  {p.name}\n' for p in files))
print(f'Created {len(files)} archives and {output.name} in {directory}')
PY
