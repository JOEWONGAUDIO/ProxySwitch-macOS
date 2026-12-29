#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
tmp="$(mktemp -d)"
trap 'rm -r "$tmp"' EXIT
xcrun swiftc -typecheck native/macos/TunPolicy.swift native/macos/helper/main.swift
xcrun swiftc -D ROUTE_TESTS -parse-as-library native/macos/*.swift native/macos/tests/*.swift -o "$tmp/tests"
"$tmp/tests"
