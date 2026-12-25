#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BIN="${TMPDIR:-/tmp}/igdl-core-regressions-$$"
trap 'rm -f "$BIN"' EXIT
swiftc "$ROOT/IGDL/Models.swift" "$ROOT/IGDL/Extract.swift" \
  "$ROOT/Tests/CoreRegression.swift" -o "$BIN"
"$BIN"
