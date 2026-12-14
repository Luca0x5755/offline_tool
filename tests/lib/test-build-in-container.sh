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
  # 加上游來源的寫入位置與容器資訊都導到 $T；BUILD_TEST=1 讓腳本在這些接縫變數缺漏時拒絕執行（不會寫到真的 /etc/apt）。
  mkdir -p "$T/etc-keyrings" "$T/etc-sources"
  printf "VERSION_CODENAME=noble\n" >"$T/os-release"
  export BUILD_TEST=1 BUILD_APT_KEYRING_DIR="$T/etc-keyrings" BUILD_APT_SOURCES_DIR="$T/etc-sources" BUILD_OS_RELEASE="$T/os-release"
  export HOST_UID=1234 HOST_GID=5678

  cat >"$T/bin/apt-get" <<'SH'
#!/usr/bin/env bash
echo "apt-get $*" >>"$CALLS"
[[ "$1" == install ]] || exit 0
[[ -z "${FAKE_APT_FAIL:-}" ]] || exit 100
for a in "$@"; do
  [[ "$a" == Dir::Cache::Archives=* ]] && dir=${a#Dir::Cache::Archives=}
done
# 沒有下載目錄的 install 是容器內裝取金鑰的工具：它會改動容器的 status（假裝裝了 curl），不下載東西。
if [[ -z "${dir:-}" ]]; then printf "Package: curl\n" >>"$BUILD_DPKG_STATUS"; exit 0; fi
mkdir -p "$dir/partial" && : >"$dir/lock"
# FAKE_DEBS_FROM_ARGS：依參數的「名稱=版本」造 .deb（沒寫版本就是 1.0），版本取自呼叫端傳進來的值。
if [[ -n "${FAKE_DEBS_FROM_ARGS:-}" ]]; then
  for a in "$@"; do
    [[ "$a" != install && "$a" =~ ^([a-z0-9][a-z0-9.+-]*)(=(.*))?$ ]] || continue
    printf "Package: %s\nVersion: %s\n" "${BASH_REMATCH[1]}" "${BASH_REMATCH[3]:-1.0}" >"$dir/${BASH_REMATCH[1]}_${BASH_REMATCH[3]:-1.0}_amd64.deb"
  done
fi
for spec in $FAKE_DEBS; do
  IFS='|' read -r file pkg ver <<<"$spec"
  printf 'Package: %s\nVersion: %s\n' "$pkg" "$ver" >"$dir/$file"
done
SH
  # 假 apt-cache madison：FAKE_MADISON 是版本清單（以空白分隔，新到舊），任何套件名都回這份清單。
  cat >"$T/bin/apt-cache" <<'SH'
#!/usr/bin/env bash
echo "apt-cache $*" >>"$CALLS"
[[ "$1" == madison ]] || exit 1
for v in ${FAKE_MADISON:-}; do printf "%10s | %s | http://archive.example/ubuntu noble/main amd64 Packages\n" "$2" "$v"; done
SH
  cat >"$T/bin/curl" <<'SH'
#!/usr/bin/env bash
# curl -fsSL 網址 -o 檔案：檔案內容是「金鑰 網址」。
echo "curl $*" >>"$CALLS"
while (( $# )); do [[ "$1" == -o ]] && { printf "KEY %s\n" "${*: -1}" >"$2"; }; shift; done
SH
  cat >"$T/bin/gpg" <<'SH'
#!/usr/bin/env bash
# --show-keys --with-colons 檔案：印主金鑰指紋（FAKE_GPG_FPR）與其後的子金鑰指紋；--dearmor -o 輸出 [輸入]：寫出輸出檔。
echo "gpg $*" >>"$CALLS"
case "$1" in
  --show-keys)
    printf "pub:-:4096:1:ABCDEF::::::scESC:\nfpr:::::::::%s:\nsub:-:4096:1:123456::::::s:\nfpr:::::::::SUBKEYFPR000:\n" "${FAKE_GPG_FPR:-}"
    [[ -z "${FAKE_GPG_EXTRA_PUB:-}" ]] || printf "pub:-:4096:1:EVIL01::::::scESC:\nfpr:::::::::EVILFPR000:\n" ;;
  --dearmor) printf "dearmored\n" >"$3" ;;
  *) exit 2 ;;
esac
SH
  cat >"$T/bin/dpkg" <<'SH'
#!/usr/bin/env bash
[[ "$1" == --print-architecture ]] || exit 2
echo "${FAKE_DPKG_ARCH:-amd64}"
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

# ---- 版本指定：名稱=模式 換成 madison 裡第一個（最新）符合的確切版本 ----

# 取 apt-get install 那一行的套件參數（最後一個 -o 選項之後）。
install_args() { grep "^apt-get install.*--download-only" "$CALLS" | sed 's/.* -o Dir::Cache::Archives=[^ ]* //'; }

