#!/usr/bin/env bash
# shellcheck source-path=SCRIPTDIR source-path=SCRIPTDIR/.. disable=SC2031
# packages/*.sh（套件定義檔）的行程層級測試：ADR 0002 的約定——只被入口腳本 source、被直接執行時拒絕、
# source 之後只多出約定的變數與 post_install。
# 執行：bash tests/test-packages.sh（Linux／WSL）
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/assert.sh"
. "$TESTS_DIR/stubs.sh"

test_docker_definition_refuses_to_run_directly_and_points_to_the_entry_script() {
  local err rc=0
  err=$("$REPO/packages/docker.sh" 2>&1 >/dev/null </dev/null) || rc=$?
  assert_eq 2 "$rc" "直接執行的結束碼"
  assert_contains "$err" "offline-pkg.sh" "要說明改經入口腳本"
}

test_docker_definition_refuses_even_with_arguments_or_via_bash() {
  local rc=0
  bash "$REPO/packages/docker.sh" build >/dev/null 2>&1 || rc=$?
  assert_eq 2 "$rc"
}

# 在乾淨子 shell 比對 source 前後新增的變數名與函式名（PIPESTATUS 是 shell 自己在管線後多出來的，不算）。
sourced_additions() {
  bash -c '
    names() { declare -p | sed -n "s/^declare -[^ ]* \([A-Za-z_][A-Za-z0-9_]*\)=.*/\1/p" | grep -v "^PIPESTATUS$" | LC_ALL=C sort; }
    names >"$1/vars.before"
    declare -F | sed "s/^declare -f //" | LC_ALL=C sort >"$1/funcs.before"
    . "$2"
    names >"$1/vars.after"
    declare -F | sed "s/^declare -f //" | LC_ALL=C sort >"$1/funcs.after"
  ' _ "$T" "$1" >"$T/source.out" 2>&1 || return 1
  ADDED_VARS=$(comm -13 "$T/vars.before" "$T/vars.after")
  ADDED_FUNCS=$(comm -13 "$T/funcs.before" "$T/funcs.after")
}

test_sourcing_docker_definition_prints_nothing() {
  sourced_additions "$REPO/packages/docker.sh" || _t_fail "source 失敗"
  assert_eq "" "$(cat "$T/source.out")" "source 時不該印任何東西"
}

test_sourcing_docker_definition_defines_only_the_contract() {
  sourced_additions "$REPO/packages/docker.sh" || _t_fail "source 失敗"
  assert_eq "INTERRUPTS_SERVICE
PKG_INTERRUPT_NOTE
PKG_PACKAGES
PKG_REPO_COMPONENT
PKG_REPO_KEY_FPR
PKG_REPO_KEY_URL
PKG_REPO_URL
PKG_SERVICE_NAME" "$ADDED_VARS" "新增的變數"
  assert_eq "post_install" "$ADDED_FUNCS" "新增的函式"
}

test_docker_definition_declares_upstream_source_and_the_five_docker_packages() {
  local got
  got=$(bash -c '. "$1"; printf "%s\n" "$PKG_REPO_URL" "$PKG_REPO_KEY_URL" "$PKG_REPO_KEY_FPR" "$PKG_REPO_COMPONENT" "${PKG_PACKAGES[@]}"' _ "$REPO/packages/docker.sh")
  assert_eq "https://download.docker.com/linux/ubuntu
https://download.docker.com/linux/ubuntu/gpg
9DC858229FC7DD38854AE2D88D81803C0EBFCD88
stable
docker-ce
docker-ce-cli
containerd.io
docker-buildx-plugin
docker-compose-plugin" "$got"
}

# 載入入口腳本（測試接縫）與定義檔，在同一個 shell 呼叫 post_install；印出回傳值與「還活著」。
# 要在 make_stubs 之後呼叫：PATH 前面只有假的 systemctl、sudo，碰不到真系統。
post_install_in_entry_shell() { # post_install_in_entry_shell 參數... 例：0 0（呼叫兩次，第一次 dry=0）
  OFFLINE_PKG_LIB=1 bash -c '
    . "$1/offline-pkg.sh"; . "$1/packages/docker.sh"; shift
    for dry in "$@"; do if post_install "$dry"; then echo rc=0; else echo "rc=$?"; fi; done
    echo alive' _ "$REPO" "$@" 2>&1 </dev/null
}

test_docker_post_install_enables_and_starts_the_docker_service() {
  make_stubs noble
  [[ "$(command -v systemctl)" == "$T/bin/systemctl" ]] || _t_fail "測試碰得到真的 systemctl"
  post_install_in_entry_shell 0 >/dev/null
  assert_contains "$(cat "$CALLS")" "systemctl enable --now docker"
}

test_docker_post_install_rerun_gives_the_same_result() {
  make_stubs noble
  local out
  out=$(post_install_in_entry_shell 0 0)
  assert_contains "$out" "rc=0
" "第一次"
  assert_eq "rc=0
rc=0
alive" "$(grep -v '^+ ' <<<"$out")" "兩次都成功"
  assert_eq 2 "$(grep -c '^systemctl enable --now docker$' "$CALLS")" "兩次都送出同一個指令"
}

test_docker_post_install_reports_failure_by_return_value_without_exiting() {
  make_stubs noble
  local out
  out=$(FAKE_SYSTEMCTL_RC=1 post_install_in_entry_shell 0)
  assert_contains "$out" "rc=1"
  assert_contains "$out" "alive" "失敗不能 exit 掉呼叫它的 shell"
}

test_docker_post_install_dry_run_only_prints_the_command() {
  make_stubs noble
  local out
  out=$(post_install_in_entry_shell 1)
  assert_contains "$out" "systemctl enable --now docker"
  assert_contains "$out" "rc=0"
  assert_not_contains "$(cat "$CALLS")" "systemctl"
  assert_not_contains "$(cat "$CALLS")" "sudo"
}

test_docker_definition_declares_that_upgrading_it_interrupts_the_docker_service() {
  local got
  got=$(bash -c '. "$1"; printf "%s\n" "$INTERRUPTS_SERVICE" "$PKG_SERVICE_NAME" "$PKG_INTERRUPT_NOTE"' _ "$REPO/packages/docker.sh")
  assert_eq "1
docker
執行中的容器會停止" "$got"
}

test_shipped_docker_set_lists_exactly_the_packages_the_definition_owns() {
  local got
  got=$(grep -v '^[[:space:]]*\(#\|$\)' "$REPO/sets/docker.list" | sed 's/=.*//')
  assert_eq "docker-ce
docker-ce-cli
containerd.io
docker-buildx-plugin
docker-compose-plugin" "$got" "sets/docker.list 的套件（literal；定義檔的 PKG_PACKAGES 由上一則測試釘住）"
}

run_tests
