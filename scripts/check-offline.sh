#!/bin/zsh
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/session-sidebar-check.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
cd "$root"
cd src/GlowRailLab
[[ -s panel.html ]]
marks=(marks/*.png)
expected=(antigravity codex kimi kimi-dark minimax trae workbuddy
          card-antigravity card-codex card-grok card-kimi card-minimax card-trae card-workbuddy card-zcode)
[[ ${#marks} -eq ${#expected} ]]
for name in "${expected[@]}"; do [[ -s "marks/$name.png" ]]; done
sh make.sh "$tmp/TextFlow"
"$tmp/TextFlow" --offline
