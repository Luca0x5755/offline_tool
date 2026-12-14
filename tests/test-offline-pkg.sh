#!/usr/bin/env bash
# shellcheck source-path=SCRIPTDIR source-path=SCRIPTDIR/.. disable=SC2031
# SC2031：$T 由 run_tests 在每個測試的子 shell 內設定，測試本身就跑在那個子 shell 裡。
# offline-pkg.sh 的行程層級測試：把腳本與 lib/ 複製到 $T/repo（整個 repo 本來就是一起搬動的），
# 在副本裡建 sets/，PATH 前放假 docker，只看結束碼、輸出、假指令的呼叫紀錄與 dist/ 下的產物。
# 真的容器內會發生什麼不在這裡驗；容器內腳本見 tests/lib/test-build-in-container.sh。
# 執行：bash tests/test-offline-pkg.sh（Linux／WSL）
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/assert.sh"
. "$TESTS_DIR/stubs.sh"

# offline_pkg 參數...：無終端機執行副本裡的 offline-pkg.sh；結果放在 RC、OUT、ERR。
# SCRIPT_PATH 有值時，腳本在那個 PATH 下跑（make_safe_path 造的，沒有真的 docker 或 dpkg）。
offline_pkg() {
  (
    if [[ -n "${SCRIPT_PATH:-}" ]]; then PATH=$SCRIPT_PATH; fi
    "$REPO_COPY/offline-pkg.sh" "$@"
  ) </dev/null >"$T/out" 2>"$T/err"
  RC=$?
  OUT="$(cat "$T/out")"
  ERR="$(cat "$T/err")"
}

BUNDLE=web-offline-noble-amd64.tar.gz

test_build_writes_bundle_named_after_set_release_and_arch() {
  make_stubs noble
  setup_repo
  offline_pkg build --set web --release noble
  assert_eq 0 "$RC" "結束碼；stderr：$ERR"
  assert_file "$REPO_COPY/dist/$BUNDLE"
}

test_bundle_is_flat_debs_plus_versions_and_sha256sums() {
  make_stubs noble
  setup_repo
  offline_pkg build --set web --release noble
  assert_eq "SHA256SUMS
a_1.0_amd64.deb
b_1%3a2.0_amd64.deb
versions.txt" "$(tar tzf "$REPO_COPY/dist/$BUNDLE" | LC_ALL=C sort)"
}

test_bundle_checksums_verify_after_unpacking() {
  make_stubs noble
  setup_repo
  offline_pkg build --set web --release noble
  mkdir "$T/x" && tar xzf "$REPO_COPY/dist/$BUNDLE" -C "$T/x"
  (cd "$T/x" && sha256sum -c --quiet SHA256SUMS) || _t_fail "SHA256SUMS 驗不過"
  assert_eq "a 1.0
b 2:2.0" "$(cat "$T/x/versions.txt")"
}

test_container_receives_only_package_names_from_the_list() {
  make_stubs noble
  setup_repo
  offline_pkg build --set web --release noble
  local line
  line=$(grep '^docker run' "$CALLS")
  assert_eq "jq curl" "${line#* bash /build.sh /out }" "空行、註解行、行首尾空白都該在主機端濾掉"
}

test_version_pins_reach_the_container_as_name_equals_version() {
  make_stubs noble
  setup_repo
  printf 'jq\ndocker-ce-cli=5:27.*\n  curl=7.81.0-1ubuntu1.16  \n' >"$REPO_COPY/sets/pin.list"
  offline_pkg build --set pin --release noble
  assert_eq 0 "$RC" "結束碼；stderr：$ERR"
  assert_eq "jq docker-ce-cli=5:27.* curl=7.81.0-1ubuntu1.16" "$(grep '^docker run' "$CALLS" | sed 's/.* bash \/build.sh \/out //; s/--repo [^ ]* //')"
}

test_build_rejects_malformed_version_pins_without_calling_docker() {
  make_stubs noble
  setup_repo
  local bad
  # shellcheck disable=SC2016 # $(id) 是要驗證被拒絕的字面字串
  for bad in 'jq=' 'jq=1 2' 'jq=1;rm' '=1.0' 'jq==1' 'jq=$(id)'; do
    printf '%s\n' "$bad" >"$REPO_COPY/sets/bad.list"
    offline_pkg build --set bad --release noble
    assert_eq 2 "$RC" "壞的版本指定該結束碼 2：$bad"
    assert_contains "$ERR" "第 1 行" "要指出是哪一行：$bad"
  done
  assert_not_contains "$(cat "$CALLS")" "docker"
}

# 定義檔 packages/docker.sh 的值（literal 取自 Docker 官方文件，不從定義檔讀回來比）。
DOCKER_REPO_ARG="--repo https://download.docker.com/linux/ubuntu|https://download.docker.com/linux/ubuntu/gpg|9DC858229FC7DD38854AE2D88D81803C0EBFCD88|stable"

test_set_naming_any_docker_package_adds_the_upstream_repo_for_the_container_only() {
  make_stubs noble
  setup_repo
  local pkg line
  for pkg in docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin; do
    : >"$CALLS"
    printf 'jq\n%s\n' "$pkg" >"$REPO_COPY/sets/dk.list"
    offline_pkg build --set dk --release noble -y
    assert_eq 0 "$RC" "$pkg：結束碼；stderr：$ERR"
    line=$(grep '^docker run' "$CALLS")
    assert_contains "$line" " /out $DOCKER_REPO_ARG jq $pkg" "$pkg 要觸發 --repo，且在套件參數之前"
  done
}

test_set_without_a_definition_owned_package_passes_no_repo() {
  make_stubs noble
  setup_repo
  offline_pkg build --set web --release noble
  assert_not_contains "$(grep '^docker run' "$CALLS")" "--repo"
}

