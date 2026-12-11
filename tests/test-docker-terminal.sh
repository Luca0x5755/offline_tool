#!/usr/bin/env bash
# shellcheck source-path=SCRIPTDIR source-path=SCRIPTDIR/.. disable=SC2031
# SC2031：$T 由 run_tests 在每個測試的子 shell 內設定，測試本身就跑在那個子 shell 裡。
# docker.sh 的終端機路徑：以 DOCKER_LIB=1 載入、把 _is_tty 換成「有終端機」，餵 stdin 當操作者。
# 執行：bash tests/test-docker-terminal.sh（Linux／WSL）
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/assert.sh"
. "$TESTS_DIR/stubs.sh"

# as_operator 輸入 子命令 參數...：在子 shell 載入腳本並以終端機身分執行；結果放在 RC、ERR。
as_operator() {
  local input=$1
  shift
  (
    # shellcheck disable=SC2034 # docker.sh 讀它決定不跑 main
    DOCKER_LIB=1
    # shellcheck source=docker.sh
    . "$REPO/docker.sh"
    # shellcheck disable=SC2329 # 覆寫 ops-lib 的探針，由 ops-lib 呼叫
    _is_tty() { true; }
    color_init
    run_command "$@"
  ) <<<"$input" >"$T/out" 2>"$T/err"
  RC=$?
  ERR="$(cat "$T/err")"
}

test_install_prompt_defaults_to_dist_bundle_for_this_release() {
  make_stubs noble
  as_operator "" install --dry-run
  assert_contains "$ERR" "[$REPO/dist/docker-offline-noble-amd64.tar.gz]"
}

test_install_reasks_when_operator_gives_bundle_of_other_release() {
  make_stubs noble
  make_bundle "$T/docker-offline-jammy-amd64.tar.gz"
  make_bundle "$T/docker-offline-noble-amd64.tar.gz"
  as_operator "$T/docker-offline-jammy-amd64.tar.gz
$T/docker-offline-noble-amd64.tar.gz" install --dry-run
  assert_eq 0 "$RC" "結束碼；stderr：$ERR"
  assert_contains "$ERR" "離線包是 jammy-amd64 的，本機是 noble-amd64"
}

test_build_prompt_defaults_to_dist_bundle_for_this_release() {
  make_stubs jammy
  as_operator "" build --dry-run
  assert_contains "$ERR" "[$REPO/dist/docker-offline-jammy-amd64.tar.gz]"
}

run_tests
