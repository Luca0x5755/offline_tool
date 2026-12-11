#!/usr/bin/env bash
# 跑全部測試（Linux／WSL）：bash tests/run.sh [測試檔...]
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 2
rc=0
(($#)) || set -- tests/test-*.sh tests/*/test-*.sh
for f in "$@"; do
  printf '== %s\n' "$f"
  bash "$f" || rc=1
done
exit "$rc"
