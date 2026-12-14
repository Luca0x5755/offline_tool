#!/usr/bin/env bash
# 在 ubuntu:<版本代號> 容器內執行（由 offline-pkg.sh build 以唯讀方式掛進容器，不要在有網路的電腦上直接跑）。
# 用法：build-in-container.sh 輸出目錄 [--repo 網址|金鑰網址|指紋|apt元件]... 套件名[=版本]...
#   --repo      加入一個上游 apt 來源（只加在這個容器內）：先取金鑰、核對指紋、相符才寫入來源；可重複。
#               最後一欄是 apt 來源行的 component（如 stable），不是套件組。
#   名稱=版本   版本可含 epoch 與 * ? 萬用字元，以 apt-cache madison 列出的完整版本字串做 glob 比對，
#               換成最新的確切版本再交給 apt；沒有符合者列出可用版本後失敗。
# 解析相依、下載 .deb，再在輸出目錄寫出 versions.txt 與 SHA256SUMS，最後把輸出目錄還給操作者。
# 環境變數：
#   HOST_UID、HOST_GID  必填，操作者的 uid／gid；容器內是 root，結束前把輸出目錄 chown 回去。
#   BUILD_DPKG_STATUS、BUILD_PRISTINE_STATUS  測試接縫：容器原始的 dpkg status 與它的副本路徑。
#   BUILD_APT_KEYRING_DIR（預設 /etc/apt/keyrings）、BUILD_APT_SOURCES_DIR（預設 /etc/apt/sources.list.d）、
#   BUILD_OS_RELEASE（預設 /etc/os-release）  測試接縫：加上游來源時寫入與讀取的位置。
#   BUILD_TEST=1  測試標記：設了就要求前兩個接縫變數都已指到別處，缺任一個直接結束碼 2，測試不可能寫到真的 /etc/apt。
# 結束碼：0 完成、1 失敗、2 用法錯誤。
set -euo pipefail

