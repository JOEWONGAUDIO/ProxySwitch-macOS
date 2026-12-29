#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."

case "${1:-all}" in
  all) architectures=(x86_64 arm64) ;;
  x86_64|arm64) architectures=("$1") ;;
  *) printf 'Usage: %s [all|x86_64|arm64]\n' "$0" >&2; exit 2 ;;
esac

bash native/macos/prepare-runtime.sh "${1:-all}"
mkdir -p build/native/macos
tmp="$(mktemp -d "$PWD/build/native/macos/.build.XXXXXXXX")"
trap 'rm -r "$tmp"' EXIT
iconset="$tmp/AppIcon.iconset"
mkdir "$iconset"
for size in 16 32 128 256 512; do
  cp "assets/icons/macos/app_icon_${size}.png" "$iconset/icon_${size}x${size}.png"
  sips -z "$((size * 2))" "$((size * 2))" assets/images/proxy_switch_logo.png \
    --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o "$tmp/AppIcon.icns"

for architecture in "${architectures[@]}"; do
  output="$PWD/build/native/macos/$architecture"
  app="$tmp/$architecture/Proxy Switch.app"
  target="$architecture-apple-macosx13.0"
  helper="$app/Contents/Helpers/ProxySwitchTun"
  engine="$app/Contents/Resources/sing-box.bin"
  mkdir -p "$output" "$app/Contents/"{MacOS,Helpers,Resources/Licenses}

  # The Intel release is unsigned. Seal the original engine bytes as a
  # non-executable resource and sign our standalone helper before pinning it.
  install -m 644 "build/runtime/$architecture/sing-box" "$engine"
  cp build/runtime/sing-box-LICENSE.txt third_party/{GPL-3.0,THIRD-PARTY-NOTICES}.txt \
    "$app/Contents/Resources/Licenses/"
  xcrun swiftc -O -target "$target" native/macos/TunPolicy.swift native/macos/helper/main.swift -o "$helper"
  codesign --force --sign - "$helper"
  helperHash="$(shasum -a 256 "$helper" | cut -d' ' -f1)"
  engineHash="$(shasum -a 256 "$engine" | cut -d' ' -f1)"
  pins="$tmp/$architecture/RuntimePins.swift"
  cat > "$pins" <<SWIFT
enum RuntimePins {
    static let helper = "$helperHash"
    static let engine = "$engineHash"
    static let minimumOS = 13
}
SWIFT
  xcrun swiftc -parse-as-library -O -target "$target" -D TUN_PACKAGED \
    native/macos/*.swift "$pins" -o "$app/Contents/MacOS/ProxySwitch"
  cp native/{strings,languages}.json "$app/Contents/Resources/"
  cp assets/images/proxy_switch_logo.png "$app/Contents/Resources/logo.png"
  cp assets/tray/*Template.png "$tmp/AppIcon.icns" "$app/Contents/Resources/"
  cp native/macos/Info.plist "$app/Contents/Info.plist"
  codesign --force --sign - "$app"
  codesign --verify --strict --deep "$app"
  for executable in "$app/Contents/MacOS/ProxySwitch" "$helper" "$engine"; do
    [[ "$(xcrun lipo "$executable" -archs)" == "$architecture" ]]
  done
  [[ "$(shasum -a 256 "$helper" | cut -d' ' -f1)" == "$helperHash" ]]
  cmp "$engine" "build/runtime/$architecture/sing-box"
  if [[ -e "$output/Proxy Switch.app" ]]; then
    mv "$output/Proxy Switch.app" "$tmp/$architecture/previous.app"
  fi
  mv "$app" "$output/"
  printf '%s\n' "$output/Proxy Switch.app"
done