test_repo_is_added_once_even_when_several_docker_packages_are_listed() {
  make_stubs noble
  setup_repo
  printf 'docker-ce=5:27.*\ndocker-ce-cli=5:27.*\ncontainerd.io\n' >"$REPO_COPY/sets/dk.list"
  offline_pkg build --set dk --release noble
  assert_eq 1 "$(grep '^docker run' "$CALLS" | grep -o -e '--repo' | wc -l)"
}

# 主機端不動 apt，容器也只拿到值：假 apt-get／apt-cache 一次都沒被呼叫，docker run 的 -v 只有輸出目錄與容器腳本。
test_docker_set_build_leaves_host_apt_alone_and_mounts_only_out_and_the_build_script() {
  make_stubs noble
  setup_repo
  printf 'docker-ce=5:27.*\n' >"$REPO_COPY/sets/dk.list"
  offline_pkg build --set dk --release noble
  assert_eq 0 "$RC" "結束碼；stderr：$ERR"
  assert_eq "" "$(grep -E '^(apt-get|apt-cache|apt-ftparchive|dpkg|sudo) ' "$CALLS")" "主機端的 apt 相關指令一個都不該被呼叫"
  local line mounts
  line=$(grep '^docker run' "$CALLS")
  mounts=$(printf '%s\n' "$line" | grep -o -e ' -v [^ ]*' | sed 's/^ -v //; s|^[^:]*:||')
  assert_eq "/out
/build.sh:ro" "$mounts" "只掛輸出目錄與容器腳本，不掛定義檔或 /etc/apt"
  assert_not_contains "$line" "/etc/apt"
  assert_not_contains "$line" "packages/"
}

test_dry_run_shows_the_repo_argument() {
  make_stubs noble
  setup_repo
  printf 'docker-ce=5:27.*\n' >"$REPO_COPY/sets/dk.list"
  offline_pkg build --set dk --release noble --dry-run
  assert_eq 0 "$RC" "結束碼；stderr：$ERR"
  assert_contains "$OUT" "$DOCKER_REPO_ARG docker-ce=5:27.*"
}

# 容器內找不到符合的版本時，容器腳本把可用版本印到 stderr 並結束碼 1；主機端要記成 [FAIL]，清單原樣可見，且不留離線包。
test_container_version_miss_is_a_host_fail_with_the_available_versions_visible() {
  make_stubs noble
  setup_repo
  printf 'docker-ce=5:99.*\n' >"$REPO_COPY/sets/dk.list"
  FAKE_DOCKER_RUN_FAIL=1 FAKE_DOCKER_RUN_STDERR=$'✗ 沒有符合的版本：docker-ce=5:99.*\n      5:27.3.0-1\n      5:26.1.3-1' \
    offline_pkg build --set dk --release noble
  assert_eq 1 "$RC"
  assert_contains "$ERR" "[FAIL]"
  assert_contains "$ERR" "5:27.3.0-1" "可用版本清單要原樣出現在操作者看得到的輸出"
  assert_contains "$ERR" "5:26.1.3-1"
  assert_no_file "$REPO_COPY/dist/dk-offline-noble-amd64.tar.gz"
}

# 定義檔壞掉（source 失敗）時，要清楚說是哪個檔案，不是 unbound variable 之類的 shell 錯誤，也不呼叫 docker。
test_broken_package_definition_fails_clearly_without_calling_docker() {
  make_stubs noble
  setup_repo
  printf 'return 1\n' >"$REPO_COPY/packages/broken.sh"
  offline_pkg build --set web --release noble
  assert_eq 1 "$RC"
  assert_contains "$ERR" "packages/broken.sh" "要指出是哪個定義檔"
  assert_not_contains "$ERR" "unbound variable"
  assert_not_contains "$(cat "$CALLS")" "docker"
}

test_build_runs_in_ubuntu_container_of_the_release_and_leaves_host_apt_alone() {
  make_stubs jammy
  setup_repo
  offline_pkg build --set web --release noble
  assert_contains "$(grep '^docker run' "$CALLS")" " --rm "
  assert_contains "$(grep '^docker run' "$CALLS")" " ubuntu:noble bash /build.sh "
  assert_not_contains "$(cat "$CALLS")" "apt-get"
  assert_not_contains "$(cat "$CALLS")" "apt-cache"
}

test_build_hands_the_operators_uid_and_gid_to_the_container() {
  make_stubs noble
  setup_repo
  offline_pkg build --set web --release noble
  local line
  line=$(grep '^docker run' "$CALLS")
  assert_contains "$line" "HOST_UID=$(id -u)"
  assert_contains "$line" "HOST_GID=$(id -g)"
}

test_bundle_belongs_to_the_operator() {
  if ((EUID == 0)); then
    printf '    SKIP：以 root 跑測試時擁有者檢查恆真，沒有驗到東西\n' >&2
    return 0
  fi
  make_stubs noble
  setup_repo
  offline_pkg build --set web --release noble
  assert_eq "$(id -u)" "$(stat -c %u "$REPO_COPY/dist/$BUNDLE")" "離線包擁有者"
  assert_eq "$(id -u)" "$(stat -c %u "$REPO_COPY/dist")" "dist/ 擁有者"
}

test_build_never_uses_sudo() {
  make_stubs noble
  setup_repo
  offline_pkg build --set web --release noble
  offline_pkg build --set web --release noble --dry-run
  FAKE_DOCKER_INFO_FAIL=1 offline_pkg build --set web --release noble
  FAKE_DOCKER_RUN_FAIL=1 offline_pkg build --set web --release noble
  SCRIPT_PATH=$(make_safe_path docker) offline_pkg build --set web --release noble
  assert_not_contains "$(cat "$CALLS")" "sudo"
}

