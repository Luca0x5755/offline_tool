#!/usr/bin/env bash
# ops-lib 本體：從 ops-script 骨架逐字複製，不准手改；要改就改骨架、升版號，再同步回來。
# 只定義函式與全域狀態，由各腳本在 set -euo pipefail 之後 source。

# ---- BEGIN ops-lib v16 ----
# 終端機探針：全區段唯一碰 -t 的地方，測試覆寫它來模擬終端機。
_is_tty() { [[ -t "$1" ]]; }

# 顏色：stderr 非終端機、NO_COLOR 非空、TERM=dumb 任一成立即關閉。可重複呼叫。
# 看 stderr 不看 stdout：上色的畫面全走 stderr，`2> log` 才不會把色碼寫進檔案。
# 顏色只有三種意思：紅黃綠是結果、青色 ? 是在等操作者、粗體是段落。用一般色不用亮色：亮黃、亮綠在淺色主題看不清。
color_init() {
  if _is_tty 2 && [[ -z "${NO_COLOR:-}" && "${TERM:-}" != "dumb" ]]; then
    RED=$'\033[31m'; GREEN=$'\033[32m'; YELLOW=$'\033[33m'; CYAN=$'\033[36m'
    BOLD=$'\033[1m'; RESET=$'\033[0m'
  else
    RED=""; GREEN=""; YELLOW=""; CYAN=""; BOLD=""; RESET=""
  fi
  # 等待記號：每個讀輸入的行以它開頭。無色時照樣印 ?，意思不只靠顏色。
  ASK_MARK="$CYAN?$RESET "
}
color_init

# die_with CODE 標題 [怎麼修...]：先寫錯什麼、再寫怎麼修，全走 stderr。
die_with() {
  local code=$1 title=${2:-發生錯誤} line
  shift $(($# < 2 ? $# : 2))
  printf '%s✗ %s%s\n' "$RED$BOLD" "$title" "$RESET" >&2
  for line in "$@"; do printf '    %s\n' "$line" >&2; done
  exit "$code"
}
die() { die_with 1 "$@"; }

# confirm 提示：預設 No；只有 y／yes（不分大小寫）回 0，EOF 也是 No。
confirm() {
  local ans=""
  printf '%s%s [y/N] ' "$ASK_MARK" "$1" >&2
  read -r ans || true
  case "$ans" in [yY] | [yY][eE][sS]) return 0 ;; *) return 1 ;; esac
}

# confirm_change 提示：改動系統前的確認，提示由呼叫端寫明會改什麼。-y（YES=1）不問就過；
# 沒有 -y 又沒終端機 exit 2；終端機上預設 No。呼叫前先列出受影響的對象，操作者才答得出來。
confirm_change() {
  if ((${YES:-0})); then return 0; fi
  _is_tty 0 || die_with 2 "需要確認" "沒有終端機，無法詢問；確定要做就加 -y"
  confirm "$1"
}

