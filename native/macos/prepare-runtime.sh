#!/bin/bash
# Cache only verified build inputs. No TUN process is started here.
set -euo pipefail
cd "$(dirname "$0")/../.."

version=1.14.12
base="sing-box-$version"
cache="$PWD/build/runtime"
sourceZip="$cache/$base-source.zip"
case "${1:-all}" in
  all) architectures=(x86_64 arm64) ;;
  x86_64|arm64) architectures=("$1") ;;
  *) printf 'Usage: %s [all|x86_64|arm64]\n' "$0" >&2; exit 2 ;;
esac

mkdir -p "$cache"
tmp="$(mktemp -d "$cache/.prepare.XXXXXXXX")"
trap 'rm -rf "$tmp"' EXIT

matches() {
  [[ -f "$1" && ! -L "$1" && "$(shasum -a 256 "$1" | cut -d' ' -f1)" == "$2" ]]
}

fetch() {
  local path="$1" hash="$2" url="$3" override="$4"
  if [[ -n "$override" ]]; then
    cp "$override" "$tmp/input"
  elif matches "$path" "$hash"; then
    return
  else
    curl -fsSL --retry 3 --proto '=https' --proto-redir '=https' "$url" -o "$tmp/input"
  fi
  matches "$tmp/input" "$hash" || { echo "SHA-256 mismatch: $url" >&2; exit 1; }
  mv -f "$tmp/input" "$path"
}

fetch "$sourceZip" 3683479005465a4a7d0ac4bc4cea1ef0ca740721737897fc826d6ea6b92a4ce5 \
  "https://github.com/SagerNet/sing-box/archive/refs/tags/v$version.zip" "${SING_BOX_SOURCE:-}"
unzip -p "$sourceZip" "$base/LICENSE" > "$tmp/license"
matches "$tmp/license" 650d5e3b99a446fb38e820fa87a49562e0c79eab868fff58618ac487a58e554c
mv -f "$tmp/license" "$cache/sing-box-LICENSE.txt"

# The standard Darwin releases target macOS 26. Use the compatible Intel
# build and build the ARM variant from the same pinned, unmodified source.
build_arm64() {
  if ! command -v go >/dev/null; then
    echo 'Building the Apple silicon TUN engine requires Go 1.26.12 (or Go 1.21+ with toolchain downloads enabled).' >&2
    exit 1
  fi
  unzip -q "$sourceZip" -d "$tmp"
  (
    cd "$tmp/$base"
    export GOENV=off GOWORK=off GOFLAGS= GOEXPERIMENT= GOTOOLCHAIN=go1.26.12
    export GOOS=darwin GOARCH=arm64 GOARM64=v8.0 CGO_ENABLED=0
    go build -buildvcs=false -mod=readonly -trimpath \
      -ldflags="-s -w -buildid= -X github.com/sagernet/sing-box/constant.Version=$version" \
      -tags with_gvisor -o "$tmp/engine" ./cmd/sing-box
  )
}

for arch in "${architectures[@]}"; do
  out="$cache/$arch"
  mkdir -p "$out"
  if [[ "$arch" == x86_64 ]]; then
    hash=01dacc97c2f014a2449fc681e73603f077ce9f2fbd3c4a42f73d17969b119d3b
    intel="$base-darwin-amd64-legacy-macos-10.13"
    if ! matches "$out/sing-box" "$hash" || [[ -n "${SING_BOX_ARCHIVE:-}" ]]; then
      fetch "$cache/$intel.tar.gz" 193c4276e7c84ade78f37ccbf4b98f312aaed3809c72b5613b6ee26ff71ef124 \
        "https://github.com/SagerNet/sing-box/releases/download/v$version/$intel.tar.gz" "${SING_BOX_ARCHIVE:-}"
      tar -xOzf "$cache/$intel.tar.gz" "$intel/sing-box" > "$tmp/engine"
    fi
  else
    hash=c2109a51d7e7b957d53c4cea56b0c073037a87468b91ccd96caeb1b71bdcfce8
    if ! matches "$out/sing-box" "$hash"; then build_arm64; fi
  fi
  if [[ -f "$tmp/engine" ]]; then
    matches "$tmp/engine" "$hash" || { echo "Unexpected $arch sing-box build." >&2; exit 1; }
    chmod 755 "$tmp/engine"
    mv -f "$tmp/engine" "$out/sing-box"
  fi
  matches "$out/sing-box" "$hash"
  [[ "$(xcrun lipo "$out/sing-box" -archs)" == "$arch" ]]
  if [[ "$arch" == arm64 ]]; then codesign --verify --strict "$out/sing-box"; fi
done
