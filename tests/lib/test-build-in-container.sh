#!/usr/bin/env bash
# shellcheck source-path=SCRIPTDIR source-path=SCRIPTDIR/.. disable=SC2031
# SC2031：$T 由 run_tests 在每個測試的子 shell 內設定，測試本身就跑在那個子 shell 裡。
# lib/build-in-container.sh 的行程層級測試：PATH 前放假 apt-get、dpkg-deb、chown，只看輸出目錄與呼叫紀錄。
# 真的 apt 解析出什麼相依，要真容器才驗；這裡只釘住傳給 apt 的選項與產出的檔案格式。
# 執行：bash tests/lib/test-build-in-container.sh（Linux／WSL）
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/../assert.sh"

# 假指令放 $T/bin：apt-get 依 FAKE_DEBS（「檔名|套件名|版本」以空白分隔）在 Dir::Cache::Archives 放假 .deb，
# 內容就是它的控制欄位，假 dpkg-deb 再從內容讀回；chown 只記錄，不真的換擁有者。
make_container_stubs() {
  mkdir -p "$T/bin" "$T/out"
  : >"$T/calls"
  printf 'Package: base-files\nStatus: install ok installed\n' >"$T/status"
  export CALLS="$T/calls" PATH="$T/bin:$PATH"
  export BUILD_DPKG_STATUS="$T/status" BUILD_PRISTINE_STATUS="$T/pristine-status"
  export HOST_UID=1234 HOST_GID=5678

  cat >"$T/bin/apt-get" <<'SH'
#!/usr/bin/env bash
echo "apt-get $*" >>"$CALLS"
[[ "$1" == install ]] || exit 0
[[ -z "${FAKE_APT_FAIL:-}" ]] || exit 100
for a in "$@"; do
  [[ "$a" == Dir::Cache::Archives=* ]] && dir=${a#Dir::Cache::Archives=}
done
mkdir -p "$dir/partial" && : >"$dir/lock"
for spec in $FAKE_DEBS; do
  IFS='|' read -r file pkg ver <<<"$spec"
  printf 'Package: %s\nVersion: %s\n' "$pkg" "$ver" >"$dir/$file"
done
SH
  cat >"$T/bin/dpkg-deb" <<'SH'
#!/usr/bin/env bash
# dpkg-deb -f 檔案 欄位：印出欄位的值
[[ "$1" == -f ]] || exit 2
sed -n "s/^$3: //p" "$2"
SH
  cat >"$T/bin/chown" <<'SH'
#!/usr/bin/env bash
echo "chown $*" >>"$CALLS"
SH
  chmod +x "$T/bin/"*
}

# in_container 套件...：以非 root 跑腳本，輸出目錄是 $T/out；結果放在 RC、ERR。
in_container() {
  "$REPO/lib/build-in-container.sh" "$T/out" "$@" >"$T/stdout" 2>"$T/err"
  RC=$?
  ERR="$(cat "$T/err")"
}

test_downloads_with_pristine_status_and_no_recommends() {
  make_container_stubs
  FAKE_DEBS="jq_1.7_amd64.deb|jq|1.7" in_container jq curl
  assert_eq 0 "$RC" "結束碼；stderr：$ERR"
  local line
  line=$(grep '^apt-get install' "$CALLS")
  assert_contains "$line" "--download-only"
  assert_contains "$line" "--no-install-recommends"
  assert_contains "$line" "-o Dir::State::status=$T/pristine-status"
  assert_contains "$line" "-o Dir::Cache::Archives=$T/out"
  assert_eq "jq curl" "${line##* -o Dir::Cache::Archives="$T"/out }" "套件名接在選項之後"
}

test_pristine_status_is_a_copy_of_the_container_status() {
  make_container_stubs
  FAKE_DEBS="jq_1.7_amd64.deb|jq|1.7" in_container jq
  assert_eq "$(cat "$T/status")" "$(cat "$T/pristine-status")" "不可用空的 status，否則 essential 套件全被抓進來"
}

test_updates_package_index_before_downloading() {
  make_container_stubs
  FAKE_DEBS="jq_1.7_amd64.deb|jq|1.7" in_container jq
  assert_eq "apt-get update
apt-get install" "$(grep -o '^apt-get [a-z]*' "$CALLS")"
}

test_versions_come_from_deb_control_data_not_file_name() {
  make_container_stubs
  FAKE_DEBS="docker-ce_5%3a27.1.1-1_amd64.deb|docker-ce|5:27.1.1-1 jq_1.7_amd64.deb|jq|1.7" in_container docker-ce
  assert_eq 0 "$RC" "結束碼；stderr：$ERR"
  assert_eq "docker-ce 5:27.1.1-1
jq 1.7" "$(cat "$T/out/versions.txt")"
}

test_sha256sums_covers_every_deb_in_sha256sum_format() {
  make_container_stubs
  FAKE_DEBS="a_1_amd64.deb|a|1 b_2_amd64.deb|b|2" in_container a
  assert_eq 0 "$RC" "結束碼；stderr：$ERR"
  assert_eq "$(cd "$T/out" && sha256sum a_1_amd64.deb b_2_amd64.deb)" "$(cat "$T/out/SHA256SUMS")"
  (cd "$T/out" && sha256sum -c --quiet SHA256SUMS) || _t_fail "sha256sum -c 驗不過"
}

test_leaves_only_debs_and_the_two_manifests() {
  make_container_stubs
  FAKE_DEBS="a_1_amd64.deb|a|1" in_container a
  assert_eq "SHA256SUMS
a_1_amd64.deb
versions.txt" "$(find "$T/out" -mindepth 1 -printf "%f\n" | LC_ALL=C sort)" "apt 留下的 lock 與 partial 要清掉"
}

test_hands_output_back_to_the_operator() {
  make_container_stubs
  FAKE_DEBS="a_1_amd64.deb|a|1" in_container a
  assert_contains "$(cat "$CALLS")" "chown -R 1234:5678 $T/out"
}

test_apt_failure_exits_non_zero_without_manifests() {
  make_container_stubs
  FAKE_APT_FAIL=1 in_container jq
  assert_eq 1 "$RC"
  assert_contains "$ERR" "apt-get"
  assert_no_file "$T/out/versions.txt"
  assert_no_file "$T/out/SHA256SUMS"
}

# apt 失敗時容器內已有 root 擁有的 lock、partial；不還給操作者，主機端清暫存目錄時刪不掉。
test_hands_output_back_even_when_apt_fails() {
  make_container_stubs
  FAKE_APT_FAIL=1 in_container jq
  assert_eq 1 "$RC"
  assert_contains "$(cat "$CALLS")" "chown -R 1234:5678 $T/out"
}

test_fails_when_nothing_was_downloaded() {
  make_container_stubs
  FAKE_DEBS="" in_container jq
  assert_eq 1 "$RC"
  assert_contains "$ERR" ".deb"
  assert_no_file "$T/out/versions.txt"
}

test_requires_host_owner_to_hand_files_back() {
  make_container_stubs
  unset HOST_UID
  FAKE_DEBS="a_1_amd64.deb|a|1" in_container a
  assert_eq 2 "$RC"
  assert_contains "$ERR" "HOST_UID"
}

run_tests
