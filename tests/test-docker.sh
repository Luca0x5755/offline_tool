#!/usr/bin/env bash
# shellcheck source-path=SCRIPTDIR source-path=SCRIPTDIR/.. disable=SC2031
# SC2031：$T 由 run_tests 在每個測試的子 shell 內設定，測試本身就跑在那個子 shell 裡。
# docker.sh 的行程層級測試：在 PATH 前放假指令，只看結束碼、輸出與假指令的呼叫紀錄。
# 執行：bash tests/test-docker.sh（Linux／WSL）
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/assert.sh"
. "$TESTS_DIR/stubs.sh"

# docker 參數...：無終端機執行 docker.sh；結果放在 RC、OUT、ERR。
docker() {
  "$REPO/docker.sh" "$@" </dev/null >"$T/out" 2>"$T/err"
  RC=$?
  OUT="$(cat "$T/out")"
  ERR="$(cat "$T/err")"
}

test_build_writes_bundle_named_after_release() {
  make_stubs noble
  docker build --tar "$T/dist/docker-offline-noble-amd64.tar.gz"
  assert_eq 0 "$RC" "結束碼；stderr：$ERR"
  assert_file "$T/dist/docker-offline-noble-amd64.tar.gz"
}

test_build_bundle_holds_real_packages_only() {
  make_stubs noble
  docker build --tar "$T/docker-offline-noble-amd64.tar.gz"
  assert_eq "containerd_1.0_amd64.deb
docker-compose-v2_1.0_amd64.deb
docker.io_1.0_amd64.deb" "$(tar tzf "$T/docker-offline-noble-amd64.tar.gz" | LC_ALL=C sort)"
}

test_build_rejects_bundle_name_without_release() {
  make_stubs noble
  docker build --tar "$T/docker.tar.gz"
  assert_eq 2 "$RC"
  assert_contains "$ERR" "docker-offline-noble-amd64.tar.gz"
  assert_no_file "$T/docker.tar.gz"
}

test_build_without_tar_and_terminal_exits_2() {
  make_stubs noble
  docker build
  assert_eq 2 "$RC"
  assert_contains "$ERR" "--tar"
  assert_not_contains "$(cat "$CALLS")" "apt-get download"
}

test_build_honours_env_var_for_tar() {
  make_stubs noble
  DOCKER_OFFLINE_TAR="$T/docker-offline-noble-amd64.tar.gz" docker build
  assert_eq 0 "$RC" "結束碼；stderr：$ERR"
  assert_file "$T/docker-offline-noble-amd64.tar.gz"
}

test_build_dry_run_downloads_and_writes_nothing() {
  make_stubs noble
  docker build --dry-run --tar "$T/docker-offline-noble-amd64.tar.gz"
  assert_eq 0 "$RC" "結束碼；stderr：$ERR"
  assert_no_file "$T/docker-offline-noble-amd64.tar.gz"
  assert_not_contains "$(cat "$CALLS")" "apt-get download"
  assert_contains "$OUT" "+ download_debs"
}

test_build_fails_when_dependency_resolution_fails() {
  make_stubs noble
  FAKE_APTCACHE_FAIL=1 docker build --tar "$T/docker-offline-noble-amd64.tar.gz"
  assert_eq 1 "$RC"
  assert_contains "$ERR" "[FAIL] 解析相依"
  assert_no_file "$T/docker-offline-noble-amd64.tar.gz"
}

test_install_installs_debs_then_enables_docker() {
  make_stubs noble
  make_bundle "$T/docker-offline-noble-amd64.tar.gz"
  docker install -y --tar "$T/docker-offline-noble-amd64.tar.gz"
  assert_eq 0 "$RC" "結束碼；stderr：$ERR"
  assert_contains "$(cat "$CALLS")" "dpkg -i"
  assert_contains "$(cat "$CALLS")" "containerd_1.0_amd64.deb"
  assert_contains "$(cat "$CALLS")" "systemctl enable --now docker"
}

test_install_without_y_and_terminal_exits_2_before_dpkg() {
  make_stubs noble
  make_bundle "$T/docker-offline-noble-amd64.tar.gz"
  docker install --tar "$T/docker-offline-noble-amd64.tar.gz"
  assert_eq 2 "$RC"
  assert_contains "$ERR" "-y"
  assert_not_contains "$(cat "$CALLS")" "dpkg -i"
}

test_install_refuses_bundle_from_other_release() {
  make_stubs noble
  make_bundle "$T/docker-offline-jammy-amd64.tar.gz"
  docker install -y --tar "$T/docker-offline-jammy-amd64.tar.gz"
  assert_eq 2 "$RC"
  assert_contains "$ERR" "jammy-amd64"
  assert_contains "$ERR" "noble-amd64"
  assert_not_contains "$(cat "$CALLS")" "dpkg -i"
}

test_install_refuses_bundle_from_other_arch() {
  make_stubs noble
  make_bundle "$T/docker-offline-noble-arm64.tar.gz"
  docker install -y --tar "$T/docker-offline-noble-arm64.tar.gz"
  assert_eq 2 "$RC"
  assert_not_contains "$(cat "$CALLS")" "dpkg -i"
}

