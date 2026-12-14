#!/usr/bin/env bash
# 在 ubuntu:<版本代號> 容器內執行（由 offline-pkg.sh build 以唯讀方式掛進容器，不要在有網路的電腦上直接跑）。
# 用法：build-in-container.sh 輸出目錄 套件名...
# 解析相依、下載 .deb，再在輸出目錄寫出 versions.txt 與 SHA256SUMS，最後把輸出目錄還給操作者。
# 環境變數：
#   HOST_UID、HOST_GID  必填，操作者的 uid／gid；容器內是 root，結束前把輸出目錄 chown 回去。
#   BUILD_DPKG_STATUS、BUILD_PRISTINE_STATUS  測試接縫：容器原始的 dpkg status 與它的副本路徑。
# 結束碼：0 完成、1 失敗、2 用法錯誤。
set -euo pipefail

die() { printf '✗ %s\n' "$1" >&2; shift; if (($#)); then printf '%s\n' "$@" >&2; fi; exit "${DIE_CODE:-1}"; }

out=${1:-}
shift || true
[[ -n "$out" && $# -gt 0 ]] || DIE_CODE=2 die "用法：build-in-container.sh 輸出目錄 套件名..."
[[ -n "${HOST_UID:-}" && -n "${HOST_GID:-}" ]] || DIE_CODE=2 die "缺少環境變數 HOST_UID、HOST_GID" "    要把輸出目錄還給操作者，才不會留下 root 的檔案"
[[ -d "$out" ]] || die "輸出目錄不存在：$out"

# 成功或失敗都要還給操作者：失敗時 apt 已留下 root 的 lock 與 partial，不還的話主機端刪不掉暫存目錄。
hand_back() { chown -R "$HOST_UID:$HOST_GID" "$out"; }
trap hand_back EXIT

status_src=${BUILD_DPKG_STATUS:-/var/lib/dpkg/status}
status_copy=${BUILD_PRISTINE_STATUS:-/tmp/pristine-status}

apt-get update -qq || die "apt-get update 失敗" "    確認有網路的電腦能連上 Ubuntu 軟體源"

# 用容器原始的 status（不是 /dev/null，否則 essential 套件全被抓進來），
# 只下載這個乾淨系統上還缺的套件；不用 apt-cache depends --recurse，它會列出所有替代項與虛擬套件提供者。
cp "$status_src" "$status_copy"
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