# require_tty [怎麼修...]：只看 stdin。缺值要詢問的路徑先過這關，沒有終端機就 exit 2。
# 修法由呼叫端給（點名該補的選項）；不給才用通用句。
require_tty() {
  (($#)) || set -- "改用選項或參數傳入所需的值，或在終端機中執行"
  _is_tty 0 || die_with 2 "需要終端機" "$@"
}

# ---- 結果回報 ----
# 計數與訊息：每個行程從 0 開始。計數一律用 $((…))，不用 ((n++))（n 為 0 時回傳 1，set -e 會中止）。
N_PASS=0; N_FAIL=0; N_WARN=0; N_SKIP=0
ISSUES=()

# ---- 繼續指令 ----
# RESUME_CMD 子命令名、RESUME_ARGS 原參數（皆由 run_command 在區段外記下），之後接 resume_arg 補登的值。
# 沒記下子命令（例如不走這種 run_command 的腳本）就不印，所以 -u 下也安全。
RESUME_CMD=""; RESUME_ARGS=()

# resume_arg 參數...：子命令在互動中問來一個值，就補登它的等價參數（例：resume_arg --pick alpha,gamma）。
# 補了，重跑才不會再問一次；沒問過的值不必補，原參數已經在了。
resume_arg() { RESUME_ARGS+=("$@"); }

# print_resume：沒做完就停下時印一行繼續指令，走 stderr、寫法同選單的等價指令。
# 逐步模式的 q 與 finish 有 fail 共用它；從不自動加 -y，互動按過的確認重跑時要再確認一次。
# 單純字元原樣印，其餘用 %q 保住含空白的參數。
print_resume() {
  local w line
  [[ -n "$RESUME_CMD" ]] || return 0
  line="→ ${SCRIPT_NAME:-${0##*/}} $RESUME_CMD"
  for w in ${RESUME_ARGS[@]+"${RESUME_ARGS[@]}"}; do
    if [[ "$w" =~ ^[A-Za-z0-9_.,:/=@%+-]+$ ]]; then line+=" $w"; else line+=" $(printf '%q' "$w")"; fi
  done
  printf '%s\n' "$line" >&2
}

# ---- 逐步模式 ----
# 全域狀態（本區段保留的名稱）：STEP_ON 開關、STEP_ALL 已按 a、STEP_N 目前步驟的流水號。
STEP_ON=0; STEP_ALL=0; STEP_N=0

# enable_step_mode：開啟逐步模式。停點讀 stdin，所以沒有終端機就 exit 2、什麼都還沒做。
# 由子命令在解析完參數後呼叫；修法點名 --step，因為操作者只能拿掉它。
enable_step_mode() {
  require_tty "拿掉 --step，或在終端機中執行"
  STEP_ON=1
}

# _step_gate 標題：停點。Enter 執行；a 執行並讓之後不再停；q 或 EOF 先印總表、點名停在哪一步之前，exit 1；
# 其他輸入（含 y）重問。沒有跳過：跳過的步驟若記成 [PASS] 就是說謊。
_step_gate() {
  local ans=""
  while true; do
    printf '%s[Enter 執行、a 之後不再停、q 離開] ' "$ASK_MARK" >&2
    # 最後一行沒有換行時 read 回非 0 但 ans 有值：有值就照常處理，只有真正的 EOF 才當 q。
    read -r ans || [[ -n "$ans" ]] || ans=q
    case "$ans" in
      "") return 0 ;;
      [aA]) STEP_ALL=1; return 0 ;;
      [qQ])
        printf '\n' >&2
        print_summary
        printf '停在步驟 %d「%s」之前\n' "$STEP_N" "$1" >&2
        print_resume
        exit 1
        ;;
    esac
  done
}

# step 標題 [說明行...]：步驟標題，走 stderr。說明行（選填，1–3 行）只在逐步模式印；
# 逐步模式下標題帶流水號並在執行前停一次（a 之後只印不停）。停點掛在 step、不掛在 run：
# 掛在 run 會讓被跳過的步驟記成 [PASS]。
step() {
  local title=$1 line
  shift
  if ((!STEP_ON)); then
    printf '%s== %s%s\n' "$BOLD" "$title" "$RESET" >&2
    return 0
  fi
  STEP_N=$((STEP_N + 1))
  printf '%s== 步驟 %d：%s%s\n' "$BOLD" "$STEP_N" "$title" "$RESET" >&2
  for line in "$@"; do printf '   %s\n' "$line" >&2; done
  if ((!STEP_ALL)); then _step_gate "$title"; fi
}

# _tagline 縮排 "[標籤] 內容"：只給標籤上色，內容維持預設色；[SKIP] 不上色。
_tagline() {
  local c=""
  case "$2" in "[PASS] "*) c=$GREEN ;; "[WARN] "*) c=$YELLOW ;; "[FAIL] "*) c=$RED ;; esac
  printf '%s%s%s%s %s\n' "$1" "$c" "${2%%] *}]" "${c:+$RESET}" "${2#*] }" >&2
}

pass() { N_PASS=$((N_PASS + 1)); _tagline "" "[PASS] $*"; }
skip() { N_SKIP=$((N_SKIP + 1)); _tagline "" "[SKIP] $*"; }
warn() {
  N_WARN=$((N_WARN + 1)); ISSUES+=("[WARN] $*")
  _tagline "" "[WARN] $*"
}
fail() {
  N_FAIL=$((N_FAIL + 1)); ISSUES+=("[FAIL] $*")
  _tagline "" "[FAIL] $*"
}