test_version_pin_resolves_to_newest_matching_exact_version() {
  make_container_stubs
  FAKE_MADISON="5:27.3.0-1~ubuntu.24.04~noble 5:27.1.1-1~ubuntu.24.04~noble 5:26.1.3-1~ubuntu.24.04~noble" \
    FAKE_DEBS_FROM_ARGS=1 in_container "docker-ce=5:27.*"
  assert_eq 0 "$RC" "結束碼；stderr：$ERR"
  assert_eq "docker-ce=5:27.3.0-1~ubuntu.24.04~noble" "$(install_args)" "傳給 apt 的是確切版本，不是萬用字元"
  assert_contains "$(cat "$CALLS")" "apt-cache madison docker-ce"
}

test_versions_txt_records_the_chosen_version() {
  make_container_stubs
  FAKE_MADISON="5:27.3.0-1 5:26.1.3-1" FAKE_DEBS_FROM_ARGS=1 in_container "docker-ce=5:26.*" jq
  assert_eq 0 "$RC" "結束碼；stderr：$ERR"
  assert_eq "docker-ce 5:26.1.3-1
jq 1.0" "$(cat "$T/out/versions.txt")"
}

test_version_pin_without_wildcard_must_equal_the_whole_version() {
  make_container_stubs
  FAKE_MADISON="27.10.0-1 27.1.0-1" FAKE_DEBS_FROM_ARGS=1 in_container "foo=27.1.0-1"
  assert_eq 0 "$RC" "結束碼；stderr：$ERR"
  assert_eq "foo=27.1.0-1" "$(install_args)"
}

test_dotted_prefix_pin_does_not_match_a_longer_minor_version() {
  make_container_stubs
  FAKE_MADISON="27.10.0-1 27.1.2-1" FAKE_DEBS_FROM_ARGS=1 in_container "foo=27.1.*"
  assert_eq 0 "$RC" "結束碼；stderr：$ERR"
  assert_eq "foo=27.1.2-1" "$(install_args)" "27.1.* 不可誤中 27.10.0"
}

test_version_pin_without_match_fails_listing_available_versions_and_downloads_nothing() {
  make_container_stubs
  FAKE_MADISON="5:27.3.0-1 5:26.1.3-1" in_container "docker-ce=5:99.*"
  assert_eq 1 "$RC"
  assert_contains "$ERR" "docker-ce=5:99.*" "要說是哪個指定沒有符合"
  assert_contains "$ERR" "5:27.3.0-1" "要列出可用版本"
  assert_contains "$ERR" "5:26.1.3-1"
  assert_not_contains "$(cat "$CALLS")" "apt-get install"
  assert_no_file "$T/out/versions.txt"
}

test_pin_for_package_with_no_candidates_fails_saying_so() {
  make_container_stubs
  FAKE_MADISON="" in_container "nosuch=1.*"
  assert_eq 1 "$RC"
  assert_contains "$ERR" "nosuch"
  assert_not_contains "$(cat "$CALLS")" "apt-get install"
}

test_unpinned_package_goes_to_apt_as_is_without_madison() {
  make_container_stubs
  FAKE_DEBS="jq_1.7_amd64.deb|jq|1.7" in_container jq
  assert_eq "jq" "$(install_args)"
  assert_not_contains "$(cat "$CALLS")" "madison"
}

# ---- 上游來源：--repo 網址|金鑰網址|指紋|apt元件 ----

DOCKER_FPR=9DC858229FC7DD38854AE2D88D81803C0EBFCD88
REPO_ARG="https://download.docker.com/linux/ubuntu|https://download.docker.com/linux/ubuntu/gpg|$DOCKER_FPR|stable"

# 取 apt-get 的呼叫（只看子命令）與真正下載的那一行。
apt_get_verbs() { grep -o '^apt-get [a-z]*' "$CALLS" | tr '\n' ' '; }

test_repo_with_matching_fingerprint_adds_signed_source_before_the_second_update() {
  make_container_stubs
  FAKE_GPG_FPR=$DOCKER_FPR FAKE_DEBS="docker-ce_1_amd64.deb|docker-ce|1" in_container --repo "$REPO_ARG" docker-ce
  assert_eq 0 "$RC" "結束碼；stderr：$ERR"
  assert_eq "deb [arch=amd64 signed-by=$T/etc-keyrings/offline-pkg-1.gpg] https://download.docker.com/linux/ubuntu noble stable" \
    "$(cat "$T/etc-sources/offline-pkg-1.list")"
  assert_file "$T/etc-keyrings/offline-pkg-1.gpg"
  assert_contains "$(cat "$CALLS")" "curl -fsSL https://download.docker.com/linux/ubuntu/gpg"
  assert_eq "apt-get update apt-get install apt-get update apt-get install " "$(apt_get_verbs)" "更新 → 裝取金鑰的工具 → 加來源後再更新 → 下載"
}

