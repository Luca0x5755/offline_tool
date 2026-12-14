#!/usr/bin/env bash
# shellcheck source-path=SCRIPTDIR source-path=SCRIPTDIR/.. disable=SC2031
# SC2031：$T 由 run_tests 在每個測試的子 shell 內設定，測試本身就跑在那個子 shell 裡。
# lib/offline.sh 的函式測試：離線包的安全檢查與檔名解析。
# 執行：bash tests/lib/test-offline.sh（Linux／WSL）
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/../assert.sh"
# shellcheck source=lib/offline.sh
. "$REPO/lib/offline.sh"

# tar_of 輸出 來源目錄 條目...：從來源目錄打一個 tar.gz。
tar_of() { local out=$1 src=$2; shift 2; tar czf "$out" -C "$src" -- "$@"; }

rejects() { # rejects 檔案 理由片段
  local err
  if err=$(check_offline_tar "$1" 2>&1); then _t_fail "應被拒絕：$1"; fi
  assert_contains "$err" "$2"
}

test_accepts_flat_debs_including_epoch_encoding() {
  mkdir "$T/s" && touch "$T/s/a_1.0_amd64.deb" "$T/s/b_1%3a2.0+x~1_all.deb"
  tar_of "$T/ok.tar.gz" "$T/s" a_1.0_amd64.deb b_1%3a2.0+x~1_all.deb
  check_offline_tar "$T/ok.tar.gz" || _t_fail "合規的離線包被拒絕"
}

test_rejects_entry_in_subdirectory() {
  mkdir -p "$T/s/sub" && touch "$T/s/sub/a.deb"
  tar_of "$T/x.tar.gz" "$T/s" sub/a.deb
  rejects "$T/x.tar.gz" "不合規的條目"
}

test_rejects_dot_slash_entry() {
  mkdir "$T/s" && touch "$T/s/a.deb"
  tar_of "$T/x.tar.gz" "$T/s" ./a.deb
  rejects "$T/x.tar.gz" "不合規的條目"
}

test_rejects_parent_traversal_entry() {
  mkdir -p "$T/s/in" && touch "$T/s/a.deb"
  # -P：GNU tar 預設會去掉開頭的 ../，要保留才造得出惡意條目。
  (cd "$T/s/in" && tar czPf "$T/x.tar.gz" ../a.deb)
  rejects "$T/x.tar.gz" "不合規的條目"
}

test_rejects_symlink_entry() {
  mkdir "$T/s" && ln -s /etc/passwd "$T/s/a.deb"
  tar_of "$T/x.tar.gz" "$T/s" a.deb
  rejects "$T/x.tar.gz" "不是一般檔案"
}

test_rejects_non_deb_entry() {
  mkdir "$T/s" && touch "$T/s/run.sh"
  tar_of "$T/x.tar.gz" "$T/s" run.sh
  rejects "$T/x.tar.gz" "不合規的條目"
}

test_rejects_plain_tar_without_gzip() {
  mkdir "$T/s" && touch "$T/s/a.deb"
  tar cf "$T/x.tar.gz" -C "$T/s" a.deb
  rejects "$T/x.tar.gz" "不是 gzip"
}

test_accepts_versions_and_sha256sums_next_to_debs() {
  mkdir "$T/s" && touch "$T/s/a.deb" "$T/s/versions.txt" "$T/s/SHA256SUMS"
  tar_of "$T/ok.tar.gz" "$T/s" a.deb versions.txt SHA256SUMS
  check_offline_tar "$T/ok.tar.gz" || _t_fail "含 versions.txt 與 SHA256SUMS 的離線包被拒絕"
}

test_rejects_bundle_without_any_deb() {
  mkdir "$T/s" && touch "$T/s/versions.txt" "$T/s/SHA256SUMS"
  tar_of "$T/x.tar.gz" "$T/s" versions.txt SHA256SUMS
  rejects "$T/x.tar.gz" "沒有任何 .deb"
}

test_rejects_look_alike_of_the_fixed_names() {
  mkdir "$T/s" && touch "$T/s/a.deb" "$T/s/versions.txt.bak"
  tar_of "$T/x.tar.gz" "$T/s" a.deb versions.txt.bak
  rejects "$T/x.tar.gz" "不合規的條目"
}

test_pack_includes_versions_and_sha256sums_when_present() {
  mkdir "$T/s" && touch "$T/s/a.deb" "$T/s/versions.txt" "$T/s/SHA256SUMS"
  pack_offline "$T/s" "$T/out.tar.gz" || _t_fail "打包失敗"
  assert_eq "SHA256SUMS
a.deb
versions.txt" "$(tar tzf "$T/out.tar.gz" | LC_ALL=C sort)"
}

test_rejects_empty_tar() {
  mkdir "$T/s"
  tar czf "$T/x.tar.gz" -C "$T/s" -T /dev/null
  rejects "$T/x.tar.gz" "沒有任何 .deb"
}

test_unpack_leaves_nothing_but_debs() {
  mkdir "$T/s" "$T/out" && touch "$T/s/a.deb"
  tar_of "$T/ok.tar.gz" "$T/s" a.deb
  unpack_offline_tar "$T/ok.tar.gz" "$T/out" || _t_fail "解包失敗"
  assert_eq "a.deb" "$(ls -A "$T/out")"
}

test_pack_keeps_existing_output_when_no_debs() {
  mkdir "$T/empty" && echo old >"$T/out.tar.gz"
  if pack_offline "$T/empty" "$T/out.tar.gz" 2>/dev/null; then _t_fail "沒有 .deb 卻打包成功"; fi
  assert_eq old "$(cat "$T/out.tar.gz")"
}

test_bundle_release_reads_codename_and_arch() {
  assert_eq noble-amd64 "$(bundle_release docker /x/dist/docker-offline-noble-amd64.tar.gz)"
}

test_bundle_release_rejects_other_names() {
  local n
  for n in docker.tar.gz docker-offline-noble.tar.gz nginx-offline-noble-amd64.tar.gz docker-offline-noble-amd64.tgz; do
    if bundle_release docker "$n" >/dev/null; then _t_fail "不該讀得出版本：$n"; fi
  done
}

# 安裝改走 apt 暫存來源（ADR 0003），一次 dpkg 安裝全部 .deb 的舊路徑與其相依解析函式不該再被載入。
test_removed_dpkg_path_helpers_are_not_defined() {
  local f
  for f in install_debs resolve_deps parse_dep_pkgs download_debs; do
    if declare -F "$f" >/dev/null; then _t_fail "不該再定義：$f"; fi
  done
}

run_tests
