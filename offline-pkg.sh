#!/usr/bin/env bash
#/ 用法：offline-pkg.sh [子命令] [選項]
#/ 在【有網路的電腦】為一個套件組製作離線包，連同 repo 帶到【離線主機】安裝。
#/ 不帶參數且有終端機時進入選單；帶子命令時直接執行（可供排程與其他腳本呼叫）。
#/
#/ 子命令：
#/   build   [連網]      為套件組製作離線包
#/   install [停機 提權] 在離線主機安裝離線包
#/
#/ 子命令名稱後的 [..] 是標籤，提醒挑選前該知道的事。
#/
#/ build：在【有網路的電腦】執行，需要 docker（操作者在 docker 群組裡，不用 sudo）。
#/ 在 ubuntu:<版本代號> 容器內為套件組下載全部套件與相依的 .deb，寫出
#/ dist/<套件組>-offline-<版本代號>-<架構>.tar.gz；離線包只能裝在同版本代號與架構的離線主機上。
#/   --set 名稱       套件組，讀 sets/<名稱>.list（每行一個套件，可寫 名稱=版本，例 docker-ce=5:27.*；空行與 # 開頭的行忽略）；有終端機時可省略，改以選單挑
#/   --release 代號   離線主機的 Ubuntu 版本代號，支援：jammy、noble；有終端機時可省略，改以選單挑
#/   -y               不再確認覆寫已存在的離線包；輸出的離線包已存在且沒有終端機時必填
#/   --dry-run        只印將執行的指令，不下載、不寫檔，也不問覆寫
#/
#/ install：在【離線主機】執行，先驗證離線包的 SHA256SUMS，再以 apt 從暫存的本地來源安裝（不改 /etc/apt），確認前列出將新裝與將升級的套件。
#/ 已是相同或較新版本的套件不重裝、不降版；離線主機要有 apt-ftparchive（apt-utils）。
#/ 將升級的套件屬於會中斷服務的定義檔（例：docker）時，確認前多印一行警告；安裝後依套件組清單（sets/<名稱>.list）的順序執行各定義檔的安裝後動作，找不到清單時依套件名的字母序並 [WARN]。
#/   --tar 路徑   離線包路徑，檔名的版本代號與架構須與本機相同；有終端機時可省略，改從 dist/ 挑；沒有終端機時必填
#/   -y           不再確認；沒有終端機時必填
#/   --dry-run    只印將執行的指令，不確認、不安裝
#/
#/ 選項：
#/   -h, --help   顯示這份說明
#/
#/ 結束碼：0 完成、1 失敗或操作者取消、2 用法錯誤
#
# 離線套件腳本（ops-script 結構；說明與排查見 README.md）。
#   - 子命令表就是上方的 `#/` 行：--help 逐字印出它們，選單與分派解析同一批行。
#   - ops-lib 在 lib/ops-lib.sh，離線包共用邏輯在 lib/offline.sh（ADR 0001：整個 repo 帶到離線主機）；
#     容器內執行的腳本是 lib/build-in-container.sh（ADR 0004：只在容器裡製作）。
#   - 測試接縫：OFFLINE_PKG_LIB=1。

# 拒絕被 source：set -e 與 exit 會汙染操作者的 shell。要載入請用測試接縫。
# 守衛放在 set 之前，被擋時呼叫端的 shell 選項不會被動到。
if [[ "${BASH_SOURCE[0]}" != "$0" && "${OFFLINE_PKG_LIB:-}" != "1" ]]; then
  printf '✗ 不可 source 這支腳本\n    請直接執行；要在測試中載入函式，設定 OFFLINE_PKG_LIB=1\n' >&2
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

# 子命令標籤：子命令列的描述以「[詞 詞]」開頭就是標籤，詞由作者自由命名、只給人看。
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
# build 不提權、不會呼叫它；install 的真正安裝走它。
as_root() {
  local dry=$1
  shift
  if _is_root; then run "$dry" "$@"; return; fi
  if _is_tty 0; then run "$dry" sudo "$@"; return; fi
  run "$dry" sudo -n "$@"
}

# ---- 離線包 ----

# 支援的 Ubuntu 版本代號（寫死在腳本；ADR 0004：一次 build 只做一個）。
SUPPORTED_RELEASES=(jammy noble)