die() { printf '✗ %s\n' "$1" >&2; shift; if (($#)); then printf '%s\n' "$@" >&2; fi; exit "${DIE_CODE:-1}"; }

out=${1:-}
shift || true
repos=()
while [[ "${1:-}" == --repo ]]; do
  [[ -n "${2:-}" && "$2" =~ ^[^\|]+\|[^\|]+\|[^\|]+\|[^\|]+$ ]] ||
    DIE_CODE=2 die "--repo 的參數要是 網址|金鑰網址|指紋|apt元件：${2:-（缺少）}"
  repos+=("$2")
  shift 2
done
[[ -n "$out" && $# -gt 0 ]] || DIE_CODE=2 die "用法：build-in-container.sh 輸出目錄 [--repo 網址|金鑰網址|指紋|apt元件]... 套件名[=版本]..."
[[ -n "${HOST_UID:-}" && -n "${HOST_GID:-}" ]] || DIE_CODE=2 die "缺少環境變數 HOST_UID、HOST_GID" "    要把輸出目錄還給操作者，才不會留下 root 的檔案"
if [[ "${BUILD_TEST:-}" == 1 ]]; then
  [[ -n "${BUILD_APT_KEYRING_DIR:-}" ]] || DIE_CODE=2 die "測試中缺少 BUILD_APT_KEYRING_DIR" "    不指到別處會寫進真的 /etc/apt"
  [[ -n "${BUILD_APT_SOURCES_DIR:-}" ]] || DIE_CODE=2 die "測試中缺少 BUILD_APT_SOURCES_DIR" "    不指到別處會寫進真的 /etc/apt"
fi
[[ -d "$out" ]] || die "輸出目錄不存在：$out"

# 成功或失敗都要還給操作者：失敗時 apt 已留下 root 的 lock 與 partial，不還的話主機端刪不掉暫存目錄。
# 暫存的金鑰檔（keytmp，加上游來源時才有）一併清掉，各條失敗路徑都不留。
hand_back() { rm -f "${keytmp:-}"; chown -R "$HOST_UID:$HOST_GID" "$out"; }
keytmp=""
trap hand_back EXIT

status_src=${BUILD_DPKG_STATUS:-/var/lib/dpkg/status}
status_copy=${BUILD_PRISTINE_STATUS:-/tmp/pristine-status}
keyring_dir=${BUILD_APT_KEYRING_DIR:-/etc/apt/keyrings}
sources_dir=${BUILD_APT_SOURCES_DIR:-/etc/apt/sources.list.d}
os_release=${BUILD_OS_RELEASE:-/etc/os-release}

# 用容器原始的 status（不是 /dev/null，否則 essential 套件全被抓進來），只下載這個乾淨系統上還缺的套件；
# 副本要在裝取金鑰的工具之前做：之後裝進容器的 curl、gnupg 不該被當成「系統已有」，否則套件真的依賴它們時不會進離線包。
# 不用 apt-cache depends --recurse，它會列出所有替代項與虛擬套件提供者。
cp "$status_src" "$status_copy"

apt-get update -qq || die "apt-get update 失敗" "    確認有網路的電腦能連上 Ubuntu 軟體源"

# 上游來源：取金鑰、核對指紋，相符才把金鑰與來源行寫進容器的 apt 設定，再更新一次索引。
# 指紋不符就在寫入任何東西之前失敗：金鑰網址被換掉或被中間人改過時，不會信任它簽的套件。
if ((${#repos[@]})); then
  apt-get install -y -qq --no-install-recommends ca-certificates curl gnupg >/dev/null ||
    die "安裝取金鑰所需的工具失敗（ca-certificates、curl、gnupg）"
  mkdir -p "$keyring_dir" "$sources_dir"
  # shellcheck disable=SC1090 # os-release 是系統檔，路徑可由測試接縫改
  codename=$(. "$os_release" && printf '%s' "${VERSION_CODENAME:-}")
  [[ -n "$codename" ]] || die "讀不出容器的版本代號：$os_release"
  arch=$(dpkg --print-architecture)
  keytmp=$(mktemp)
  n=0
  for repo in "${repos[@]}"; do
    n=$((n + 1))
    IFS='|' read -r url key_url want_fpr component <<<"$repo"
    curl -fsSL "$key_url" -o "$keytmp" || die "取不到金鑰：$key_url" "    確認有網路的電腦能連上這個網址"
    # 金鑰檔裡的主金鑰必須剛好一把：多夾一把的話，dearmor 後 apt 會一併信任它，只核對第一個指紋擋不住。
    primary_count=$(gpg --show-keys --with-colons "$keytmp" | awk -F: '$1 == "pub" {n++} END {print n + 0}') ||
      die "讀不出金鑰內容：$key_url"
    if [[ "$primary_count" != 1 ]]; then
      die "金鑰檔裡有 $primary_count 把主金鑰，應該剛好一把，不加入來源：$url" "    金鑰網址的內容可能被換掉"
    fi
    got_fpr=$(gpg --show-keys --with-colons "$keytmp" | awk -F: '$1 == "fpr" && !seen {print $10; seen = 1}') ||
      die "讀不出金鑰指紋：$key_url"
    want_norm=$(printf '%s' "$want_fpr" | tr -d '[:space:]' | tr '[:lower:]' '[:upper:]')
    got_norm=$(printf '%s' "$got_fpr" | tr -d '[:space:]' | tr '[:lower:]' '[:upper:]')
    if [[ -z "$got_norm" || "$got_norm" != "$want_norm" ]]; then
      rm -f "$keytmp"
      die "金鑰指紋不符，不加入來源：$url" "    期望：$want_norm" "    實際：${got_norm:-（讀不到）}" \
        "    金鑰網址的內容可能被換掉；確認套件定義檔裡的指紋出處後再重跑"
    fi
    gpg --dearmor -o "$keyring_dir/offline-pkg-$n.gpg" "$keytmp" || die "轉換金鑰失敗：$key_url"
    printf 'deb [arch=%s signed-by=%s] %s %s %s\n' "$arch" "$keyring_dir/offline-pkg-$n.gpg" "$url" "$codename" "$component" \
      >"$sources_dir/offline-pkg-$n.list"
  done
  rm -f "$keytmp"
  apt-get update -qq || die "加入上游來源後 apt-get update 失敗" "    確認有網路的電腦能連上來源網址"
fi

# 套件參數裡的「名稱=模式」換成確切版本：模式用 shell 的 glob 比對 madison 列出的完整版本字串（含 epoch，新到舊）。
# 使用者寫什麼就比對什麼，不另推導 MAJOR／MINOR 前綴：27.1.* 不會中 27.10.x，因為點號是模式的一部分。
# 沒有符合的版本時列出可用版本後失敗，不下載任何東西。
resolved=()
for arg in "$@"; do
  if [[ "$arg" != *=* ]]; then resolved+=("$arg"); continue; fi
  name=${arg%%=*}
  pattern=${arg#*=}
  available=()
  while IFS= read -r ver; do
    if [[ -n "$ver" ]]; then available+=("$ver"); fi
  done < <(apt-cache madison "$name" | awk -F' [|] ' '{print $2}')
  chosen=""
  for ver in ${available[@]+"${available[@]}"}; do
    # shellcheck disable=SC2053 # 模式要當 glob 用，不加引號是故意的
    if [[ "$ver" == $pattern ]]; then chosen=$ver; break; fi
  done
  if [[ -z "$chosen" ]]; then
    printf '✗ 沒有符合的版本：%s\n' "$arg" >&2
    if ((${#available[@]})); then
      printf '    %s 可用的版本（新到舊）：\n' "$name" >&2
      printf '      %s\n' "${available[@]}" >&2
    else
      printf '    %s 在這個版本代號的軟體源裡沒有任何候選版本\n' "$name" >&2
    fi
    exit 1
  fi
  resolved+=("$name=$chosen")
done
set -- "${resolved[@]}"

apt-get install --download-only --no-install-recommends -y \
  -o "Dir::State::status=$status_copy" \
  -o "Dir::Cache::Archives=$out" \
  "$@" || die "apt-get install --download-only 失敗" "    確認套件名與版本在這個版本代號的軟體源裡"

# apt 在下載目錄留下的鎖與暫存目錄不屬於離線包。
rm -rf -- "$out/lock" "$out/partial"

debs=()
for f in "$out"/*.deb; do
  [[ -e "$f" ]] && debs+=("$f")
done
((${#debs[@]})) || die "沒有下載到任何 .deb" "    套件可能已經在乾淨的 ${status_src##*/} 裡了"

# 版本從 .deb 的控制資料讀，不從檔名猜（檔名裡 epoch 的冒號被編碼成 %3a）。
versions=""
for f in "${debs[@]}"; do
  pkg=$(dpkg-deb -f "$f" Package) || die "讀不出套件名：${f##*/}"
  ver=$(dpkg-deb -f "$f" Version) || die "讀不出版本：${f##*/}"
  versions+="$pkg $ver"$'\n'
done
printf '%s' "$versions" | LC_ALL=C sort >"$out/versions.txt"
(cd "$out" && sha256sum -- *.deb >SHA256SUMS) || die "產生 SHA256SUMS 失敗"