# print_summary：總表走 stderr，並重列所有 fail 與 warn。
# 空陣列在 -u 下要用 ${arr[@]+"${arr[@]}"}，舊版 bash 直接展開會當成未設定變數。
print_summary() {
  local line
  printf '總計：pass %d  fail %d  warn %d  skip %d\n' "$N_PASS" "$N_FAIL" "$N_WARN" "$N_SKIP" >&2
  for line in ${ISSUES[@]+"${ISSUES[@]}"}; do _tagline "  " "$line"; done
}

# finish：印總表後結束；有任何 fail 結束碼為 1，否則 0。
finish() {
  print_summary
  if ((N_FAIL > 0)); then print_resume; exit 1; fi
  exit 0
}

# ---- 多選器 ----
# _ms_toggle LO HI：切換 MS_SEL 的第 LO～HI 項（1 起算）；越界的部分忽略。
_ms_toggle() {
  local i lo=$1 hi=$2 t
  if ((lo > hi)); then t=$lo; lo=$hi; hi=$t; fi
  # 夾進 1..n：越界的部分直接不走，不靠迴圈跑完再丟棄。
  if ((lo < 1)); then lo=1; fi
  if ((hi > ${#MS_SEL[@]})); then hi=${#MS_SEL[@]}; fi
  for ((i = lo; i <= hi; i++)); do MS_SEL[i - 1]=$((1 - MS_SEL[i - 1])); done
}

# _ms_apply 一行輸入：a 全選、n 全不選、「3」「5-7」切換；不認得的記號忽略。
_ms_apply() {
  local tok i toks=()
  # 用 read -a 切詞：for tok in $1 會讓 * 與 ? 依目前目錄的檔名展開。
  read -ra toks <<<"$1" || true
  for tok in ${toks[@]+"${toks[@]}"}; do
    if [[ "$tok" =~ ^[aA]$ ]]; then
      for i in "${!MS_SEL[@]}"; do MS_SEL[i]=1; done
    elif [[ "$tok" =~ ^[nN]$ ]]; then
      for i in "${!MS_SEL[@]}"; do MS_SEL[i]=0; done
    elif [[ "$tok" =~ ^([0-9]{1,6})-([0-9]{1,6})$ ]]; then
      _ms_toggle "$((10#${BASH_REMATCH[1]}))" "$((10#${BASH_REMATCH[2]}))"
    elif [[ "$tok" =~ ^[0-9]{1,6}$ ]]; then
      _ms_toggle "$((10#$tok))" "$((10#$tok))"
    fi
  done
}

# _ms_check 編號...：把預設勾選寫進 MS_SEL；編號越界是呼叫端的 bug，以結束碼 1 點名它。
_ms_check() {
  local tok
  for tok in "$@"; do
    if ! [[ "$tok" =~ ^[0-9]{1,6}$ ]] || ((10#$tok < 1 || 10#$tok > ${#MS_SEL[@]})); then
      die "multiselect --checked 的編號無效：$tok" "只能給 1～${#MS_SEL[@]} 的編號"
    fi
    MS_SEL[10#$tok - 1]=1
  done
}

# multiselect [--checked "編號..."] 標題 項目...（MS_SEL 為本區段保留的全域名）：畫面與提示走 stderr；確定後 stdout 每行一個選中的編號（1 起算、遞增）、回傳 0。
# --checked：預設勾選，空白或換行分隔，與本函式的輸出同形；只是畫面的初始狀態，Enter 照目前勾選確定。
# 取消（q、什麼都沒選就 Enter，或讀到 EOF）回傳 1、stdout 無輸出；用 return，由呼叫端決定怎麼收尾。
multiselect() {
  local checked="" title line="" i n w picked=0 toks=()
  if [[ "${1-}" == "--checked" ]]; then checked=$2; shift 2; fi
  title=$1
  shift
  local items=("$@")
  n=${#items[@]}
  w=${#n}
  MS_SEL=()
  for ((i = 0; i < n; i++)); do MS_SEL+=(0); done
  read -r -d '' -a toks <<<"$checked" || true
  _ms_check ${toks[@]+"${toks[@]}"}
  while true; do
    printf '%s%s（例：1 3 5-7；a 全選、n 全不選、Enter 確定、q 取消）\n' "$ASK_MARK" "$title" >&2
    # 編號在前、標記在後，編號欄寬依項目數；與選單的 `N) 名稱` 對齊。
    for ((i = 0; i < n; i++)); do
      printf '  %*d) [%s] %s\n' "$w" "$((i + 1))" "$( ((MS_SEL[i])) && echo x || echo ' ')" "${items[i]}" >&2
    done
    printf '輸入編號：' >&2
    IFS= read -r line || return 1
    if [[ -z "${line//[[:space:]]/}" ]]; then break; fi
    if [[ "$line" =~ ^[[:space:]]*[qQ][[:space:]]*$ ]]; then return 1; fi
    _ms_apply "$line"
  done
  for ((i = 0; i < n; i++)); do
    if ((MS_SEL[i])); then printf '%d\n' "$((i + 1))"; picked=1; fi
  done
  ((picked)) || return 1
}

# ---- 單選器 ----
# select_one [--help-with 函式] 標題 項目... [說明列]：畫面與提示走 stderr；輸入有效編號即選定，stdout 印該編號（1 起算）、回傳 0。
# Enter、q 或讀到 EOF 回傳 1、stdout 無輸出；越界或看不懂的輸入說明後重問（只讀一個值，忽略它等於沒反應）。
# --help-with：最後一個參數是 0 號列的文字，由呼叫端與其他項目用同一套欄位排好；選 0 就呼叫該函式
# （輸出導到 stderr）再重畫；0 在迴圈內消化，永遠不回傳。
select_one() {
  local help_fn="" help_row="" title line="" i n w
  if [[ "${1-}" == "--help-with" ]]; then help_fn=$2; shift 2; fi
  title=$1
  shift
  if [[ -n "$help_fn" ]]; then
    help_row=${!#}
    set -- "${@:1:$#-1}"
  fi
  local items=("$@")
  n=${#items[@]}
  w=${#n}
  while true; do
    printf '%s%s（q 取消）\n' "$ASK_MARK" "$title" >&2
    for ((i = 0; i < n; i++)); do printf '  %*d) %s\n' "$w" "$((i + 1))" "${items[i]}" >&2; done
    if [[ -n "$help_fn" ]]; then printf '  %*d) %s\n' "$w" 0 "$help_row" >&2; fi
    printf '輸入編號：' >&2
    # 不設 IFS=：讓 read 去掉前後空白，「 3 」照樣選得到。
    read -r line || return 1
    case "$line" in "" | [qQ]) return 1 ;; esac
    if [[ -n "$help_fn" && "$line" =~ ^[0-9]{1,6}$ ]] && ((10#$line == 0)); then
      "$help_fn" >&2
      continue
    fi
    if [[ "$line" =~ ^[0-9]{1,6}$ ]] && ((10#$line >= 1 && 10#$line <= n)); then
      printf '%d\n' "$((10#$line))"
      return 0
    fi
    printf '無效的選項：%s\n' "$line" >&2
  done
}

# pick_by_name 旗標 值 項目...：無人值守時的挑選。值是逗號分隔的項目名稱，逐一與項目整串精確比對（分大小寫）；
# 輸出與 multiselect 相同（stdout 每行一個編號、1 起算、遞增、不重複），呼叫端兩條路共用同一段收尾。
# 收名稱不收編號：編號跟著清單順序走，清單一改，排程裡的編號就指到別的項目。
# 空值或任何一個不認得的名稱都以結束碼 2 結束，訊息列出可用的名稱。
pick_by_name() {
  local flag=$1 raw=$2 v i hit hint vals=() sel=()
  shift 2
  local items=("$@")
  hint="可用的名稱（逗號分隔）：$(IFS=,; printf '%s' "${items[*]}")"
  for i in "${!items[@]}"; do sel+=(0); done
  [[ -n "$raw" ]] || die_with 2 "$flag 沒有值" "$hint"
  # -d '' 讀到輸入結尾：值裡的換行留在欄位內、比對失敗；預設的 read 只讀第一行，會讓「alpha\n其他」蒙混過關。
  # 補一個逗號再切：read 會丟掉結尾的空欄位，補上之後「alpha,」的空名稱才留得下來、被擋。
  IFS=, read -r -d '' -a vals < <(printf '%s,' "$raw") || true
  for v in "${vals[@]}"; do
    hit=0
    for i in "${!items[@]}"; do
      if [[ "$v" == "${items[i]}" ]]; then sel[i]=1; hit=1; fi
    done
    ((hit)) || die_with 2 "$flag 的值無效：${v:-（空）}" "$hint"
  done
  for i in "${!items[@]}"; do
    if ((sel[i])); then printf '%d\n' "$((i + 1))"; fi
  done
}

# pick_one_by_name 旗標 值 項目...：pick_by_name 的單選版，select_one 的無人值守路徑；給了不只一個名稱就以結束碼 2 結束。
pick_one_by_name() {
  local flag=$1 picks
  picks=$(pick_by_name "$@") || exit "$?"
  [[ "$picks" != *$'\n'* ]] || die_with 2 "$flag 只能選一個：$2" "只給一個名稱，不要用逗號列出多個"
  printf '%s\n' "$picks"
}

# ---- 輸入 ----
# ask_value --flag 旗標 --value 值 [--default 預設輸入] [--check 函式] 問句：自由值（如路徑）的唯一入口，結果寫進 ASK_VALUE。
# 旗標有值：只跑檢查，不合格 exit 2、合格就採用，不提問也不補登（原參數已記下）。
# 旗標沒值：沒有終端機 exit 2、點名旗標（預設輸入不在無人值守時採用）；有終端機就提問——
#   Enter 有預設輸入就採用、沒有就重問；檢查不合格印理由後重問；EOF 印繼續指令、exit 1；沒有取消字，q 是普通值。
#   成功就 resume_arg 旗標 值，繼續指令重跑時不再問。
# 不用 stdout 交回：呼叫端寫成 $(...) 會在子 shell 裡補登，補登就丟了。值會印進繼續指令，所以不可問機密。
# 檢查函式收一個值；不合格時 stdout 印理由、回傳非 0。
ask_value() {
  local flag="" value="" def="" check="" q line why
  while (($# > 1)); do
    case "$1" in
      --flag) flag=$2 ;;
      --value) value=$2 ;;
      --default) def=$2 ;;
      --check) check=$2 ;;
      *) break ;;
    esac
    shift 2
  done
  q=$1
  if [[ -n "$value" ]]; then
    why=$(_ask_check "$check" "$value") || die_with 2 "$flag 的值無效：$value" "$why"
    ASK_VALUE=$value
    return 0
  fi
  require_tty "改用 $flag 指定，或在終端機中執行"
  while true; do
    printf '%s%s %s' "$ASK_MARK" "$q" "${def:+[$def] }" >&2
    IFS= read -r line || [[ -n "$line" ]] || _ask_eof "$flag"
    [[ -n "$line" ]] || line=$def
    [[ -n "$line" ]] || continue
    if why=$(_ask_check "$check" "$line"); then break; fi
    printf '%s\n' "$why" >&2
  done
  # shellcheck disable=SC2034 # ASK_VALUE 由呼叫端讀；沒用 ask_value 的腳本也逐字帶著這個區段
  ASK_VALUE=$line
  resume_arg "$flag" "$line"
}

# _ask_check 函式 值：沒給檢查函式就通過；給了就照它的結果，理由走 stdout。
_ask_check() { [[ -z "$1" ]] || "$1" "$2"; }

# _ask_eof 旗標：讀到輸入結束就是放棄，印繼續指令讓操作者補上旗標重跑。
_ask_eof() {
  printf '\n%s✗ 已取消：沒有讀到 %s 的值%s\n' "$RED$BOLD" "$1" "$RESET" >&2
  print_resume
  exit 1
}
# ---- END ops-lib ----
