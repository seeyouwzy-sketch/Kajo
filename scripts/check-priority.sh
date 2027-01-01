#!/bin/zsh
# Compile the actual readers, monitor and projection, then run isolated fixtures.
# No app launch, remote services, real accounts, or installed data are required.
set -euo pipefail
cd "${0:A:h:h}/src/GlowRailLab"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/Kajo-priority.XXXXXXXX")
tmp=${tmp:A}
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/runtime/home" "$tmp/runtime/tmp"
cases=(storage recovery corrupt optional workbuddy codex zcode antigravity suspect isolate
       official enhancement receipt history lock monitor parallel-waits storm local-archive
       local-missing wire-conflict join supersede managers same-type zero-wire zcode-missing busy interrupt short-hook
       codex-items codex-recheck codex-preflight codex-active codex-preview)
if (( $# )); then cases=("$@"); fi
xcrun swiftc -whole-module-optimization -swift-version 5 -target arm64-apple-macosx14.0 \
  -module-name KajoPriorityChecks -D KAJO_PRIORITY_CHECKS src/**/*.swift PriorityChecks/*.swift -o "$tmp/Check"
policy='(version 1)(allow default)(deny network*)
(deny file-write* (require-all (require-not (subpath (param "AREA"))) (require-not (literal "/dev/null"))))
(deny file-read* (require-all (subpath (param "REALHOME")) (require-not (subpath (param "AREA")))))'
realhome="$HOME"
rc=0
for scenario in "${cases[@]}"; do
  KAJO_TEST_ROOT="$tmp/runtime" TMPDIR="$tmp/runtime/tmp/" CODEX_HOME="$tmp/runtime/home/.fixture-codex" \
  HOME="$tmp/runtime/home" CFFIXED_USER_HOME="$tmp/runtime/home" \
    /usr/bin/sandbox-exec -D AREA="$tmp" -D REALHOME="$realhome" -p "$policy" \
      "$tmp/Check" --offline --priority-check "$scenario" || {
        echo "FAILED $scenario ($?)" >&2
        rc=1
      }
done
exit "$rc"