# 子命令的暫存目錄；EXIT 時由 cleanup_work_dir 清掉。用函式而不是把路徑嵌進 trap 字串，路徑含引號也清得掉。
WORK_DIR=""
cleanup_work_dir() { if [[ -n "$WORK_DIR" ]]; then rm -rf -- "$WORK_DIR"; fi; }

# make_work_dir 前綴：建立暫存目錄放進 WORK_DIR，離開時自動清除。
make_work_dir() {
  WORK_DIR=$(mktemp -d "${TMPDIR:-/tmp}/$1.XXXXXX") || die "建立暫存目錄失敗"
  trap cleanup_work_dir EXIT
}

# host_arch：印出有網路的電腦的架構（離線包只能裝在同架構的離線主機）。
# 有 dpkg 就問它；沒有（非 Ubuntu／Debian 系的電腦）就依 uname -m 對應成 dpkg 的名稱。
host_arch() {
  local arch m
  if command -v dpkg >/dev/null 2>&1; then
    arch=$(dpkg --print-architecture 2>/dev/null) || arch=""
    [[ "$arch" =~ ^[a-z0-9]+$ ]] || die "讀不出本機架構（dpkg --print-architecture）"
    printf '%s\n' "$arch"
    return 0
  fi
  m=$(uname -m)
  case "$m" in
    x86_64) printf 'amd64\n' ;;
    aarch64 | arm64) printf 'arm64\n' ;;
    *) die "不支援的本機架構：$m" "離線包只支援 amd64 與 arm64" ;;
  esac
}

