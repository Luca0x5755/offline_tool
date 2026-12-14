# 加上終端機選單、覆寫確認與輸入檢查

## Done when

- build：無終端機時缺 `--set` 或 `--release` 結束碼 2 並說明缺哪個參數；終端機上以 `select_one` 列出 `sets/*.list` 的名稱、支援的版本代號清單讓操作者單選（PR-BLD-09）。
- build：`--set` 名稱不存在時結束碼 2 並列出有效套件組；`--release` 不在支援清單時結束碼 2 並列出支援的版本代號（PR-BLD-08）。
- build：輸出的離線包已存在時，先印出舊檔的大小與修改日期，再 `confirm_change`；`-y` 略過，無終端機且沒有 `-y` 時結束碼 2，`--dry-run` 不問（PR-BLD-07）。
- install：終端機上沒給 `--tar` 時，以 `select_one` 列出 `dist/` 下符合本機版本代號與架構的離線包；一個都沒有時 `[FAIL]` 並說明要先在有網路的電腦 build（PR-INS-08 終端機部分）。
- 互動挑選後，中斷時印出的接續指令帶有對應參數（`resume_arg`），不會再問一次。
- `tests/test-offline-pkg-terminal.sh`（仿 `tests/test-docker-terminal.sh`）覆蓋選單路徑，`tests/test-offline-pkg.sh` 覆蓋結束碼 2 的各情況；`bash tests/run.sh` 全綠。

## Context

規格：`docs/issues/ISSUE-001-package-set-offline-bundles.md`。ISSUE-002、ISSUE-003 已有只吃參數的 build 與 install；這張票補齊 ops-script 的互動與無人值守規則。

## Blocked by

Blocked by: ISSUE-002, ISSUE-003

## Notes

- 名稱挑選走 `pick_one_by_name`／`select_one`，不要手寫 `case` 比對（ops-script 的 Picking 規則）；套件組名稱取自 `sets/*.list` 的檔名主幹。
- 值的詢問走 `ask_value`，不要包在 `$(...)` 裡，否則接續指令登記會遺失。
- 提示要先說理由再問（ops-script「Asking the operator」），例如覆寫確認：「dist/web-offline-noble-amd64.tar.gz 已存在（12 MB，2026-12-01）。覆寫後舊的離線包無法復原。覆寫？」。
- 現有 `tests/test-docker-terminal.sh` 示範了怎麼在測試裡模擬終端機，照抄它的手法。
