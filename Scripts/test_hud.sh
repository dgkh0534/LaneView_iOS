#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
swiftc Shared/HUDPolicy.swift LaneView/SigningExpiry.swift LaneView/Geometry.swift LaneView/ADASTracker.swift Tests/HUD/main.swift -o "$tmp/hud-test"
"$tmp/hud-test"