test_build_fails_with_fix_when_docker_is_missing() {
  make_stubs noble
  setup_repo
  SCRIPT_PATH=$(make_safe_path docker) offline_pkg build --set web --release noble
  assert_eq 1 "$RC"
  assert_contains "$ERR" "[FAIL]"
  assert_contains "$ERR" "docker"
  assert_contains "$ERR" "sudo usermod -aG docker \$USER"
  assert_no_file "$REPO_COPY/dist/$BUNDLE"
}

test_build_fails_with_fix_when_docker_info_fails() {
  make_stubs noble
  setup_repo
  FAKE_DOCKER_INFO_FAIL=1 offline_pkg build --set web --release noble
  assert_eq 1 "$RC"
  assert_contains "$ERR" "[FAIL]"
  assert_contains "$ERR" "sudo usermod -aG docker \$USER"
  assert_not_contains "$(cat "$CALLS")" "docker run"
  assert_no_file "$REPO_COPY/dist/$BUNDLE"
}

test_build_fails_without_bundle_when_container_run_fails() {
  make_stubs noble
  setup_repo
  FAKE_DOCKER_RUN_FAIL=1 offline_pkg build --set web --release noble
  assert_eq 1 "$RC"
  assert_contains "$ERR" "[FAIL]"
  assert_no_file "$REPO_COPY/dist/$BUNDLE"
}

test_dry_run_prints_commands_but_calls_no_docker_and_writes_nothing() {
  make_stubs noble
  setup_repo
  offline_pkg build --set web --release noble --dry-run
  assert_eq 0 "$RC" "結束碼；stderr：$ERR"
  assert_contains "$OUT" "+ docker run"
  assert_eq "" "$(cat "$CALLS")" "假指令一個都不該被呼叫"
  assert_no_file "$REPO_COPY/dist"
}

test_bundle_arch_follows_dpkg_when_present() {
  make_stubs noble
  setup_repo
  FAKE_DPKG_ARCH=arm64 offline_pkg build --set web --release noble --dry-run
  assert_contains "$OUT" "web-offline-noble-arm64.tar.gz"
}

test_bundle_arch_maps_uname_x86_64_without_dpkg() {
  make_stubs noble
  setup_repo
  SCRIPT_PATH=$(make_safe_path dpkg) FAKE_UNAME_M=x86_64 offline_pkg build --set web --release noble --dry-run
  assert_eq 0 "$RC" "結束碼；stderr：$ERR"
  assert_contains "$OUT" "web-offline-noble-amd64.tar.gz"
}

test_bundle_arch_maps_uname_aarch64_without_dpkg() {
  make_stubs noble
  setup_repo
  SCRIPT_PATH=$(make_safe_path dpkg) FAKE_UNAME_M=aarch64 offline_pkg build --set web --release noble --dry-run
  assert_eq 0 "$RC" "結束碼；stderr：$ERR"
  assert_contains "$OUT" "web-offline-noble-arm64.tar.gz"
}

test_build_rejects_unknown_architecture_without_dpkg() {
  make_stubs noble
  setup_repo
  SCRIPT_PATH=$(make_safe_path dpkg) FAKE_UNAME_M=riscv64 offline_pkg build --set web --release noble --dry-run
  assert_eq 1 "$RC"
  assert_contains "$ERR" "riscv64"
}

test_build_without_set_or_release_and_terminal_exits_2() {
  make_stubs noble
  setup_repo
  offline_pkg build --release noble
  assert_eq 2 "$RC"
  assert_contains "$ERR" "--set"
  offline_pkg build --set web
  assert_eq 2 "$RC"
  assert_contains "$ERR" "--release"
  assert_not_contains "$(cat "$CALLS")" "docker"
}

test_build_rejects_unknown_set_and_lists_the_valid_sets() {
  make_stubs noble
  setup_repo
  printf 'jq\n' >"$REPO_COPY/sets/db.list"
  printf 'jq\n' >"$REPO_COPY/sets/has space.list"
  offline_pkg build --set nope --release noble
  assert_eq 2 "$RC"
  assert_contains "$ERR" "nope"
  assert_contains "$ERR" "web"
  assert_contains "$ERR" "db"
  assert_not_contains "$ERR" "has space" "名稱不合規的清單不列入"
  assert_not_contains "$(cat "$CALLS")" "docker"
}