test_install_refuses_bundle_name_without_release() {
  make_stubs noble
  make_bundle "$T/docker.tar.gz"
  docker install -y --tar "$T/docker.tar.gz"
  assert_eq 2 "$RC"
  assert_contains "$ERR" "docker-offline-noble-amd64.tar.gz"
  assert_not_contains "$(cat "$CALLS")" "dpkg -i"
}

test_install_dry_run_needs_no_y_and_changes_nothing() {
  make_stubs noble
  make_bundle "$T/docker-offline-noble-amd64.tar.gz"
  docker install --dry-run --tar "$T/docker-offline-noble-amd64.tar.gz"
  assert_eq 0 "$RC" "結束碼；stderr：$ERR"
  assert_contains "$OUT" "dpkg -i"
  assert_not_contains "$(cat "$CALLS")" "dpkg -i"
  assert_not_contains "$(cat "$CALLS")" "systemctl"
}

test_install_stops_before_enabling_when_dpkg_fails() {
  make_stubs noble
  make_bundle "$T/docker-offline-noble-amd64.tar.gz"
  FAKE_DPKG_RC=1 docker install -y --tar "$T/docker-offline-noble-amd64.tar.gz"
  assert_eq 1 "$RC"
  assert_contains "$ERR" "[FAIL] dpkg -i"
  assert_not_contains "$(cat "$CALLS")" "systemctl"
}

test_install_warns_but_succeeds_when_service_does_not_start() {
  make_stubs noble
  make_bundle "$T/docker-offline-noble-amd64.tar.gz"
  FAKE_SYSTEMCTL_RC=1 docker install -y --tar "$T/docker-offline-noble-amd64.tar.gz"
  assert_eq 0 "$RC"
  assert_contains "$ERR" "[WARN] docker 服務沒有啟動"
}

test_install_refuses_unsafe_bundle_before_dpkg() {
  make_stubs noble
  mkdir -p "$T/src/sub"
  touch "$T/src/sub/evil.deb"
  tar czf "$T/docker-offline-noble-amd64.tar.gz" -C "$T/src" sub/evil.deb
  docker install -y --tar "$T/docker-offline-noble-amd64.tar.gz"
  assert_eq 1 "$RC"
  assert_contains "$ERR" "無法安全解開"
  assert_not_contains "$(cat "$CALLS")" "dpkg -i"
}

test_help_exits_0_without_terminal() {
  make_stubs noble
  docker --help
  assert_eq 0 "$RC"
  assert_contains "$OUT" "用法：docker.sh"
}

test_no_subcommand_without_terminal_exits_2() {
  make_stubs noble
  docker
  assert_eq 2 "$RC"
}

test_unknown_option_and_subcommand_exit_2() {
  make_stubs noble
  docker --bogus
  assert_eq 2 "$RC" "未知選項"
  docker bogus
  assert_eq 2 "$RC" "未知子命令"
  docker build --bogus
  assert_eq 2 "$RC" "build 未知參數"
  docker install --bogus
  assert_eq 2 "$RC" "install 未知參數"
}

# 標籤是給操作者看的承諾：build 要連網、install 要提權，其餘沒有。
test_subcommand_tags_are_pinned() {
  make_stubs noble
  docker --help
  assert_eq "build [連網]
install [提權]" "$(sed -n 's/^  \([a-z][a-z-]*\) *\(\[[^]]*\]\).*/\1 \2/p' <<<"$OUT")"
}

# 整個 repo 常用 USB 帶，路徑可能含空白或中文。
test_build_accepts_path_with_space_and_cjk() {
  make_stubs noble
  docker build --tar "$T/USB 碟/docker-offline-noble-amd64.tar.gz"
  assert_eq 0 "$RC" "結束碼；stderr：$ERR"
  assert_file "$T/USB 碟/docker-offline-noble-amd64.tar.gz"
}

test_install_accepts_path_with_space_and_cjk() {
  make_stubs noble
  mkdir -p "$T/USB 碟"
  make_bundle "$T/USB 碟/docker-offline-noble-amd64.tar.gz"
  docker install -y --tar "$T/USB 碟/docker-offline-noble-amd64.tar.gz"
  assert_eq 0 "$RC" "結束碼；stderr：$ERR"
  assert_contains "$(cat "$CALLS")" "dpkg -i"
}

test_install_help_is_not_blocked_by_elevation() {
  make_stubs noble
  FAKE_SUDO_DENY=1 docker install --help
  assert_eq 0 "$RC" "結束碼；stderr：$ERR"
  assert_contains "$OUT" "用法：docker.sh"
}

test_install_without_tar_and_terminal_exits_2() {
  make_stubs noble
  docker install -y
  assert_eq 2 "$RC"
  assert_contains "$ERR" "--tar"
  assert_not_contains "$(cat "$CALLS")" "dpkg -i"
}

test_install_honours_env_var_for_tar() {
  make_stubs noble
  make_bundle "$T/docker-offline-noble-amd64.tar.gz"
  DOCKER_OFFLINE_TAR="$T/docker-offline-noble-amd64.tar.gz" docker install -y
  assert_eq 0 "$RC" "結束碼；stderr：$ERR"
  assert_contains "$(cat "$CALLS")" "dpkg -i"
}

run_tests
