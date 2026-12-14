#!/usr/bin/env bash
# shellcheck source-path=SCRIPTDIR source-path=SCRIPTDIR/.. disable=SC2031
# packages/*.sh（套件定義檔）的行程層級測試：ADR 0002 的約定——只被入口腳本 source、被直接執行時拒絕、
# source 之後只多出約定的變數與 post_install。
# 執行：bash tests/test-packages.sh（Linux／WSL）
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/assert.sh"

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
  assert_eq "PKG_PACKAGES
PKG_REPO_COMPONENT
PKG_REPO_KEY_FPR
PKG_REPO_KEY_URL
PKG_REPO_URL" "$ADDED_VARS" "新增的變數"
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

test_docker_post_install_is_a_stub_that_succeeds_without_side_effects() {
  local out
  out=$(bash -c '. "$1"; post_install 1; echo "rc=$?"' _ "$REPO/packages/docker.sh" 2>&1)
  assert_eq "rc=0" "$out"
}

run_tests