# list_sets：印出 sets/*.list 的檔名主幹（字母序）；名稱不合規的清單不列入（--set 只收單純的檔名字元）。
list_sets() {
  local f n
  for f in "$REPO_DIR"/sets/*.list; do
    [[ -f "$f" ]] || continue
    n=${f##*/}
    n=${n%.list}
    if [[ "$n" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; then printf '%s\n' "$n"; fi
  done | LC_ALL=C sort
}

# human_size 檔案：給人看的大小，不足 1 MB 以 KB（進位）、其餘 MB（四捨五入）。
human_size() {
  local b
  b=$(wc -c <"$1") || return 1
  b=$((b + 0))
  if ((b < 1048576)); then printf '%d KB' "$(((b + 1023) / 1024))"; else printf '%d MB' "$(((b + 524288) / 1048576))"; fi
}

# file_date 檔案：修改日期 YYYY-MM-DD。GNU date 用 -r 檔案；BSD（macOS）的 -r 吃秒數，要先用 stat -f 取修改時間。
file_date() {
  date -r "$1" +%F 2>/dev/null || date -r "$(stat -f %m "$1")" +%F
}

# pick_cancel 名稱：選單取消（q 或 EOF）：先說放棄了什麼，再印已問到的值組成的繼續指令，exit 1。
pick_cancel() {
  printf '已取消：沒有選擇%s\n' "$1" >&2
  print_resume
  exit 1
}

# read_set 名稱：把 sets/<名稱>.list 讀進 SET_PKGS（套件名）與 SET_ARGS（傳給容器的寫法：名稱 或 名稱=版本）。
# 空行與 # 開頭的行忽略、去掉行首尾空白。版本可含 epoch（5:）與 * ? 萬用字元，由容器內的 build-in-container.sh 換成確切版本；
# 名稱與版本都只收固定字元，不當成 apt 選項，也不讓 shell 特殊字元傳下去。
SET_PKGS=()
SET_ARGS=()
read_set() {
  local file="$REPO_DIR/sets/$1.list" line n=0 name ver
  SET_PKGS=()
  SET_ARGS=()
  while IFS= read -r line || [[ -n "$line" ]]; do
    n=$((n + 1))
    line=${line#"${line%%[![:space:]]*}"}
    line=${line%"${line##*[![:space:]]}"}
    if [[ -z "$line" || "$line" == "#"* ]]; then continue; fi
    name=${line%%=*}
    [[ "$name" =~ ^[a-z0-9][a-z0-9.+-]*$ ]] ||
      die_with 2 "套件組 $1 第 $n 行不是有效的套件名：$line" "每行一個套件名（小寫英數與 . + -），可接 =版本"
    if [[ "$line" == *=* ]]; then
      ver=${line#*=}
      [[ "$ver" =~ ^[A-Za-z0-9][A-Za-z0-9.+:~*?_-]*$ ]] ||
        die_with 2 "套件組 $1 第 $n 行的版本指定不合法：$line" "例：docker-ce=5:27.*（版本只收英數與 . + : ~ * ? _ -）"
    fi
    SET_PKGS+=("$name")
    SET_ARGS+=("$line")
  done <"$file"
  ((${#SET_PKGS[@]})) || die_with 2 "套件組 $1 沒有任何套件：$file" "每行寫一個套件名"
}

# read_definition 檔案：在【子 shell】裡 source 定義檔，把約定的宣告讀進 DEF_*（DEF_PKGS 是陣列）。
# 入口腳本與容器都不直接執行定義檔裡的東西，只拿值（ADR 0002、0004）。source 失敗就用 die 說是哪個檔案。
DEF_URL="" DEF_KEY_URL="" DEF_KEY_FPR="" DEF_COMPONENT="" DEF_INTERRUPTS="" DEF_SERVICE="" DEF_NOTE=""
DEF_PKGS=()
read_definition() {
  local vals=()
  mapfile -t vals < <(
    # shellcheck disable=SC1090 # 定義檔是動態路徑
    . "$1" || exit 1
    printf '%s\n' "${PKG_REPO_URL:-}" "${PKG_REPO_KEY_URL:-}" "${PKG_REPO_KEY_FPR:-}" "${PKG_REPO_COMPONENT:-}" \
      "${INTERRUPTS_SERVICE:-}" "${PKG_SERVICE_NAME:-}" "${PKG_INTERRUPT_NOTE:-}" \
      ${PKG_PACKAGES[@]+"${PKG_PACKAGES[@]}"}
  )
  # 子 shell 的結束碼進不了 mapfile；source 失敗時 vals 是空的，在這裡擋下，免得後面變成 unbound variable。
  ((${#vals[@]} >= 7)) ||
    die "無法讀取套件定義檔：${1#"$REPO_DIR"/}" "定義檔只能有變數宣告與 post_install，source 時不可失敗"
  DEF_URL=${vals[0]} DEF_KEY_URL=${vals[1]} DEF_KEY_FPR=${vals[2]} DEF_COMPONENT=${vals[3]}
  DEF_INTERRUPTS=${vals[4]} DEF_SERVICE=${vals[5]} DEF_NOTE=${vals[6]}
  DEF_PKGS=("${vals[@]:7}")
}

# load_repo_args：清單點到套件定義檔（packages/*.sh）所屬的套件時，把該定義檔的上游來源整理成 REPO_ARGS
# （每個定義檔一組 `--repo` 與「網址|金鑰網址|指紋|apt元件」）。容器只拿到這四個值，不拿到定義檔。
REPO_ARGS=()
load_repo_args() {
  local def pkg hit v seen=" "
  REPO_ARGS=()
  for def in "$REPO_DIR"/packages/*.sh; do
    [[ -f "$def" ]] || continue
    read_definition "$def"
    [[ -n "$DEF_URL" ]] || continue
    hit=0
    for pkg in "${SET_PKGS[@]}"; do
      for v in ${DEF_PKGS[@]+"${DEF_PKGS[@]}"}; do if [[ "$v" == "$pkg" ]]; then hit=1; fi; done
    done
    if ((hit)) && [[ "$seen" != *" $def "* ]]; then
      [[ -n "$DEF_KEY_URL" && -n "$DEF_KEY_FPR" && -n "$DEF_COMPONENT" ]] ||
        die "套件定義檔的上游來源不完整：$def" "PKG_REPO_URL、PKG_REPO_KEY_URL、PKG_REPO_KEY_FPR、PKG_REPO_COMPONENT 都要宣告"
      REPO_ARGS+=(--repo "$DEF_URL|$DEF_KEY_URL|$DEF_KEY_FPR|$DEF_COMPONENT")
      seen+="$def "
    fi
  done
}

cmd_build() {
  local dry=0 set="" release="" arch stage bundle out sets=() set_idx="" rel_idx=""
  while (($#)); do
    case "$1" in
      --dry-run) dry=1 ;;
      -y) YES=1 ;;
      --set)
        shift
        [[ $# -gt 0 ]] || usage_error "--set 缺少值" "例：--set web"
        set=$1 ;;
      --release)
        shift
        [[ $# -gt 0 ]] || usage_error "--release 缺少值" "例：--release noble"
        release=$1 ;;
      -h | --help) usage; return 0 ;;
      *) usage_error "build 未知的參數：$1" "可用的選項：--set、--release、-y、--dry-run" ;;
    esac
    shift
  done
  mapfile -t sets < <(list_sets)
  ((${#sets[@]})) || die_with 2 "沒有任何套件組" "套件組清單放在 sets/<名稱>.list（每行一個套件）"
  # 名稱只從 sets/ 的檔名主幹挑：--set ../x 不在清單裡，跳不出 sets/。
  # 給了旗標值的先驗證：已知會被拒絕的輸入，不先去問操作者別的。
  if [[ -n "$set" ]]; then set_idx=$(pick_one_by_name --set "$set" "${sets[@]}") || exit "$?"; fi
  if [[ -n "$release" ]]; then rel_idx=$(pick_one_by_name --release "$release" "${SUPPORTED_RELEASES[@]}") || exit "$?"; fi
  if [[ -z "$set_idx" ]]; then
    require_tty "改用 --set 指定套件組名稱（例：--set ${sets[0]}），或在終端機中執行"
    set_idx=$(select_one "要為哪個套件組製作離線包？離線包檔名會用它的名稱：" "${sets[@]}") ||
      pick_cancel "套件組"
    resume_arg --set "${sets[set_idx - 1]}"
  fi
  set=${sets[set_idx - 1]}
  if [[ -z "$rel_idx" ]]; then
    require_tty "改用 --release 指定離線主機的 Ubuntu 版本代號（例：--release noble），或在終端機中執行"
    rel_idx=$(select_one "離線主機是哪個 Ubuntu 版本？離線包只能裝在同版本代號的主機上：" "${SUPPORTED_RELEASES[@]}") ||
      pick_cancel "版本代號"
    resume_arg --release "${SUPPORTED_RELEASES[rel_idx - 1]}"
  fi
  release=${SUPPORTED_RELEASES[rel_idx - 1]}
  read_set "$set"
  load_repo_args
  arch=$(host_arch)
  bundle=$(bundle_name "$set" "$release-$arch")
  out="$REPO_DIR/dist/$bundle"

  # 先印舊檔的大小與日期，操作者才答得出「覆寫」值不值得；--dry-run 不寫檔，所以不問。
  if ((!dry)) && [[ -e "$out" ]]; then
    printf '舊的離線包：%s（%s，%s）\n' "$out" "$(human_size "$out")" "$(file_date "$out")" >&2
    confirm_change "覆寫後舊的離線包無法復原。覆寫？" || die "已取消" "舊的離線包沒有被動"
  fi

  step "檢查 docker"
  if ((dry)); then
    run 1 docker info
    skip "--dry-run 不檢查 docker"
  else
    if ! command -v docker >/dev/null 2>&1; then
      fail "找不到 docker 指令"
      printf '    %s\n' "安裝 docker，再執行 sudo usermod -aG docker \$USER 並重新登入（build 不用 sudo，也不改動這台電腦的 apt）" >&2
      finish
    fi
    if ! docker info >/dev/null 2>&1; then
      fail "docker 無法使用（docker info 失敗）"
      printf '    %s\n' "確認 docker 服務已啟動；若是權限不足，執行 sudo usermod -aG docker \$USER 後重新登入" >&2
      finish
    fi
    pass "docker 可用"
  fi

  step "在 ubuntu:$release 容器內下載 ${SET_PKGS[*]} 與相依套件"
  if ((dry)); then stage="${TMPDIR:-/tmp}/offline-pkg.XXXXXX"; else make_work_dir offline-pkg; stage=$WORK_DIR; fi
  # 容器內是 root（apt 需要），寫完由 build-in-container.sh 把 $stage chown 回操作者；
  # 之後打包在這裡以操作者身分做，所以 dist/ 下的檔案歸操作者，全程不經 sudo。
  if run "$dry" docker run --rm -e "HOST_UID=$(id -u)" -e "HOST_GID=$(id -g)" \
    -v "$stage:/out" -v "$REPO_DIR/lib/build-in-container.sh:/build.sh:ro" \
    "ubuntu:$release" bash /build.sh /out ${REPO_ARGS[@]+"${REPO_ARGS[@]}"} "${SET_ARGS[@]}"; then
    pass "下載"
  else
    fail "下載（docker run 失敗）"
    finish
  fi

  step "打包離線包"
  if run "$dry" pack_offline "$stage" "$out"; then
    pass "離線包：$out"
  else
    fail "打包"
  fi
  finish
}

# make_index 目錄：在目錄內以 apt-ftparchive 產生 Packages 索引（來源行的 ./ 就是這個目錄）。
make_index() { (cd "$1" && apt-ftparchive packages . >Packages); }

# set_of_bundle 路徑：從離線包檔名取出套件組名稱；檔名不合規時回非 0。
set_of_bundle() {
  local base=${1##*/}
  [[ "$base" =~ ^(.+)-offline-[a-z]+-[a-z0-9]+\.tar\.gz$ ]] || return 1
  printf '%s\n' "${BASH_REMATCH[1]}"
}

# check_install_tar 路徑：離線包要存在，且檔名的版本代號與架構要和本機（LOCAL_RELEASE）相同；不合格時 stdout 印理由。
# 離線包不記自己的版本代號，install 只能靠檔名比對（所以不能改檔名）。
check_install_tar() {
  local got name
  [[ "$1" != -* && "$1" != *$'\n'* ]] || { echo "路徑不能以 - 開頭，也不能含換行"; return 1; }
  [[ -f "$1" ]] || { echo "找不到離線包：$1"; return 1; }
  if ! name=$(set_of_bundle "$1"); then
    echo "檔名須是 <套件組>-offline-<版本代號>-<架構>.tar.gz（install 靠檔名比對版本，請改回原檔名）"
    return 1
  fi
  got=$(bundle_release "$name" "$1") || return 1
  [[ "$got" == "$LOCAL_RELEASE" ]] && return 0
  echo "離線包是 $got 的，本機是 $LOCAL_RELEASE；請在【有網路的電腦】以 --release ${LOCAL_RELEASE%%-*} 重跑 build"
  return 1
}

# verify_bundle 目錄：依 SHA256SUMS 驗證解開的離線包。versions.txt 與 SHA256SUMS 都要在，
# SHA256SUMS 列的檔案要和目錄裡的 .deb 一一對應（缺漏或多出的 .deb 都拒絕），雜湊要全部相符。失敗回非 0、原因走 stderr。
verify_bundle() {
  local dir=$1 listed present
  [[ -f "$dir/versions.txt" && -f "$dir/SHA256SUMS" ]] ||
    { echo "✗ 離線包缺少 versions.txt 或 SHA256SUMS，無法驗證" >&2; return 1; }
  listed=$(sed -n 's/^[0-9a-f]\{64\} [ *]//p' "$dir/SHA256SUMS" | LC_ALL=C sort)
  present=$(cd "$dir" && for f in *.deb; do [[ -e "$f" ]] && printf '%s\n' "$f"; done | LC_ALL=C sort)
  [[ -n "$listed" && "$listed" == "$present" ]] ||
    { echo "✗ SHA256SUMS 與離線包內的 .deb 不一致（缺漏或多出檔案）" >&2; return 1; }
  (cd "$dir" && sha256sum -c --quiet SHA256SUMS >/dev/null) ||
    { echo "✗ 有 .deb 的 SHA256 不符，離線包可能損毀或被改過" >&2; return 1; }
}

# bundle_pkg_names 目錄：把 versions.txt 的套件名讀進 BUNDLE_PKGS。
# 用套件名而不是 .deb 檔案路徑呼叫 apt：apt 才會跳過已是相同或較新版本的套件、不降版。
BUNDLE_PKGS=()
bundle_pkg_names() {
  local name ver
  BUNDLE_PKGS=()
  while read -r name ver; do
    [[ -n "$name" ]] || continue
    [[ "$name" =~ ^[a-z0-9][a-z0-9.+-]*$ && -n "$ver" ]] ||
      { echo "✗ versions.txt 格式不對：$name $ver" >&2; return 1; }
    BUNDLE_PKGS+=("$name")
  done <"$1/versions.txt"
  ((${#BUNDLE_PKGS[@]})) || { echo "✗ versions.txt 沒有任何套件" >&2; return 1; }
}

# plan_post_install 套件組名：讀入全部定義檔（DEFS_*，同一個索引是同一個定義檔），並決定要執行哪些定義檔的 post_install、
# 以什麼順序（PLAN_ORDER，放 DEFS_* 的索引）。
# 順序 = 套件組清單（sets/<名稱>.list，整個 repo 都帶到離線主機，ADR 0001）裡，該定義檔的任一套件第一次出現的位置；
# 只算也在離線包 versions.txt 裡的套件，同一個定義檔只執行一次。
# 找不到清單（離線包不含 set.list，ADR 0002）就退回 versions.txt 的套件名、照字母序，並 [WARN] 說明。
DEFS_FILE=()
DEFS_INTERRUPTS=()
DEFS_SERVICE=()
DEFS_NOTE=()
DEFS_PKGS=()
PLAN_ORDER=()
plan_post_install() {
  local set=$1 ordered=() p b def i used=" "
  DEFS_FILE=() DEFS_INTERRUPTS=() DEFS_SERVICE=() DEFS_NOTE=() DEFS_PKGS=() PLAN_ORDER=()
  if [[ "$set" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ && -f "$REPO_DIR/sets/$set.list" ]]; then
    read_set "$set"
    for p in "${SET_PKGS[@]}"; do
      for b in "${BUNDLE_PKGS[@]}"; do if [[ "$b" == "$p" ]]; then ordered+=("$p"); fi; done
    done
  else
    warn "找不到套件組清單 sets/$set.list，安裝後動作依套件名的字母序執行"
    mapfile -t ordered < <(printf '%s\n' "${BUNDLE_PKGS[@]}" | LC_ALL=C sort)
  fi
  for def in "$REPO_DIR"/packages/*.sh; do
    [[ -f "$def" ]] || continue
    read_definition "$def"
    DEFS_FILE+=("$def"); DEFS_INTERRUPTS+=("$DEF_INTERRUPTS"); DEFS_SERVICE+=("$DEF_SERVICE")
    DEFS_NOTE+=("$DEF_NOTE"); DEFS_PKGS+=("${DEF_PKGS[*]:-}")
  done
  for p in ${ordered[@]+"${ordered[@]}"}; do
    for i in ${DEFS_FILE[@]+"${!DEFS_FILE[@]}"}; do
      [[ "$used" != *" $i "* && " ${DEFS_PKGS[i]} " == *" $p "* ]] || continue
      used+="$i "
      PLAN_ORDER+=("$i")
    done
  done
}

# warn_service_interruptions 「套件名 目前版本」...：將升級的套件屬於宣告 INTERRUPTS_SERVICE 的定義檔時，每個定義檔多印一行警告。
# 看全部定義檔，不限於套件組點名的套件：相依套件被升級一樣會讓服務重啟。
# 只看 apt 模擬算出的「將升級」清單，不另外比對版本；新裝的套件沒有執行中的服務可中斷，不警告。
warn_service_interruptions() {
  local i entry hit
  for i in ${DEFS_FILE[@]+"${!DEFS_FILE[@]}"}; do
    [[ "${DEFS_INTERRUPTS[i]}" == 1 ]] || continue
    hit=()
    for entry in "$@"; do
      if [[ " ${DEFS_PKGS[i]} " == *" ${entry% *} "* ]]; then hit+=("${entry% *}"); fi
    done
    if ((${#hit[@]})); then
      printf '警告：%s 服務會重啟，%s（將升級：%s）\n' "${DEFS_SERVICE[i]:-相關}" "${DEFS_NOTE[i]:-執行中的工作會中斷}" "${hit[*]}"
    fi
  done
}

# run_post_installs DRY：依 PLAN_ORDER 的順序執行各定義檔的 post_install。
# 每個定義檔在子 shell 裡 source 後呼叫：定義檔裡的 exit 殺不掉入口腳本，也不會汙染入口腳本的函式與變數；
# 以回傳值計 pass／fail，任一失敗其餘仍執行（失敗由呼叫端的 finish 以結束碼 1 收尾）。
# 子 shell 在 if 條件裡，errexit 失效，所以定義檔的 post_install 要自己用 && 串接多個指令。
run_post_installs() {
  local dry=$1 i name
  ((${#PLAN_ORDER[@]})) || return 0
  step "執行安裝後動作"
  for i in "${PLAN_ORDER[@]}"; do
    name=${DEFS_FILE[i]##*/}
    # shellcheck disable=SC1090 # 定義檔是動態路徑
    if ( . "${DEFS_FILE[i]}" && post_install "$dry" ); then
      pass "安裝後動作：${name%.sh}"
    else
      fail "安裝後動作：${name%.sh}"
    fi
  done
}

# list_dist_bundles：印出 dist/ 下符合本機版本代號與架構的離線包路徑（字母序），一行一個。
list_dist_bundles() {
  local f
  for f in "$REPO_DIR"/dist/*.tar.gz; do
    [[ -f "$f" ]] || continue
    if check_install_tar "$f" >/dev/null; then printf '%s\n' "$f"; fi
  done | LC_ALL=C sort
}

# pick_install_tar：沒給 --tar 時的挑選，結果放進 ASK_VALUE（同 ask_value 的慣例）。無終端機 exit 2；dist/ 下一個都沒有就 [FAIL]。
# 挑完以 resume_arg 登記 --tar，繼續指令重跑時不再問。
pick_install_tar() {
  local found=() names=() f idx
  require_tty "改用 --tar 指定離線包，或在終端機中執行"
  mapfile -t found < <(list_dist_bundles)
  if ((${#found[@]} == 0)); then
    fail "dist/ 下沒有在 $LOCAL_RELEASE 上打包的離線包"
    printf '    %s\n' "先在【有網路的電腦】執行 offline-pkg.sh build --set <套件組> --release ${LOCAL_RELEASE%%-*}，再把 dist/ 一起帶過來" >&2
    finish
  fi
  for f in "${found[@]}"; do names+=("${f##*/}"); done
  idx=$(select_one "要安裝哪個離線包？只列出 dist/ 下在 $LOCAL_RELEASE 上打包的：" "${names[@]}") ||
    pick_cancel "離線包"
  ASK_VALUE=${found[idx - 1]}
  resume_arg --tar "$ASK_VALUE"
}

cmd_install() {
  # --help 不受提權擋：先於 require_elevation 處理（其餘參數仍在提權之後解析）。
  local a
  for a in "$@"; do if [[ "$a" == -h || "$a" == --help ]]; then usage; return 0; fi; done
  require_elevation
  local dry=0 tar="" rc=0 apt_opts=() sim new=() upg=() line
  while (($#)); do
    case "$1" in
      --dry-run) dry=1 ;;
      -y) YES=1 ;;
      --tar)
        shift
        [[ $# -gt 0 ]] || usage_error "--tar 缺少值" "例：--tar dist/web-offline-noble-amd64.tar.gz"
        tar=$1 ;;
      *) usage_error "install 未知的參數：$1" "可用的選項：--tar、-y、--dry-run" ;;
    esac
    shift
  done
  LOCAL_RELEASE=$(offline_release) || die "無法判斷本機的 Ubuntu 版本" "install 須在 Ubuntu（有 dpkg）上執行"

  step "檢查並解開離線包"
  if [[ -n "$tar" ]]; then
    ask_value --flag --tar --value "$tar" --check check_install_tar \
      "要安裝哪個離線包？須是在 $LOCAL_RELEASE 上打包的："
    tar=$ASK_VALUE
  else
    pick_install_tar
  fi
  tar=$ASK_VALUE
  # 索引要靠 apt-ftparchive（apt-utils，Ubuntu server 預設已裝）。ADR 0003 否決了把索引放進離線包，所以缺了就停在這裡。
  command -v apt-ftparchive >/dev/null 2>&1 ||
    die "找不到 apt-ftparchive" "先安裝 apt-utils（離線主機上的 .deb 要自備），再重跑"
  make_work_dir offline-pkg-install
  unpack_offline_tar "$tar" "$WORK_DIR" || die "離線包無法安全解開：$tar" "重新複製離線包，或在【有網路的電腦】重跑 build"
  verify_bundle "$WORK_DIR" || die "離線包驗證失敗，沒有呼叫 apt" "重新複製離線包，或在【有網路的電腦】重跑 build"
  bundle_pkg_names "$WORK_DIR" || die "離線包的 versions.txt 無法使用，沒有呼叫 apt"
  plan_post_install "$(set_of_bundle "$tar")"
  pass "離線包通過 SHA256SUMS 驗證（${#BUNDLE_PKGS[@]} 個套件）"

  step "建立暫存的本地 apt 來源"
  # 來源與清單快取全放在暫存目錄，不寫 /etc/apt；目錄要讓 apt 的 _apt 使用者讀得到，否則 apt 會警告 sandbox 無法存取。
  mkdir -p "$WORK_DIR/.apt/lists/partial"
  chmod -R a+rX "$WORK_DIR"
  printf 'deb [trusted=yes] file:%s ./\n' "$WORK_DIR" >"$WORK_DIR/.apt/sources.list"
  apt_opts=(-o "Dir::Etc::sourcelist=$WORK_DIR/.apt/sources.list" -o "Dir::Etc::sourceparts=-"
    -o "APT::Get::List-Cleanup=0" -o "Dir::State::Lists=$WORK_DIR/.apt/lists"
    -o "Dir::Cache::pkgcache=" -o "Dir::Cache::srcpkgcache=")
  printf '+ (cd %s && apt-ftparchive packages . >Packages)\n' "$WORK_DIR"
  if { ((dry)) || make_index "$WORK_DIR"; } && run "$dry" apt-get "${apt_opts[@]}" update; then
    pass "暫存來源：$WORK_DIR"
  else
    fail "建立暫存來源"
    finish
  fi

  step "預覽將安裝的套件"
  printf '+ apt-get %s -s install --no-install-recommends %s\n' "${apt_opts[*]}" "${BUNDLE_PKGS[*]}"
  if ((!dry)); then
    sim=$(apt-get "${apt_opts[@]}" -s install --no-install-recommends "${BUNDLE_PKGS[@]}") ||
      { fail "apt 模擬安裝失敗（apt-get -s install）"; finish; }
    while IFS= read -r line; do
      if [[ "$line" =~ ^Inst\ ([^\ ]+)\ \[([^]]+)\] ]]; then upg+=("${BASH_REMATCH[1]} ${BASH_REMATCH[2]}")
      elif [[ "$line" =~ ^Inst\ ([^\ ]+) ]]; then new+=("${BASH_REMATCH[1]}"); fi
    done <<<"$sim"
    if ((${#new[@]} + ${#upg[@]} == 0)); then
      skip "本機已有相同或較新的版本，沒有需要安裝或升級的套件"
      run_post_installs "$dry"
      finish
    fi
    if ((${#new[@]})); then printf '將新裝：\n'; printf '  %s\n' "${new[@]}"; fi >&2
    if ((${#upg[@]})); then
      printf '將升級（括號內是目前版本）：\n'
      for line in "${upg[@]}"; do printf '  %s (%s)\n' "${line% *}" "${line#* }"; done
    fi >&2
    warn_service_interruptions ${upg[@]+"${upg[@]}"} >&2
    confirm_change "以上套件會以 apt 裝進本機；比系統現有版本新的相依套件會一併升級，已是相同或較新版本的不會降版。安裝？" ||
      die "已取消" "沒有安裝任何套件"
  else
    skip "--dry-run 不模擬、不確認"
  fi

  step "安裝套件"
  as_root "$dry" apt-get "${apt_opts[@]}" install -y --no-install-recommends "${BUNDLE_PKGS[@]}" || rc=$?
  if ((rc)); then fail "apt-get install（結束碼 $rc）"; finish; fi
  pass "apt-get install"
  run_post_installs "$dry"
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

if [[ "${OFFLINE_PKG_LIB:-}" != "1" ]]; then main "$@"; fi