test_repo_fingerprint_mismatch_fails_before_any_source_is_added() {
  make_container_stubs
  FAKE_GPG_FPR=0000000000000000000000000000000000000000 FAKE_DEBS="docker-ce_1_amd64.deb|docker-ce|1" \
    in_container --repo "$REPO_ARG" docker-ce
  assert_eq 1 "$RC"
  assert_contains "$ERR" "指紋" "要說是指紋不符"
  assert_contains "$ERR" "$DOCKER_FPR" "期望的指紋"
  assert_contains "$ERR" "0000000000000000000000000000000000000000" "實際取到的指紋"
  assert_no_file "$T/etc-sources/offline-pkg-1.list"
  assert_no_file "$T/etc-keyrings/offline-pkg-1.gpg"
  assert_not_contains "$(cat "$CALLS")" "--download-only"
  assert_no_file "$T/out/versions.txt"
}

test_repo_fingerprint_compare_ignores_case_and_spaces() {
  make_container_stubs
  FAKE_GPG_FPR="9dc8 5822 9fc7 dd38 854a e2d8 8d81 803c 0ebf cd88" FAKE_DEBS="docker-ce_1_amd64.deb|docker-ce|1" \
    in_container --repo "$REPO_ARG" docker-ce
  assert_eq 0 "$RC" "結束碼；stderr：$ERR"
}

test_without_repo_no_key_is_fetched_and_no_source_is_written() {
  make_container_stubs
  FAKE_DEBS="jq_1.7_amd64.deb|jq|1.7" in_container jq
  assert_eq 0 "$RC" "結束碼；stderr：$ERR"
  assert_eq "" "$(find "$T/etc-sources" "$T/etc-keyrings" -type f)"
  assert_not_contains "$(cat "$CALLS")" "curl"
  assert_not_contains "$(cat "$CALLS")" "gpg"
}

# 取金鑰的工具（curl、gnupg）只為容器內加來源用；status 的副本要在裝它們之前做，否則它們會被當成「系統已有」，
# 套件真正依賴它們時就不會進離線包。
test_pristine_status_is_copied_before_the_key_tools_are_installed() {
  make_container_stubs
  FAKE_GPG_FPR=$DOCKER_FPR FAKE_DEBS="docker-ce_1_amd64.deb|docker-ce|1" in_container --repo "$REPO_ARG" docker-ce
  assert_eq 0 "$RC" "結束碼；stderr：$ERR"
  assert_not_contains "$(cat "$T/pristine-status")" "curl" "副本不可含裝金鑰工具之後的狀態"
  assert_contains "$(cat "$T/status")" "curl" "（確認假 apt-get 真的改了容器的 status，這個測試才有意義）"
}

test_repo_source_uses_the_release_codename_and_architecture_of_the_container() {
  make_container_stubs
  printf 'VERSION_CODENAME=jammy\n' >"$T/os-release"
  FAKE_DPKG_ARCH=arm64 FAKE_GPG_FPR=$DOCKER_FPR FAKE_DEBS="docker-ce_1_arm64.deb|docker-ce|1" in_container --repo "$REPO_ARG" docker-ce
  assert_eq 0 "$RC" "結束碼；stderr：$ERR"
  assert_contains "$(cat "$T/etc-sources/offline-pkg-1.list")" "[arch=arm64 signed-by="
  assert_contains "$(cat "$T/etc-sources/offline-pkg-1.list")" " jammy stable"
}

test_malformed_repo_argument_is_a_usage_error_and_adds_nothing() {
  make_container_stubs
  in_container --repo "https://x|only-two-fields" docker-ce
  assert_eq 2 "$RC"
  assert_contains "$ERR" "--repo"
  assert_eq "" "$(ls -A "$T/etc-sources")"
}

# 寫入位置預設是真的 /etc/apt/...；測試（BUILD_TEST=1）若忘了指到 $T，就拒絕執行，不會寫到真的 /etc/apt。
test_under_test_the_apt_write_locations_must_be_redirected() {
  make_container_stubs
  unset BUILD_APT_KEYRING_DIR
  FAKE_GPG_FPR=$DOCKER_FPR in_container --repo "$REPO_ARG" docker-ce
  assert_eq 2 "$RC"
  assert_contains "$ERR" "BUILD_APT_KEYRING_DIR"
  assert_eq "" "$(cat "$CALLS")" "什麼都還沒做"
  make_container_stubs
  unset BUILD_APT_SOURCES_DIR
  in_container jq
  assert_eq 2 "$RC" "沒有 --repo 也一樣擋，缺接縫變數就是測試寫錯"
  assert_contains "$ERR" "BUILD_APT_SOURCES_DIR"
}

# 金鑰檔裡若多夾了別把主金鑰，dearmor 後 apt 會一併信任它：只核對第一個指紋不夠，主金鑰必須剛好一把。
test_repo_key_file_with_a_second_primary_key_is_rejected() {
  make_container_stubs
  FAKE_GPG_FPR=$DOCKER_FPR FAKE_GPG_EXTRA_PUB=1 FAKE_DEBS="docker-ce_1_amd64.deb|docker-ce|1" \
    in_container --repo "$REPO_ARG" docker-ce
  assert_eq 1 "$RC"
  assert_contains "$ERR" "主金鑰"
  assert_no_file "$T/etc-sources/offline-pkg-1.list"
  assert_no_file "$T/etc-keyrings/offline-pkg-1.gpg"
}

run_tests
