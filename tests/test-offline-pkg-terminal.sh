#!/usr/bin/env bash
# shellcheck source-path=SCRIPTDIR source-path=SCRIPTDIR/.. disable=SC2031
# SC2031：$T 由 run_tests 在每個測試的子 shell 內設定，測試本身就跑在那個子 shell 裡。
# offline-pkg.sh 的終端機路徑：以 OFFLINE_PKG_LIB=1 載入複製到 $T/repo 的腳本、把 _is_tty 換成「有終端機」，
# 餵 stdin 當操作者（手法同 tests/test-docker-terminal.sh，不是真的 pty）。
# 全程用假的 docker、apt-get、sudo、systemctl（make_stubs，PATH 最前）；dist/、sets/ 都在 $T/repo 副本裡，碰不到真的系統。
# 執行：bash tests/test-offline-pkg-terminal.sh（Linux／WSL）
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/assert.sh"
. "$TESTS_DIR/stubs.sh"

# as_operator 輸入 子命令 參數...：以終端機身分執行；輸入原樣餵進 stdin（要換行自己寫 $'1\n2\n'，空字串就是立刻 EOF）。
# 結果放在 RC、ERR；NO_COLOR=1 讓斷言不受色碼影響。
as_operator() {
  local input=$1
  shift
  printf '%s' "$input" >"$T/in"
  (
    # shellcheck disable=SC2034 # offline-pkg.sh 讀它決定不跑 main
    OFFLINE_PKG_LIB=1
    export NO_COLOR=1
    # shellcheck source=offline-pkg.sh
    . "$REPO_COPY/offline-pkg.sh"
    # shellcheck disable=SC2329 # 覆寫 ops-lib 的探針，由 ops-lib 呼叫
    _is_tty() { true; }
    color_init
    run_command "$@"
  ) <"$T/in" >"$T/out" 2>"$T/err"
  RC=$?
  ERR="$(cat "$T/err")"
}

