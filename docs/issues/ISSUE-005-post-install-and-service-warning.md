# 在 install 執行安裝後動作，並對會中斷服務的升級提出警告

## Done when

- 將升級的套件屬於宣告 `INTERRUPTS_SERVICE` 的定義檔時，確認前多印一行警告，說明哪個服務會重啟、執行中的工作會中斷（例：docker 服務重啟，執行中的容器會停止）（PR-INS-06）。
- apt 安裝成功後，依套件組清單的順序，對有定義檔的套件執行 `post_install "$dry"`；任一失敗記為 `[FAIL]`，其餘仍執行，最後 `finish` 以結束碼 1 收尾（PR-INS-07）。
- `packages/docker.sh` 的 `post_install` 以 `as_root "$dry" systemctl enable --now docker` 啟用服務，重跑結果相同（PR-DEF-02）。
- `--dry-run` 時 `post_install` 只印指令。
- 測試覆蓋：警告出現與不出現（新裝 vs 升級）、post_install 順序、一個失敗其他仍執行；`bash tests/run.sh` 全綠。

## Context

規格：`docs/issues/ISSUE-001-package-set-offline-bundles.md`。定義檔約定見 `docs/adr/0002-one-entry-script-with-package-definitions-and-sets.md`。ISSUE-003 建好 install 的 apt 流程與「將新裝／將升級」清單；ISSUE-004 建好 `packages/docker.sh`。

## Blocked by

Blocked by: ISSUE-003, ISSUE-004

## Notes

- install 要知道套件組的清單順序與哪些套件有定義檔，但離線主機上沒有 `sets/` 對應的資訊保證（離線包不含 `set.list`，ADR 0002 決定不記錄套件組）。可行的來源：離線包檔名的套件組名稱 → repo 內的 `sets/<名稱>.list`（整個 repo 會帶到離線主機，ADR 0001）。若找不到清單，就依 `versions.txt` 的套件名找定義檔、照字母序執行並 `[WARN]` 說明；選定做法寫進 PR 的設計決定。
- 「將升級」取自 ISSUE-003 的 apt 模擬結果，不要另外比對版本。
- `post_install` 不可 `die`／`exit`（ADR 0002）；入口腳本用 `if post_install "$dry"; then pass …; else fail …; fi` 計數。
- docker 的 live-restore 不在範圍內，只警告不設定。
