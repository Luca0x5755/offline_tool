#!/usr/bin/env bash
# 離線包共用邏輯：本機版本、離線包檔名、打包、檢查、安全解包。
# 入口腳本 offline-pkg.sh 在 lib/ops-lib.sh 之後 source 本檔。只定義函式，source 時沒有副作用。
# 函式失敗時在 stderr 說明原因並回非 0，由呼叫端決定怎麼收尾（記 fail 或 die）。

# offline_release：印出本機的「版本代號-架構」，例 noble-amd64。
# os-release 路徑可由 OFFLINE_OS_RELEASE 覆寫（測試用）。
offline_release() {
  local f=${OFFLINE_OS_RELEASE:-/etc/os-release} codename arch
  codename=$(sed -n 's/^VERSION_CODENAME=//p' "$f" 2>/dev/null | tr -d '"' | tail -n1)
  [[ "$codename" =~ ^[a-z]+$ ]] || { echo "✗ 讀不出 Ubuntu 版本代號（$f 的 VERSION_CODENAME）" >&2; return 1; }
  arch=$(dpkg --print-architecture 2>/dev/null) || arch=""
  [[ "$arch" =~ ^[a-z0-9]+$ ]] || { echo "✗ 讀不出本機架構（dpkg --print-architecture）" >&2; return 1; }
  printf '%s-%s\n' "$codename" "$arch"
}

# bundle_name 名稱 版本：離線包的標準檔名，例 web-offline-noble-amd64.tar.gz。
bundle_name() { printf '%s-offline-%s.tar.gz\n' "$1" "$2"; }

# bundle_release 名稱 路徑：從標準檔名讀出「版本代號-架構」；不是 <名稱>-offline-<代號>-<架構>.tar.gz 回非 0。
bundle_release() {
  local base=${2##*/}
  [[ "$base" =~ ^"$1"-offline-([a-z]+-[a-z0-9]+)\.tar\.gz$ ]] || return 1
  printf '%s\n' "${BASH_REMATCH[1]}"
}

# check_offline_tar 檔案：確認離線包可以安全解開——gzip tar、至少一個 .deb、每個條目都是扁平的 .deb 檔名或固定檔名 versions.txt／SHA256SUMS
# （只含 [A-Za-z0-9._+~%-]，%3a 是 epoch 的檔名編碼；./x.deb、sub/x.deb、../x.deb、/abs/x.deb 都被拒絕），
# 且每個條目都是一般檔案（拒絕 symlink、hardlink、目錄、裝置）。
check_offline_tar() {
  local f=$1 names types name t i=0
  [[ -f "$f" ]] || { echo "✗ 找不到離線包：$f" >&2; return 1; }
  gzip -t "$f" 2>/dev/null || { echo "✗ 不是 gzip 壓縮檔：$f" >&2; return 1; }
  names="$(tar tzf "$f" 2>/dev/null)" || { echo "✗ 無法讀取 tar 內容：$f" >&2; return 1; }
  types="$(tar tvzf "$f" 2>/dev/null | cut -c1)" || { echo "✗ 無法讀取 tar 內容：$f" >&2; return 1; }
  [[ -n "$names" ]] || { echo "✗ 離線包內沒有任何 .deb：$f" >&2; return 1; }
  if (($(wc -l <<<"$names") != $(wc -l <<<"$types"))); then
    echo "✗ tar 條目數不一致，拒絕解包：$f" >&2
    return 1
  fi
  while IFS= read -r name; do
    [[ "$name" =~ ^[A-Za-z0-9._+~%-]+\.deb$ || "$name" == versions.txt || "$name" == SHA256SUMS ]] ||
      { echo "✗ 離線包含不合規的條目（只接受扁平的 .deb、versions.txt、SHA256SUMS）：$name" >&2; return 1; }
  done <<<"$names"
  grep -q '\.deb$' <<<"$names" || { echo "✗ 離線包內沒有任何 .deb：$f" >&2; return 1; }
  while IFS= read -r t; do
    i=$((i + 1))
    [[ "$t" == "-" ]] ||
      { echo "✗ 離線包的條目不是一般檔案（類型 $t）：$(sed -n "${i}p" <<<"$names")" >&2; return 1; }
  done <<<"$types"
}

# unpack_offline_tar 離線包 目錄：先複製成私有副本再檢查、解包，避免檢查通過後原檔被換掉（TOCTOU）。
# 失敗回非 0，由呼叫端清除目錄。
unpack_offline_tar() {
  local copy="$2/.offline.tar.gz"
  if ! cp "$1" "$copy" || ! check_offline_tar "$copy" || ! tar xzf "$copy" -C "$2" --no-same-owner; then
    rm -f "$copy"
    return 1
  fi
  rm -f "$copy"
}

# pack_offline 來源目錄 輸出：把來源目錄內的 *.deb，以及存在的 versions.txt、SHA256SUMS，打成扁平的 tar.gz。先寫同目錄的暫存檔、
# 檢查通過才 mv 過去；任何一步失敗都清掉暫存檔，既有的輸出檔原樣保留。
pack_offline() {
  local src=$1 out=$2 f tmp names=()
  for f in "$src"/*.deb; do
    [[ -e "$f" ]] && names+=("${f##*/}")
  done
  ((${#names[@]})) || { echo "✗ $src 內沒有任何 .deb，不打包" >&2; return 1; }
  for f in versions.txt SHA256SUMS; do
    [[ -f "$src/$f" ]] && names+=("$f")
  done
  mkdir -p "$(dirname "$out")" || return 1
  tmp="$(mktemp "$out.XXXXXX")" || return 1
  if tar czf "$tmp" -C "$src" -- "${names[@]}" && check_offline_tar "$tmp" && chmod 644 "$tmp" && mv -f "$tmp" "$out"; then
    return 0
  fi
  rm -f "$tmp"
  echo "✗ 打包失敗，未產生 $out（既有檔案保持原樣）" >&2
  return 1
}