# rerun [額外參數...]：把 ERR 最後一行繼續指令（→ offline-pkg.sh ...）原樣在無終端機下重跑；結果放在 RC2、ERR2。
rerun() {
  local line
  line=$(grep '^→ ' <<<"$ERR" | tail -n1)
  [[ -n "$line" ]] || _t_fail "ERR 裡沒有繼續指令" "$ERR"
  line=${line#→ offline-pkg.sh }
  # 測試用的路徑沒有空白，直接以空白切詞。
  # shellcheck disable=SC2086
  "$REPO_COPY/offline-pkg.sh" $line "$@" </dev/null >"$T/out2" 2>"$T/err2"
  RC2=$?
  ERR2="$(cat "$T/err2")"
}

# before 全文 片段甲 片段乙：甲、乙都在全文裡，而且甲先出現。
before() {
  [[ "$1" == *"$2"* && "$1" == *"$3"* ]] || _t_fail "找不到片段：$2 或 $3" "$1"
  local a=${1%%"$2"*} b=${1%%"$3"*}
  ((${#a} < ${#b})) || _t_fail "「$2」應該在「$3」之前" "$1"
}

BUNDLE=web-offline-noble-amd64.tar.gz

setup_two_sets() {
  setup_repo
  printf 'postgresql\n' >"$REPO_COPY/sets/db.list"
}

# ---- build ----

test_build_picks_set_and_release_from_numbered_menus() {
  make_stubs noble
  setup_two_sets
  as_operator $'2\n2\n' build
  assert_eq 0 "$RC" "stderr：$ERR"
  assert_contains "$ERR" "1) db"
  assert_contains "$ERR" "2) web"
  assert_contains "$ERR" "1) jammy"
  assert_contains "$ERR" "2) noble"
  assert_not_contains "$ERR" "web.list" "選單列的是檔名主幹"
  assert_contains "$(grep '^docker run' "$CALLS")" "ubuntu:noble bash /build.sh /out jq curl"
  assert_file "$REPO_COPY/dist/$BUNDLE"
}

test_build_menu_numbers_map_to_the_right_set_and_release() {
  make_stubs noble
  setup_two_sets
  as_operator $'1\n1\n' build
  assert_eq 0 "$RC" "stderr：$ERR"
  assert_contains "$(grep '^docker run' "$CALLS")" "ubuntu:jammy bash /build.sh /out postgresql"
  assert_file "$REPO_COPY/dist/db-offline-jammy-amd64.tar.gz"
}

test_build_with_one_flag_asks_only_for_the_other() {
  make_stubs noble
  setup_two_sets
  as_operator $'2\n' build --set web
  assert_eq 0 "$RC" "stderr：$ERR"
  assert_not_contains "$ERR" "製作離線包？" "給了 --set 就不再問套件組"
  assert_contains "$ERR" "離線主機是哪個 Ubuntu 版本"
}

test_build_unknown_flag_value_exits_2_even_on_a_terminal() {
  make_stubs noble
  setup_two_sets
  as_operator "" build --set nope --release noble
  assert_eq 2 "$RC"
  assert_contains "$ERR" "db"
  assert_contains "$ERR" "web"
  as_operator "" build --set web --release focal
  assert_eq 2 "$RC"
  assert_contains "$ERR" "jammy"
  assert_not_contains "$(cat "$CALLS")" "docker"
}

test_build_rejects_a_bad_flag_value_before_asking_for_the_other_one() {
  make_stubs noble
  setup_two_sets
  as_operator $'2\n' build --release focal
  assert_eq 2 "$RC"
  assert_contains "$ERR" "focal"
  assert_not_contains "$ERR" "輸入編號" "已知會被拒絕，就不要先問操作者"
  as_operator $'2\n' build --set nope
  assert_eq 2 "$RC"
  assert_not_contains "$ERR" "輸入編號"
}

test_build_q_at_the_set_menu_cancels_with_a_resume_command_and_no_docker() {
  make_stubs noble
  setup_two_sets
  as_operator $'q\n' build
  assert_eq 1 "$RC"
  assert_contains "$ERR" "已取消"
  assert_contains "$ERR" "→ offline-pkg.sh build"
  assert_not_contains "$(cat "$CALLS")" "docker"
}

test_build_q_at_the_release_menu_keeps_the_picked_set_in_the_resume_command() {
  make_stubs noble
  setup_two_sets
  as_operator $'2\nq\n' build
  assert_eq 1 "$RC"
  assert_contains "$ERR" "→ offline-pkg.sh build --set web"
  assert_not_contains "$ERR" "--release"
  assert_not_contains "$(cat "$CALLS")" "docker"
}

test_build_eof_at_the_release_menu_keeps_the_picked_set_in_the_resume_command() {
  make_stubs noble
  setup_two_sets
  as_operator $'2\n' build
  assert_eq 1 "$RC"
  assert_contains "$ERR" "→ offline-pkg.sh build --set web"
  assert_not_contains "$(cat "$CALLS")" "docker"
}

test_build_resume_command_after_a_failure_carries_both_picks_and_reruns_without_asking() {
  make_stubs noble
  setup_two_sets
  FAKE_DOCKER_INFO_FAIL=1 as_operator $'2\n2\n' build
  assert_eq 1 "$RC"
  assert_contains "$ERR" "→ offline-pkg.sh build --set web --release noble"
  assert_not_contains "$(grep '^→ ' <<<"$ERR")" " -y"
  : >"$CALLS"
  rerun
  assert_eq 0 "$RC2" "重跑的 stderr：$ERR2"
  assert_not_contains "$ERR2" "[y/N]"
  assert_not_contains "$ERR2" "輸入編號"
  assert_file "$REPO_COPY/dist/$BUNDLE"
}

# 舊離線包：12 MB、修改日期 2026-12-01。
make_old_bundle() {
  mkdir -p "$REPO_COPY/dist"
  truncate -s 12M "$REPO_COPY/dist/$BUNDLE"
  touch -d 2026-12-01 "$REPO_COPY/dist/$BUNDLE"
  OLD_SUM=$(sha256sum "$REPO_COPY/dist/$BUNDLE")
}

test_build_overwrite_prompt_shows_old_size_and_date_first_and_declining_keeps_the_file() {
  make_stubs noble
  setup_repo
  make_old_bundle
  as_operator $'n\n' build --set web --release noble
  assert_eq 1 "$RC"
  assert_contains "$ERR" "12 MB"
  before "$ERR" "12 MB" "覆寫？"
  before "$ERR" "2026-12-01" "覆寫？"
  assert_eq "$OLD_SUM" "$(sha256sum "$REPO_COPY/dist/$BUNDLE")"
  assert_not_contains "$(cat "$CALLS")" "docker" "提問之前、拒絕之後都不能呼叫 docker"
}

test_build_overwrite_prompt_defaults_to_no_on_enter_and_on_eof() {
  make_stubs noble
  setup_repo
  make_old_bundle
  as_operator $'\n' build --set web --release noble
  assert_eq 1 "$RC"
  as_operator "" build --set web --release noble
  assert_eq 1 "$RC"
  assert_eq "$OLD_SUM" "$(sha256sum "$REPO_COPY/dist/$BUNDLE")"
  assert_not_contains "$(cat "$CALLS")" "docker"
}

test_build_overwrite_accepting_replaces_the_old_bundle() {
  make_stubs noble
  setup_repo
  make_old_bundle
  as_operator $'y\n' build --set web --release noble
  assert_eq 0 "$RC" "stderr：$ERR"
  assert_contains "$(cat "$CALLS")" "docker run"
  [[ "$OLD_SUM" != "$(sha256sum "$REPO_COPY/dist/$BUNDLE")" ]] || _t_fail "舊離線包應該被換掉"
}

test_build_yes_on_a_terminal_skips_the_overwrite_prompt() {
  make_stubs noble
  setup_repo
  make_old_bundle
  as_operator "" build --set web --release noble -y
  assert_eq 0 "$RC" "stderr：$ERR"
  assert_not_contains "$ERR" "覆寫？"
}

test_build_asks_nothing_about_overwriting_when_no_old_bundle_exists() {
  make_stubs noble
  setup_repo
  as_operator "" build --set web --release noble
  assert_eq 0 "$RC" "stderr：$ERR"
  assert_not_contains "$ERR" "覆寫？"
}

# ---- install ----

# 本機版本代號與架構由 make_stubs noble 決定：$T/os-release 的 VERSION_CODENAME 加上假 dpkg 的 amd64。
make_dist_bundles() {
  mkdir -p "$REPO_COPY/dist"
  make_verified_bundle "$REPO_COPY/dist/web-offline-noble-amd64.tar.gz" a b
  make_verified_bundle "$REPO_COPY/dist/db-offline-noble-amd64.tar.gz" c
  make_verified_bundle "$REPO_COPY/dist/web-offline-jammy-amd64.tar.gz" j
  make_verified_bundle "$REPO_COPY/dist/web-offline-noble-arm64.tar.gz" r
  make_verified_bundle "$REPO_COPY/dist/notes.tar.gz" n
}

real_installs() { grep '^apt-get ' "$CALLS" | grep ' install ' | grep -v ' -s ' || true; }

test_install_lists_only_the_bundles_for_this_release_and_arch_and_installs_the_chosen_one() {
  make_stubs noble
  setup_repo
  make_dist_bundles
  as_operator $'2\ny\n' install
  assert_eq 0 "$RC" "stderr：$ERR"
  assert_contains "$ERR" "1) db-offline-noble-amd64.tar.gz"
  assert_contains "$ERR" "2) web-offline-noble-amd64.tar.gz"
  assert_not_contains "$ERR" "jammy"
  assert_not_contains "$ERR" "arm64"
  assert_not_contains "$ERR" "notes.tar.gz"
  assert_contains "$(real_installs)" " install -y --no-install-recommends a b"
}

test_install_menu_follows_the_local_release() {
  make_stubs jammy
  setup_repo
  make_dist_bundles
  as_operator $'1\ny\n' install
  assert_eq 0 "$RC" "stderr：$ERR"
  assert_contains "$ERR" "1) web-offline-jammy-amd64.tar.gz"
  assert_not_contains "$ERR" "noble"
  assert_contains "$(real_installs)" " install -y --no-install-recommends j"
}

test_install_with_no_matching_bundle_fails_and_says_to_build_first() {
  make_stubs noble
  setup_repo
  as_operator "" install
  assert_eq 1 "$RC"
  assert_contains "$ERR" "[FAIL]"
  assert_contains "$ERR" "build"
  assert_contains "$ERR" "有網路的電腦"
  mkdir -p "$REPO_COPY/dist"
  as_operator "" install
  assert_eq 1 "$RC"
  assert_contains "$ERR" "[FAIL]"
  make_verified_bundle "$REPO_COPY/dist/web-offline-jammy-amd64.tar.gz" j
  make_verified_bundle "$REPO_COPY/dist/web-offline-noble-arm64.tar.gz" r
  as_operator "" install
  assert_eq 1 "$RC"
  assert_contains "$ERR" "[FAIL]"
  assert_contains "$ERR" "有網路的電腦"
  assert_not_contains "$(cat "$CALLS")" "apt-get"
}

test_install_q_or_eof_at_the_bundle_menu_cancels_with_a_resume_command() {
  make_stubs noble
  setup_repo
  make_dist_bundles
  as_operator $'q\n' install
  assert_eq 1 "$RC"
  assert_contains "$ERR" "沒有選擇離線包"
  assert_contains "$ERR" "→ offline-pkg.sh install"
  as_operator "" install
  assert_eq 1 "$RC"
  assert_contains "$ERR" "沒有選擇離線包"
  assert_contains "$ERR" "→ offline-pkg.sh install"
  assert_not_contains "$(cat "$CALLS")" "apt-get"
}

test_install_given_tar_skips_the_menu() {
  make_stubs noble
  setup_repo
  make_dist_bundles
  as_operator $'y\n' install --tar "$REPO_COPY/dist/db-offline-noble-amd64.tar.gz"
  assert_eq 0 "$RC" "stderr：$ERR"
  assert_not_contains "$ERR" "輸入編號"
  assert_contains "$(real_installs)" " install -y --no-install-recommends c"
}

test_install_resume_command_after_a_failure_carries_the_picked_tar_and_reruns_without_asking() {
  make_stubs noble
  setup_repo
  make_dist_bundles
  FAKE_APT_INSTALL_RC=1 as_operator $'2\ny\n' install
  assert_eq 1 "$RC"
  assert_contains "$ERR" "→ offline-pkg.sh install --tar $REPO_COPY/dist/web-offline-noble-amd64.tar.gz"
  assert_not_contains "$(grep '^→ ' <<<"$ERR")" " -y"
  : >"$CALLS"
  rerun -y
  assert_eq 0 "$RC2" "重跑的 stderr：$ERR2"
  assert_not_contains "$ERR2" "輸入編號"
  assert_contains "$(real_installs)" " install -y --no-install-recommends a b"
}

test_install_prints_the_service_warning_before_the_confirmation_prompt() {
  make_stubs noble
  setup_repo
  printf 'jq\ndocker-ce\n' >"$REPO_COPY/sets/web.list"
  mkdir -p "$REPO_COPY/dist"
  make_verified_bundle "$REPO_COPY/dist/$BUNDLE" jq docker-ce
  FAKE_APT_UPGRADE=docker-ce as_operator $'1\nn\n' install
  assert_eq 1 "$RC"
  before "$ERR" "將升級（括號內是目前版本）：" "警告：docker 服務會重啟"
  before "$ERR" "警告：docker 服務會重啟" "安裝？"
  assert_eq "" "$(real_installs)" "拒絕後不能安裝"
  assert_not_contains "$(cat "$CALLS")" "systemctl"
}

test_install_accepting_installs_first_and_only_then_enables_the_service() {
  make_stubs noble
  setup_repo
  printf 'jq\ndocker-ce\n' >"$REPO_COPY/sets/web.list"
  mkdir -p "$REPO_COPY/dist"
  make_verified_bundle "$REPO_COPY/dist/$BUNDLE" jq docker-ce
  FAKE_APT_UPGRADE=docker-ce as_operator $'1\ny\n' install
  assert_eq 0 "$RC" "stderr：$ERR"
  before "$(grep -n 'apt-get.* install -y\|systemctl' "$CALLS")" " install -y" "systemctl enable --now docker"
}

run_tests