test_build_with_no_sets_at_all_exits_2_and_says_where_lists_live() {
  make_stubs noble
  setup_repo
  rm -f "$REPO_COPY"/sets/*.list
  offline_pkg build --set web --release noble
  assert_eq 2 "$RC"
  assert_contains "$ERR" "沒有任何套件組"
  assert_contains "$ERR" "sets/<名稱>.list"
  offline_pkg build --release noble
  assert_eq 2 "$RC"
  assert_contains "$ERR" "沒有任何套件組"
  assert_not_contains "$(cat "$CALLS")" "docker"
}

# 造一個舊的離線包：12 MB、修改日期 2026-12-01；內容全是零，好比對位元組有沒有變。
make_old_bundle() {
  mkdir -p "$REPO_COPY/dist"
  truncate -s 12M "$REPO_COPY/dist/$BUNDLE"
  touch -d 2026-12-01 "$REPO_COPY/dist/$BUNDLE"
  OLD_SUM=$(sha256sum "$REPO_COPY/dist/$BUNDLE")
}

test_build_over_an_existing_bundle_without_yes_and_terminal_exits_2_and_keeps_it() {
  make_stubs noble
  setup_repo
  make_old_bundle
  offline_pkg build --set web --release noble
  assert_eq 2 "$RC"
  assert_contains "$ERR" "-y"
  assert_eq "$OLD_SUM" "$(sha256sum "$REPO_COPY/dist/$BUNDLE")" "舊離線包不能被動"
  assert_eq "2026-12-01" "$(date -r "$REPO_COPY/dist/$BUNDLE" +%F)"
  assert_not_contains "$(cat "$CALLS")" "docker"
}

test_build_over_an_existing_bundle_with_yes_replaces_it_without_asking() {
  make_stubs noble
  setup_repo
  make_old_bundle
  offline_pkg build --set web --release noble -y
  assert_eq 0 "$RC" "stderr：$ERR"
  assert_not_contains "$ERR" "覆寫"
  tar tzf "$REPO_COPY/dist/$BUNDLE" >/dev/null || _t_fail "新的離線包應該是可讀的 tar.gz"
}

test_build_dry_run_over_an_existing_bundle_never_asks_and_keeps_it() {
  make_stubs noble
  setup_repo
  make_old_bundle
  offline_pkg build --set web --release noble --dry-run
  assert_eq 0 "$RC" "stderr：$ERR"
  assert_not_contains "$ERR" "覆寫"
  assert_eq "$OLD_SUM" "$(sha256sum "$REPO_COPY/dist/$BUNDLE")"
  assert_not_contains "$(cat "$CALLS")" "docker run"
}

test_build_without_an_existing_bundle_needs_no_yes() {
  make_stubs noble
  setup_repo
  offline_pkg build --set web --release noble
  assert_eq 0 "$RC" "stderr：$ERR"
  assert_not_contains "$ERR" "覆寫"
}

test_build_rejects_unsupported_release_and_lists_supported_ones() {
  make_stubs noble
  setup_repo
  offline_pkg build --set web --release focal
  assert_eq 2 "$RC"
  assert_contains "$ERR" "focal"
  assert_contains "$ERR" "jammy"
  assert_contains "$ERR" "noble"
  assert_not_contains "$(cat "$CALLS")" "docker"
}

test_build_rejects_set_name_that_escapes_sets_dir() {
  make_stubs noble
  setup_repo
  printf 'jq\n' >"$REPO_COPY/outside.list"
  offline_pkg build --set ../outside --release noble
  assert_eq 2 "$RC"
  assert_not_contains "$(cat "$CALLS")" "docker"
}

test_build_rejects_set_with_no_packages() {
  make_stubs noble
  setup_repo
  printf '# 只有註解\n\n' >"$REPO_COPY/sets/empty.list"
  offline_pkg build --set empty --release noble
  assert_eq 2 "$RC"
  assert_contains "$ERR" "empty"
  assert_not_contains "$(cat "$CALLS")" "docker"
}

# 整個 repo 常用 USB 帶，路徑可能含空白或中文。
test_build_works_from_repo_path_with_space_and_cjk() {
  make_stubs noble
  setup_repo "$T/USB 碟/repo"
  offline_pkg build --set web --release noble
  assert_eq 0 "$RC" "結束碼；stderr：$ERR"
  assert_file "$REPO_COPY/dist/$BUNDLE"
}

IBUNDLE=web-offline-noble-amd64.tar.gz

# 假 apt-get 的真正安裝呼叫：有 install、沒有 -s。
real_installs() { grep '^apt-get ' "$CALLS" | grep ' install ' | grep -v ' -s ' || true; }

test_install_installs_package_names_from_versions_via_apt() {
  make_stubs noble
  setup_repo
  make_verified_bundle "$T/$IBUNDLE" a b
  offline_pkg install --tar "$T/$IBUNDLE" -y
  assert_eq 0 "$RC" "結束碼；stderr：$ERR"
  assert_contains "$(real_installs)" " install "
  assert_contains "$(real_installs)" " a b"
  assert_not_contains "$(cat "$CALLS")" ".deb "
  assert_not_contains "$(cat "$CALLS")" "dpkg -i"
}


# 驗證失敗、解包失敗、版本不符：都不能走到 apt。
assert_apt_untouched() {
  assert_not_contains "$(cat "$CALLS")" "apt-get"
  assert_not_contains "$(cat "$CALLS")" "apt-ftparchive"
}

test_install_rejects_tampered_deb_without_calling_apt() {
  make_stubs noble
  setup_repo
  make_verified_bundle "$T/orig.tar.gz" a b
  mkdir "$T/x" && tar xzf "$T/orig.tar.gz" -C "$T/x"
  printf 'evil\n' >"$T/x/a_1.0_amd64.deb"
  (cd "$T/x" && tar czf "$T/$IBUNDLE" -- *.deb versions.txt SHA256SUMS)
  offline_pkg install --tar "$T/$IBUNDLE" -y
  assert_eq 1 "$RC"
  assert_contains "$ERR" "SHA256 不符"
  assert_contains "$ERR" "✗"
  assert_apt_untouched
}

test_install_rejects_bundle_missing_a_listed_deb_without_calling_apt() {
  make_stubs noble
  setup_repo
  make_verified_bundle "$T/orig.tar.gz" a b
  mkdir "$T/x" && tar xzf "$T/orig.tar.gz" -C "$T/x"
  rm "$T/x/b_1.0_amd64.deb"
  (cd "$T/x" && tar czf "$T/$IBUNDLE" -- *.deb versions.txt SHA256SUMS)
  offline_pkg install --tar "$T/$IBUNDLE" -y
  assert_eq 1 "$RC"
  assert_contains "$ERR" "不一致"
  assert_apt_untouched
}

test_install_rejects_bundle_without_sha256sums() {
  make_stubs noble
  setup_repo
  make_bundle "$T/$IBUNDLE" a_1.0_amd64.deb versions.txt
  offline_pkg install --tar "$T/$IBUNDLE" -y
  assert_eq 1 "$RC"
  assert_contains "$ERR" "SHA256SUMS"
  assert_apt_untouched
}

test_install_rejects_unsafe_tar_entries_without_calling_apt() {
  make_stubs noble
  setup_repo
  mkdir -p "$T/s/sub" && : >"$T/s/sub/a_1.0_amd64.deb"
  tar czf "$T/$IBUNDLE" -C "$T/s" sub
  offline_pkg install --tar "$T/$IBUNDLE" -y
  assert_eq 1 "$RC"
  assert_contains "$ERR" "安全解開"
  assert_apt_untouched
  rm -rf "$T/s" && mkdir "$T/s" && : >"$T/s/a_1.0_amd64.deb" && ln -s /etc/passwd "$T/s/versions.txt"
  (cd "$T/s" && tar czf "$T/$IBUNDLE" -- *.deb versions.txt)
  offline_pkg install --tar "$T/$IBUNDLE" -y
  assert_eq 1 "$RC" "symlink"
  assert_apt_untouched
  rm -rf "$T/s" && mkdir "$T/s" && : >"$T/s/a_1.0_amd64.deb" && : >"$T/s/evil.sh"
  (cd "$T/s" && tar czf "$T/$IBUNDLE" -- *.deb evil.sh)
  offline_pkg install --tar "$T/$IBUNDLE" -y
  assert_eq 1 "$RC" "其他檔名"
  assert_apt_untouched
}

test_install_rejects_bundle_of_another_release() {
  make_stubs noble
  setup_repo
  make_verified_bundle "$T/web-offline-jammy-amd64.tar.gz" a
  offline_pkg install --tar "$T/web-offline-jammy-amd64.tar.gz" -y
  assert_eq 2 "$RC"
  assert_contains "$ERR" "jammy-amd64"
  assert_contains "$ERR" "noble-amd64"
  assert_apt_untouched
}

test_install_rejects_bundle_of_another_architecture() {
  make_stubs noble
  setup_repo
  make_verified_bundle "$T/$IBUNDLE" a
  FAKE_DPKG_ARCH=arm64 offline_pkg install --tar "$T/$IBUNDLE" -y
  assert_eq 2 "$RC"
  assert_contains "$ERR" "noble-amd64"
  assert_apt_untouched
}

test_install_rejects_bundle_with_unparseable_name() {
  make_stubs noble
  setup_repo
  make_verified_bundle "$T/web.tar.gz" a
  offline_pkg install --tar "$T/web.tar.gz" -y
  assert_eq 2 "$RC"
  assert_contains "$ERR" "-offline-"
  assert_apt_untouched
}

test_install_reads_only_a_temporary_local_source_and_never_touches_etc_apt() {
  make_stubs noble
  setup_repo
  make_verified_bundle "$T/$IBUNDLE" a b
  offline_pkg install --tar "$T/$IBUNDLE" -y
  assert_eq 0 "$RC" "stderr：$ERR"
  local seen dir
  seen=$(cat "$CALLS.seen")
  assert_contains "$seen" "sourcelist: deb [trusted=yes] file:"
  assert_contains "$seen" " ./"
  dir=$(sed -n 's/^sourcelist: deb \[trusted=yes\] file:\(.*\) \.\/$/\1/p' "$CALLS.seen" | head -n1)
  assert_contains "$seen" "packages: present" "update／install 時索引已產生"
  assert_contains "$(grep '^mode:' "$CALLS.seen" | head -n1)" "5" "暫存目錄要讓 _apt 讀得到（其他人可讀可進入）"
  assert_no_file "$dir"
  local calls; calls=$(cat "$CALLS")
  assert_contains "$calls" "Dir::Etc::sourcelist=$dir/"
  assert_contains "$calls" "Dir::Etc::sourceparts=-"
  assert_contains "$calls" "APT::Get::List-Cleanup=0"
  assert_contains "$calls" "Dir::State::Lists=$dir/"
  assert_not_contains "$calls" "/etc/apt"
  # 每一個 apt-get 呼叫（update、模擬、安裝）都帶全套覆寫
  local n_apt n_ovr
  n_apt=$(grep -c '^apt-get ' "$CALLS")
  n_ovr=$(grep '^apt-get ' "$CALLS" | grep -c 'Dir::Etc::sourceparts=-')
  assert_eq "$n_apt" "$n_ovr" "有 apt-get 呼叫沒帶來源覆寫"
}

test_install_builds_the_index_with_apt_ftparchive_packages_in_the_temp_dir() {
  make_stubs noble
  setup_repo
  make_verified_bundle "$T/$IBUNDLE" a b
  offline_pkg install --tar "$T/$IBUNDLE" -y
  assert_eq 0 "$RC" "stderr：$ERR"
  local line dir
  line=$(grep '^apt-ftparchive ' "$CALLS")
  dir=$(sed -n 's/^sourcelist: deb \[trusted=yes\] file:\(.*\) \.\/$/\1/p' "$CALLS.seen" | head -n1)
  assert_eq "apt-ftparchive packages . (cwd=$dir)" "$line"
}

test_install_fails_with_apt_utils_hint_when_apt_ftparchive_is_missing() {
  make_stubs noble
  setup_repo
  make_verified_bundle "$T/$IBUNDLE" a
  SCRIPT_PATH=$(make_safe_path apt-ftparchive)
  offline_pkg install --tar "$T/$IBUNDLE" -y
  assert_eq 1 "$RC"
  assert_contains "$ERR" "apt-ftparchive"
  assert_contains "$ERR" "apt-utils"
  assert_apt_untouched
}

test_install_lists_new_and_upgraded_packages_before_installing() {
  make_stubs noble
  setup_repo
  make_verified_bundle "$T/$IBUNDLE" a b
  FAKE_APT_UPGRADE=b offline_pkg install --tar "$T/$IBUNDLE" -y
  assert_eq 0 "$RC" "stderr：$ERR"
  assert_contains "$ERR" "將新裝：
  a
"
  assert_contains "$ERR" "將升級（括號內是目前版本）：
  b (0.9)"
  local sim_line inst_line
  sim_line=$(grep -n ' -s install ' "$CALLS" | head -n1 | cut -d: -f1)
  inst_line=$(grep -n '^apt-get .* install -y' "$CALLS" | head -n1 | cut -d: -f1)
  [[ -n "$sim_line" && -n "$inst_line" && "$sim_line" -lt "$inst_line" ]] || _t_fail "模擬要先於實際安裝"
}

test_install_skips_install_when_nothing_would_change() {
  make_stubs noble
  setup_repo
  make_verified_bundle "$T/$IBUNDLE" a b
  FAKE_APT_NOCHANGE=1 offline_pkg install --tar "$T/$IBUNDLE" -y
  assert_eq 0 "$RC" "stderr：$ERR"
  assert_contains "$ERR" "沒有需要安裝或升級"
  assert_eq "" "$(real_installs)"
}

test_install_fails_when_apt_install_fails() {
  make_stubs noble
  setup_repo
  make_verified_bundle "$T/$IBUNDLE" a
  FAKE_APT_INSTALL_RC=100 offline_pkg install --tar "$T/$IBUNDLE" -y
  assert_eq 1 "$RC"
  assert_contains "$ERR" "[FAIL]"
}

# ---- 安裝後動作與服務警告（ISSUE-005）----

# 行號：第一個符合的 $CALLS 行；找不到印空字串。
call_line() { grep -n -- "$1" "$CALLS" | head -n1 | cut -d: -f1; }

test_install_with_the_docker_definition_enables_the_docker_service_after_apt_install() {
  make_stubs noble
  setup_repo
  printf 'jq\ndocker-ce\n' >"$REPO_COPY/sets/web.list"
  make_verified_bundle "$T/$IBUNDLE" jq docker-ce
  offline_pkg install --tar "$T/$IBUNDLE" -y
  assert_eq 0 "$RC" "stderr：$ERR"
  local inst svc
  inst=$(call_line '^apt-get .* install -y')
  svc=$(call_line '^systemctl enable --now docker')
  [[ -n "$inst" && -n "$svc" && "$inst" -lt "$svc" ]] || _t_fail "systemctl 要在 apt 安裝之後" "$(cat "$CALLS")"
}

# 全文裡第一個含該片段的行號；找不到印空字串。
line_of() { grep -n -F -- "$2" <<<"$1" | head -n1 | cut -d: -f1; }

test_install_warns_before_the_install_step_when_upgrading_a_package_that_interrupts_a_service() {
  make_stubs noble
  setup_repo
  printf 'jq\ndocker-ce\n' >"$REPO_COPY/sets/web.list"
  make_verified_bundle "$T/$IBUNDLE" jq docker-ce
  FAKE_APT_UPGRADE=docker-ce offline_pkg install --tar "$T/$IBUNDLE" -y
  assert_eq 0 "$RC" "stderr：$ERR"
  assert_contains "$ERR" "警告：docker 服務會重啟，執行中的容器會停止（將升級：docker-ce）"
  local listed warned stepped
  listed=$(line_of "$ERR" "將升級（括號內是目前版本）：")
  warned=$(line_of "$ERR" "警告：")
  stepped=$(line_of "$ERR" "== 安裝套件")
  [[ -n "$listed" && -n "$warned" && -n "$stepped" && "$listed" -lt "$warned" && "$warned" -lt "$stepped" ]] ||
    _t_fail "警告要在「將升級」清單之後、安裝步驟標題之前" "$ERR"
}

test_install_does_not_warn_when_the_service_package_is_a_fresh_install() {
  make_stubs noble
  setup_repo
  printf 'jq\ndocker-ce\n' >"$REPO_COPY/sets/web.list"
  make_verified_bundle "$T/$IBUNDLE" jq docker-ce
  FAKE_APT_UPGRADE=jq offline_pkg install --tar "$T/$IBUNDLE" -y
  assert_eq 0 "$RC" "stderr：$ERR"
  assert_contains "$ERR" "將升級（括號內是目前版本）：" "有升級，只是升級的不是會中斷服務的套件"
  assert_not_contains "$ERR" "警告："
}

test_install_does_not_warn_when_nothing_is_upgraded() {
  make_stubs noble
  setup_repo
  printf 'jq\ndocker-ce\n' >"$REPO_COPY/sets/web.list"
  make_verified_bundle "$T/$IBUNDLE" jq docker-ce
  offline_pkg install --tar "$T/$IBUNDLE" -y
  assert_eq 0 "$RC" "stderr：$ERR"
  assert_not_contains "$ERR" "警告："
}

test_install_does_not_warn_when_the_upgraded_package_belongs_to_a_definition_without_the_declaration() {
  make_stubs noble
  setup_repo
  fake_def a pa
  printf 'pa\n' >"$REPO_COPY/sets/web.list"
  make_verified_bundle "$T/$IBUNDLE" pa
  FAKE_APT_UPGRADE=pa offline_pkg install --tar "$T/$IBUNDLE" -y
  assert_eq 0 "$RC" "stderr：$ERR"
  assert_contains "$ERR" "  pa (0.9)"
  assert_not_contains "$ERR" "警告："
}

# fake_def 名稱 套件 動作：在副本 repo 造一個定義檔，post_install 把「名稱 dry=<收到的值>」記到 $CALLS 後執行動作（例：return 1、exit 3）。
fake_def() {
  # shellcheck disable=SC2016 # 單引號是故意的：$1、$CALLS 要寫進定義檔，由執行時展開
  printf 'PKG_PACKAGES=(%s)\npost_install() { echo "post_install:%s dry=$1" >>"$CALLS"; %s; }\n' "$2" "$1" "${3:-return 0}" \
    >"$REPO_COPY/packages/$1.sh"
}

# post_install 紀錄（依呼叫順序）。
post_install_calls() { grep '^post_install:' "$CALLS" || true; }

# 三個定義檔，清單順序（pc、pa、pb）刻意和字母序（pa、pb、pc）與定義檔名順序（a、b、c）都相反。
setup_three_defs() {
  make_stubs noble
  setup_repo
  fake_def a pa "$1"
  fake_def b pb "${2:-return 0}"
  fake_def c pc "${3:-return 0}"
  printf 'jq\npc\npa\npb\n' >"$REPO_COPY/sets/web.list"
  make_verified_bundle "$T/$IBUNDLE" jq pa pb pc
}

test_install_runs_post_install_in_set_list_order_once_each_after_apt_install() {
  setup_three_defs "return 0"
  offline_pkg install --tar "$T/$IBUNDLE" -y
  assert_eq 0 "$RC" "stderr：$ERR"
  assert_eq "post_install:c dry=0
post_install:a dry=0
post_install:b dry=0" "$(post_install_calls)"
  local inst first
  inst=$(call_line '^apt-get .* install -y')
  first=$(call_line '^post_install:')
  [[ -n "$inst" && -n "$first" && "$inst" -lt "$first" ]] || _t_fail "post_install 要在 apt 安裝之後" "$(cat "$CALLS")"
  assert_not_contains "$(cat "$CALLS")" "systemctl" "清單沒有 docker 套件，docker 的定義檔不該執行"
}

test_install_one_failing_post_install_is_a_fail_and_the_others_still_run() {
  setup_three_defs "return 0" "return 1"
  offline_pkg install --tar "$T/$IBUNDLE" -y
  assert_eq 1 "$RC" "結束碼"
  assert_eq "post_install:c dry=0
post_install:a dry=0
post_install:b dry=0" "$(post_install_calls)" "最後一個失敗，前面的都跑過"
  assert_contains "$ERR" "[PASS] 安裝後動作：c"
  assert_contains "$ERR" "[FAIL] 安裝後動作：b"
  assert_contains "$ERR" "fail 1"
}

test_install_a_failing_post_install_in_the_middle_does_not_stop_the_rest() {
  setup_three_defs "return 1"
  offline_pkg install --tar "$T/$IBUNDLE" -y
  assert_eq 1 "$RC"
  assert_eq "post_install:c dry=0
post_install:a dry=0
post_install:b dry=0" "$(post_install_calls)"
  assert_contains "$ERR" "[FAIL] 安裝後動作：a"
  assert_contains "$ERR" "[PASS] 安裝後動作：b"
}

test_install_post_install_that_calls_exit_is_a_fail_and_does_not_kill_the_script() {
  setup_three_defs "exit 3"
  offline_pkg install --tar "$T/$IBUNDLE" -y
  assert_eq 1 "$RC"
  assert_eq 3 "$(post_install_calls | wc -l)" "三個都執行過"
  assert_contains "$ERR" "[FAIL] 安裝後動作：a"
  assert_contains "$ERR" "總計：pass"
}

test_install_runs_no_post_install_when_apt_install_fails() {
  setup_three_defs "return 0"
  FAKE_APT_INSTALL_RC=100 offline_pkg install --tar "$T/$IBUNDLE" -y
  assert_eq 1 "$RC"
  assert_eq "" "$(post_install_calls)"
  assert_not_contains "$(cat "$CALLS")" "systemctl"
}

test_install_runs_post_install_even_when_apt_has_nothing_to_install() {
  setup_three_defs "return 0"
  FAKE_APT_NOCHANGE=1 offline_pkg install --tar "$T/$IBUNDLE" -y
  assert_eq 0 "$RC" "stderr：$ERR"
  assert_eq "post_install:c dry=0
post_install:a dry=0
post_install:b dry=0" "$(post_install_calls)"
  assert_eq "" "$(real_installs)"
}

test_install_with_nothing_to_install_still_fails_when_a_post_install_fails() {
  setup_three_defs "return 0" "return 1"
  FAKE_APT_NOCHANGE=1 offline_pkg install --tar "$T/$IBUNDLE" -y
  assert_eq 1 "$RC"
  assert_eq 3 "$(post_install_calls | wc -l)"
  assert_contains "$ERR" "[FAIL] 安裝後動作：b"
}

test_install_without_the_set_list_warns_and_runs_post_install_in_package_name_order() {
  setup_three_defs "return 0"
  make_verified_bundle "$T/other-offline-noble-amd64.tar.gz" jq pc pa pb
  offline_pkg install --tar "$T/other-offline-noble-amd64.tar.gz" -y
  assert_eq 0 "$RC" "stderr：$ERR"
  assert_contains "$ERR" "[WARN] 找不到套件組清單 sets/other.list"
  assert_eq "post_install:a dry=0
post_install:b dry=0
post_install:c dry=0" "$(post_install_calls)"
}

test_install_runs_a_definition_once_even_when_the_list_names_several_of_its_packages() {
  make_stubs noble
  setup_repo
  fake_def a "pa pb"
  fake_def b pc
  printf 'pa\npc\npb\n' >"$REPO_COPY/sets/web.list"
  make_verified_bundle "$T/$IBUNDLE" pa pb pc
  offline_pkg install --tar "$T/$IBUNDLE" -y
  assert_eq 0 "$RC" "stderr：$ERR"
  assert_eq "post_install:a dry=0
post_install:b dry=0" "$(post_install_calls)"
}

test_install_skips_definitions_whose_packages_are_not_in_the_bundle() {
  make_stubs noble
  setup_repo
  fake_def a pa
  fake_def b pb
  printf 'jq\npa\npb\n' >"$REPO_COPY/sets/web.list"
  make_verified_bundle "$T/$IBUNDLE" jq pa
  offline_pkg install --tar "$T/$IBUNDLE" -y
  assert_eq 0 "$RC" "stderr：$ERR"
  assert_eq "post_install:a dry=0" "$(post_install_calls)"
}

test_install_dry_run_calls_post_install_with_dry_and_touches_no_service() {
  make_stubs noble
  setup_repo
  fake_def a pa
  printf 'pa\ndocker-ce\n' >"$REPO_COPY/sets/web.list"
  make_verified_bundle "$T/$IBUNDLE" pa docker-ce
  offline_pkg install --tar "$T/$IBUNDLE" --dry-run
  assert_eq 0 "$RC" "stderr：$ERR"
  assert_eq "post_install:a dry=1" "$(post_install_calls)"
  assert_not_contains "$(cat "$CALLS")" "systemctl"
  assert_eq "" "$(grep '^sudo ' "$CALLS" | grep -v '^sudo true$' || true)" "只有提權探測（sudo -n true），沒有任何以 sudo 執行的指令"
  assert_contains "$OUT" "systemctl enable --now docker"
}

test_install_warns_when_a_dependency_of_the_service_is_upgraded_even_if_the_list_does_not_name_it() {
  make_stubs noble
  setup_repo
  printf 'jq\n' >"$REPO_COPY/sets/web.list"
  make_verified_bundle "$T/$IBUNDLE" jq containerd.io
  FAKE_APT_UPGRADE=containerd.io offline_pkg install --tar "$T/$IBUNDLE" -y
  assert_eq 0 "$RC" "stderr：$ERR"
  assert_contains "$ERR" "警告：docker 服務會重啟"
  assert_not_contains "$(cat "$CALLS")" "systemctl" "清單沒點到 docker 的套件，不執行它的 post_install"
}

test_install_without_tar_and_terminal_exits_2() {
  make_stubs noble
  setup_repo
  offline_pkg install -y
  assert_eq 2 "$RC"
  assert_contains "$ERR" "--tar"
  assert_apt_untouched
}

test_install_without_yes_and_terminal_exits_2_and_installs_nothing() {
  make_stubs noble
  setup_repo
  make_verified_bundle "$T/$IBUNDLE" a
  offline_pkg install --tar "$T/$IBUNDLE"
  assert_eq 2 "$RC"
  assert_contains "$ERR" "-y"
  assert_eq "" "$(real_installs)"
}

test_install_dry_run_prints_commands_without_confirming_or_installing() {
  make_stubs noble
  setup_repo
  make_verified_bundle "$T/$IBUNDLE" a b
  offline_pkg install --tar "$T/$IBUNDLE" --dry-run
  assert_eq 0 "$RC" "stderr：$ERR"
  assert_contains "$OUT" "apt-ftparchive packages ."
  assert_contains "$OUT" "+ sudo -n apt-get -o Dir::Etc::sourcelist="
  assert_contains "$OUT" " install -y --no-install-recommends a b"
  assert_apt_untouched
}

test_install_dry_run_still_requires_elevation_first() {
  make_stubs noble
  setup_repo
  make_verified_bundle "$T/$IBUNDLE" a
  FAKE_SUDO_DENY=1 offline_pkg install --tar "$T/$IBUNDLE" --dry-run
  assert_eq 2 "$RC"
  assert_contains "$ERR" "需要提權"
  assert_apt_untouched
}

test_install_help_is_not_blocked_by_elevation() {
  make_stubs noble
  setup_repo
  FAKE_SUDO_DENY=1 offline_pkg install --help
  assert_eq 0 "$RC"
  assert_contains "$OUT" "用法：offline-pkg.sh"
}

test_install_unknown_argument_exits_2() {
  make_stubs noble
  setup_repo
  offline_pkg install --bogus
  assert_eq 2 "$RC"
}

test_help_exits_0_without_terminal() {
  make_stubs noble
  setup_repo
  offline_pkg --help
  assert_eq 0 "$RC"
  assert_contains "$OUT" "用法：offline-pkg.sh"
}

test_no_subcommand_without_terminal_exits_2() {
  make_stubs noble
  setup_repo
  offline_pkg
  assert_eq 2 "$RC"
}

test_unknown_option_subcommand_and_argument_exit_2() {
  make_stubs noble
  setup_repo
  offline_pkg --bogus
  assert_eq 2 "$RC" "未知選項"
  offline_pkg bogus
  assert_eq 2 "$RC" "未知子命令"
  offline_pkg build --bogus
  assert_eq 2 "$RC" "build 未知參數"
}

# 標籤是給操作者看的承諾：build 要連網；install 會停機、要提權。
test_subcommand_tags_are_pinned_in_help() {
  make_stubs noble
  setup_repo
  offline_pkg --help
  assert_eq "build [連網]
install [停機 提權]" "$(sed -n 's/^  \([a-z][a-z-]*\) *\(\[[^]]*\]\).*/\1 \2/p' <<<"$OUT")"
}

test_menu_shows_the_same_tags() {
  make_stubs noble
  setup_repo
  local rows
  rows=$(
    # shellcheck disable=SC2034 # offline-pkg.sh 讀它決定不跑 main
    OFFLINE_PKG_LIB=1
    # shellcheck source=offline-pkg.sh
    . "$REPO_COPY/offline-pkg.sh"
    menu_items
  )
  assert_contains "$rows" "build"
  assert_contains "$rows" "[連網]"
  assert_contains "$rows" "[停機 提權]"
}

# 隨 repo 出貨的 sets/docker.list：複製真實檔案進副本，不在測試裡另寫一份。
# 預期的套件名是 Docker 官方文件列出的 docker-ce 套組（literal，不從定義檔讀回來比）。
test_shipped_docker_set_builds_with_the_upstream_docker_packages() {
  make_stubs noble
  setup_repo
  cp "$REPO/sets/docker.list" "$REPO_COPY/sets/docker.list"
  offline_pkg build --set docker --release noble --dry-run
  assert_eq 0 "$RC" "結束碼；stderr：$ERR"
  assert_contains "$OUT$ERR" "docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin"
  assert_contains "$OUT$ERR" "--repo https://download.docker.com/linux/ubuntu"
}

run_tests
