#!/usr/bin/env bash
#/ 用法：docker.sh [子命令] [選項]
#/ 在【有網路的電腦】打包 Docker 離線包，連同 repo 帶到【離線主機】安裝並啟用 Docker。
#/ 不帶參數且有終端機時進入選單；帶子命令時直接執行（可供排程與其他腳本呼叫）。
#/
#/ 子命令：
#/   build   [連網] 打包 Docker 離線包
#/   install [提權] 安裝並啟用 Docker
#/
#/ 子命令名稱後的 [..] 是標籤，提醒挑選前該知道的事。
#/
#/ build：在【有網路的電腦】執行，打包 docker.io、docker-compose-v2 與全部相依的 .deb；
#/ 離線包只能裝在同一個 Ubuntu 版本代號與架構的離線主機上。沒有終端機時要 --tar。
#/   --tar 路徑   離線包輸出路徑，檔名須是 docker-offline-<版本代號>-<架構>.tar.gz（終端機上預設 dist/ 下）
#/   --dry-run    只印將執行的指令，不下載、不打包
#/
#/ install：在【離線主機】執行，先列出將安裝的套件再確認。沒有終端機時要 --tar 與 -y。
#/   --tar 路徑   離線包路徑，檔名的版本代號與架構須與本機相同（終端機上預設 dist/ 下）
#/   -y           不問就安裝（無人值守用）
#/   --dry-run    只印將執行的指令，不確認、不安裝
#/
#/ 環境變數 DOCKER_OFFLINE_TAR 可代替 --tar。
#/
#/ 選項：
#/   -h, --help   顯示這份說明
#/
#/ 結束碼：0 完成、1 失敗或操作者取消、2 用法錯誤
#
# Docker 離線安裝腳本（ops-script 結構；說明與排查見 README.md）。
#   - 子命令表就是上方的 `#/` 行：--help 逐字印出它們，選單與分派解析同一批行。
#   - ops-lib 在 lib/ops-lib.sh，離線包共用邏輯在 lib/offline.sh（ADR 0001：整個 repo 帶到離線主機）。
#   - 測試接縫：DOCKER_LIB=1。

# 拒絕被 source：set -e 與 exit 會汙染操作者的 shell。要載入請用測試接縫。
# 守衛放在 set 之前，被擋時呼叫端的 shell 選項不會被動到。
if [[ "${BASH_SOURCE[0]}" != "$0" && "${DOCKER_LIB:-}" != "1" ]]; then
  printf '✗ 不可 source 這支腳本\n    請直接執行；要在測試中載入函式，設定 DOCKER_LIB=1\n' >&2
  return 1
fi

# 嚴格模式只是安全網：重要的失敗一律自己攔下、用 die 回報，不靠 set -e 報錯。
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
for _lib in ops-lib offline; do
  if [[ ! -f "$REPO_DIR/lib/$_lib.sh" ]]; then
    printf '✗ 缺少 lib/%s.sh\n    這支腳本要和整個 repo 一起帶（含 lib/ 目錄），不能只帶單一檔案\n' "$_lib" >&2
    exit 1
  fi
done
# shellcheck source=lib/ops-lib.sh
. "$REPO_DIR/lib/ops-lib.sh"
# shellcheck source=lib/offline.sh
. "$REPO_DIR/lib/offline.sh"

