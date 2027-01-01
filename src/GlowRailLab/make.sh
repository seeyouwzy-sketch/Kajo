#!/bin/sh
set -eu
cd "$(dirname "$0")"
out=${1:-TextFlow}
notices=${2:-}
set -- -swift-version 5 -target arm64-apple-macosx14.0 -module-name Kajo
# Static zstd support for older Codex records whose originator exists only in .zst.
zstd_linked=0
if command -v zstd >/dev/null; then
  prefix=$(dirname "$(dirname "$(realpath "$(command -v zstd)")")")
  if [ -f "$prefix/lib/libzstd.a" ] && [ -f "$prefix/include/zstd.h" ] && [ -f "$prefix/LICENSE" ]; then
    set -- "$@" -D KAJO_ZSTD -import-objc-header "$prefix/include/zstd.h" "$prefix/lib/libzstd.a"
    if [ -n "$notices" ]; then cp "$prefix/LICENSE" "$notices/Zstandard-LICENSE.txt"; fi
    zstd_linked=1
  fi
fi
if [ "${KAJO_REQUIRE_ZSTD:-0}" = "1" ] && [ "$zstd_linked" -ne 1 ]; then
  echo "ERROR: KAJO_REQUIRE_ZSTD=1 but static libzstd.a / zstd.h / LICENSE were not found." >&2
  exit 1
fi
# package.sh and the offline check invoke this script with sh.
# zsh expands recursive globs while preserving spaces in paths.
/bin/zsh -c 'exec xcrun swiftc "$@" src/**/*.swift' kajo "$@" -o "$out"
