#!/usr/bin/env bash
# 測試共用：極簡斷言與執行器。各測試檔 source 本檔，定義 test_* 函式，最後呼叫 run_tests。
# 每個測試在自己的子 shell 與暫存目錄 $T 裡跑，互不共用狀態。

TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC2034 # 給 source 本檔的測試用
REPO="$(dirname "$TESTS_DIR")"

# 失敗直接 exit：測試在 if 條件裡的子 shell 執行，set -e 在那裡無效。
_t_fail() { printf '    %s\n' "$@" >&2; exit 1; }

assert_eq() { # assert_eq 期望 實際 [說明]
  [[ "$1" == "$2" ]] || _t_fail "${3:-值不符}" "期望：$1" "實際：$2"
}

assert_contains() { # assert_contains 全文 片段 [說明]
  [[ "$1" == *"$2"* ]] || _t_fail "${3:-找不到片段}" "片段：$2" "全文：$1"
}

assert_not_contains() { # assert_not_contains 全文 片段 [說明]
  [[ "$1" != *"$2"* ]] || _t_fail "${3:-不該出現的片段}" "片段：$2" "全文：$1"
}

assert_file() { [[ -f "$1" ]] || _t_fail "找不到檔案：$1"; }
assert_no_file() { [[ ! -e "$1" ]] || _t_fail "不該存在：$1"; }

# run_tests：依名稱字母順序跑所有 test_* 函式；任一失敗結束碼 1。
run_tests() {
  local fn n=0 bad=0
  while read -r _ _ fn; do
    [[ "$fn" == test_* ]] || continue
    n=$((n + 1))
    if (
      T="$(mktemp -d)"
      trap 'rm -rf "$T"' EXIT
      set -e
      "$fn"
    ); then
      printf 'ok   %s\n' "$fn"
    else
      printf 'FAIL %s\n' "$fn"
      bad=$((bad + 1))
    fi
  done < <(declare -F)
  printf '%d 個測試，%d 個失敗\n' "$n" "$bad"
  ((bad == 0))
}