# 絕對路徑：腳本中途 cd 之後，--help、選單與分派仍讀得到自己。
SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/${BASH_SOURCE[0]##*/}"
SCRIPT_NAME="${SELF##*/}"

# --help 的唯一來源：檔頭的 `#/` 行（去掉前綴）。
usage() { sed -n 's/^#\/ \{0,1\}//p' "$SELF"; }
usage_error() { usage >&2; die_with 2 "$@"; }

# 子命令表：只認「#/」加三個空格縮排、接小寫名稱的行。
table_rows() { sed -n 's/^#\/   \([a-z][a-z0-9-]*\)[[:space:]].*$/\1/p' "$SELF"; }
table_desc() { sed -n "s/^#\/   $1[[:space:]]\{1,\}//p" "$SELF"; }

# 子命令標籤：子命令列的描述以「[詞 詞]」開頭就是標籤，詞由作者自由命名、只給人看（建議見 TAGS.md）。
# 選單照宣告順序印並補齊欄位；`#/` 列要手動補空白對齊，--help 原樣印。

# tag_list 名稱：照宣告順序印出該列的標籤，每行一個；沒有標籤不印。
tag_list() {
  local line words=()
  line=$(table_desc "$1" | sed -n 's/^\[\([^]]*\)\].*$/\1/p')
  if read -ra words <<<"$line"; then :; fi
  if ((${#words[@]})); then printf '%s\n' "${words[@]}"; fi
}

# tag_cell 名稱：選單與 --help 共用的標籤文字，例 `[停機 提權]`；沒有標籤印空字串。
tag_cell() {
  local words=()
  mapfile -t words < <(tag_list "$1")
  ((${#words[@]})) || return 0
  printf '[%s]' "${words[*]}"
}

# cell_width 文字：顯示欄寬。ASCII 一字 1 欄；其餘當中日韓字（C locale 下 3 位元組、顯示 2 欄），近似值、夠補空白。
cell_width() {
  local LC_ALL=C s=$1 ascii
  ascii=${s//[^ -~]/}
  printf '%d' "$(((${#s} - ${#ascii}) * 2 / 3 + ${#ascii}))"
}

# menu_items：選單的項目，每列「名稱 標籤欄 描述」，依子命令表順序；編號由 select_one 加上。
# 最後多一列「help 顯示說明」給 select_one --help-with 畫成 0 號列，與子命令列同一套欄位。
# table_desc 吃掉名稱後的所有空白，所以標籤欄由這裡補齊到全表最寬；全表都沒有標籤就不留這一欄。
menu_items() {
  local name w maxw=0
  while IFS= read -r name; do
    w=$(cell_width "$(tag_cell "$name")")
    if ((w > maxw)); then maxw=$w; fi
  done < <(table_rows)
  while IFS= read -r name; do
    menu_row "$maxw" "$name" "$(tag_cell "$name")" "$(table_desc "$name" | sed 's/^\[[^]]*\] *//')"
  done < <(table_rows)
  menu_row "$maxw" help "" "顯示說明"
}

# menu_row 標籤欄寬 名稱 標籤欄 描述：排一列選單；欄寬 0 表示全表沒有標籤，不留這一欄。
menu_row() {
  if (($1)); then
    printf '%-10s %s%*s %s\n' "$2" "$3" "$(($1 - $(cell_width "$3")))" "" "$4"
  else
    printf '%-10s %s\n' "$2" "$4"
  fi
}

# run_menu [轉交給子命令的參數...]：子命令選單就是一次 select_one；選了就先印等價指令再執行，取消 exit 1。
# 取消直接 exit、呼叫端不以 `||` 接它：函式在 `||` 左側時 errexit 失效，子命令失敗會被吞掉。
# shellcheck disable=SC2120 # 轉交參數是選配：主流程不帶，測試與擴充才帶
run_menu() {
  local idx name items=()
  mapfile -t items < <(menu_items)
  idx=$(select_one --help-with usage "要做什麼？" "${items[@]}") || exit 1
  name=$(table_rows | sed -n "${idx}p")
  printf '→ %s %s%s\n' "$SCRIPT_NAME" "$name" "${*:+ $*}"
  run_command "$name" "$@"
}

# 身分探針：EUID 是唯讀變數、測試改不了，所以包成函式，測試覆寫它（比照 _is_tty）。
_is_root() { ((EUID == 0)); }

# refuse_sudo_run：以 sudo 跑整支（root 且有 SUDO_USER）一律拒絕，不分子命令；真正的 root（排程、容器、CI）照常放行。
# 整支以 root 跑，寫進 repo 與家目錄的檔案會變成 root 所有，所以分派器在進任何子命令前擋。
refuse_sudo_run() {
  _is_root && [[ -n "${SUDO_USER:-}" ]] || return 0
  die_with 2 "不要用 sudo 執行這支腳本：整支以 root 跑，寫進 repo 與家目錄的檔案會變成 root 所有" \
    "需要 root 的指令由腳本自己經 sudo 執行；改用：$(print_resume 2>&1)"
}

# require_elevation：需要 root 的子命令在第一行呼叫，密碼提示出現在任何動作之前。
# 沒有終端機時只試免密碼（sudo -n），不卡在密碼提示；--dry-run 不豁免：呼叫早於子命令解析參數。
require_elevation() {
  local name=${RESUME_CMD:-?}
  _is_root && return 0
  if _is_tty 0; then
    sudo -v || die "無法取得 sudo 憑證，子命令 $name 沒有執行" "確認密碼與 sudo 權限後重跑"
    return 0
  fi
  sudo -n true 2>/dev/null && return 0
  die_with 2 "子命令 $name 需要提權，但沒有終端機可輸入 sudo 密碼" \
    "在 sudoers 為這支腳本用到的指令設定 NOPASSWD" "或在終端機執行：$(print_resume 2>&1)"
}

run_command() {
  local name=$1
  shift
  RESUME_CMD=$name; RESUME_ARGS=("$@")
  # 整行精確比對；不用空白拼接，否則含空白的名稱會同時對上兩列。
  if ! table_rows | grep -Fx -- "$name" >/dev/null; then
    usage_error "未知子命令：$name" "用 --help 查看可用的子命令"
  fi
  refuse_sudo_run
  "cmd_${name//-/_}" "$@"
}

# run DRY 指令...：先印將執行的指令；DRY=1 時到此為止。會改系統的動作都走它。
run() {
  local dry=$1
  shift
  printf '+ %s\n' "$*"
  if [[ "$dry" != 1 ]]; then "$@"; fi
}

# as_root DRY 指令...：只有這一行以 root 執行，其餘留在操作者身分，寫出的檔案歸操作者。用法同 run。
# 已是 root 就不加 sudo；沒有終端機加 -n，不卡在密碼提示（憑證已由 require_elevation 先取得）。
as_root() {
  local dry=$1
  shift
  if _is_root; then run "$dry" "$@"; return; fi
  if _is_tty 0; then run "$dry" sudo "$@"; return; fi
  run "$dry" sudo -n "$@"
}

# ---- Docker ----

# 離線包內容：docker.io 與 docker-compose-v2（及全部相依）。
DOCKER_PKGS=(docker.io docker-compose-v2)

# valid_tar_path 路徑：不以 - 開頭（避免被當成選項）、不含換行。空白與中文照收：repo 常放在 USB 碟上，
# 路徑一律加引號使用。不合格時 stdout 印理由。
valid_tar_path() {
  [[ "$1" != -* && "$1" != *$'\n'* ]] && return 0
  echo "路徑不能以 - 開頭，也不能含換行"
  return 1
}

# 子命令的暫存目錄；EXIT 時由 cleanup_work_dir 清掉。用函式而不是把路徑嵌進 trap 字串，路徑含引號也清得掉。
WORK_DIR=""
cleanup_work_dir() { if [[ -n "$WORK_DIR" ]]; then rm -rf -- "$WORK_DIR"; fi; }

# make_work_dir 前綴：建立暫存目錄放進 WORK_DIR，離開時自動清除。
make_work_dir() {
  WORK_DIR=$(mktemp -d "${TMPDIR:-/tmp}/$1.XXXXXX") || die "建立暫存目錄失敗"
  trap cleanup_work_dir EXIT
}

# check_build_tar 路徑：build 的輸出檔名必須是本機版本的標準檔名，install 才能靠檔名比對版本。
check_build_tar() {
  local want
  valid_tar_path "$1" || return 1
  want=$(bundle_name docker "$RELEASE")
  [[ "${1##*/}" == "$want" ]] && return 0
  echo "檔名須是 $want（install 靠檔名比對版本代號與架構），目錄可以自訂"
  return 1
}

# check_install_tar 路徑：離線包要存在，且檔名的版本代號與架構要和本機相同。
check_install_tar() {
  local got
  valid_tar_path "$1" || return 1
  [[ -f "$1" ]] || { echo "找不到離線包：$1"; return 1; }
  if ! got=$(bundle_release docker "$1"); then
    echo "讀不出離線包的版本：檔名須是 $(bundle_name docker "$RELEASE")（install 靠檔名比對版本，請改回原檔名）"
    return 1
  fi
  [[ "$got" == "$RELEASE" ]] && return 0
  echo "離線包是 $got 的，本機是 $RELEASE；請在 $RELEASE 的【有網路的電腦】重跑 build"
  return 1
}

cmd_build() {
  local dry=0 tar="" stage pkgs=()
  while (($#)); do
    case "$1" in
      --dry-run) dry=1 ;;
      --tar)
        shift
        [[ $# -gt 0 ]] || usage_error "--tar 缺少值" "例：--tar dist/docker-offline-noble-amd64.tar.gz"
        tar=$1 ;;
      -h | --help) usage; return 0 ;;
      *) usage_error "build 未知的參數：$1" "可用的選項：--tar、--dry-run" ;;
    esac
    shift
  done
  RELEASE=$(offline_release) || die "無法判斷本機的 Ubuntu 版本" "build 須在 Ubuntu（有 dpkg）上執行"

  step "下載 ${DOCKER_PKGS[*]} 與相依套件"
  ask_value --flag --tar --value "${tar:-${DOCKER_OFFLINE_TAR:-}}" \
    --default "$REPO_DIR/dist/$(bundle_name docker "$RELEASE")" --check check_build_tar \
    "離線包要寫到哪裡？放在 dist/ 會隨 repo 一起帶到離線主機："
  tar=$ASK_VALUE
  make_work_dir docker-offline
  stage=$WORK_DIR
  mapfile -t pkgs < <(resolve_deps "${DOCKER_PKGS[@]}" || true)
  ((${#pkgs[@]})) || { fail "解析相依"; finish; }
  pass "解析相依：${#pkgs[@]} 個套件"
  if run "$dry" download_debs "$stage" "${pkgs[@]}"; then pass "下載"; else fail "下載"; finish; fi

  step "打包離線包"
  if run "$dry" pack_offline "$stage" "$tar"; then
    pass "離線包：$tar"
  else
    fail "打包"
  fi
  finish
}

cmd_install() {
  # --help 不受提權擋：先於 require_elevation 處理（其餘參數仍在提權之後解析）。
  local a
  for a in "$@"; do if [[ "$a" == -h || "$a" == --help ]]; then usage; return 0; fi; done
  require_elevation
  local dry=0 tar="" rc=0
  while (($#)); do
    case "$1" in
      --dry-run) dry=1 ;;
      -y) YES=1 ;;
      --tar)
        shift
        [[ $# -gt 0 ]] || usage_error "--tar 缺少值" "例：--tar dist/docker-offline-noble-amd64.tar.gz"
        tar=$1 ;;
      -h | --help) usage; return 0 ;;
      *) usage_error "install 未知的參數：$1" "可用的選項：--tar、-y、--dry-run" ;;
    esac
    shift
  done
  RELEASE=$(offline_release) || die "無法判斷本機的 Ubuntu 版本" "install 須在 Ubuntu（有 dpkg）上執行"

  step "檢查並解開離線包"
  ask_value --flag --tar --value "${tar:-${DOCKER_OFFLINE_TAR:-}}" \
    --default "$REPO_DIR/dist/$(bundle_name docker "$RELEASE")" --check check_install_tar \
    "要安裝哪個 Docker 離線包？須是在 $RELEASE 上打包的："
  tar=$ASK_VALUE
  make_work_dir docker-install
  unpack_offline_tar "$tar" "$WORK_DIR" || die "離線包無法安全解開：$tar" "重新複製離線包，或在【有網路的電腦】重跑 build"
  pass "離線包已解開"

  step "安裝套件"
  install_debs "$dry" "$WORK_DIR" || rc=$?
  if ((rc)); then fail "dpkg -i（結束碼 $rc）"; finish; fi
  pass "dpkg -i"

  step "啟用 docker 服務"
  if as_root "$dry" systemctl enable --now docker; then pass "docker 服務已啟用"; else warn "docker 服務沒有啟動"; fi
  finish
}

main() {
  case "${1:-}" in
    -h | --help) usage ;;
    "")
      if _is_tty 0; then
        # shellcheck disable=SC2119 # 主流程沒有要轉交的參數；參數只給測試與擴充用
        run_menu
      else
        usage_error "未指定子命令" "帶上子命令，或在終端機中執行以進入選單"
      fi
      ;;
    -*) usage_error "未知選項：$1" "用 --help 查看用法" ;;
    *) run_command "$@" ;;
  esac
}

if [[ "${DOCKER_LIB:-}" != "1" ]]; then main "$@"; fi
