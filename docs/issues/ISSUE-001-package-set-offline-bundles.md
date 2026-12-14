# 以套件組製作離線包，在離線主機用 apt 安裝或升級

## Why

同一批離線主機要部署一組固定的套件（如 docker-ce、jq），內容會隨時間改變，套件也要定期更新以修補漏洞。
現在一個離線包只能裝一種套件、不能選版本、製作機必須和離線主機同版本，安裝用 `dpkg -i` 可能把系統套件降版。

## Scope

入口腳本 `offline-pkg.sh`（`build`、`install`）、套件組清單 `sets/<名稱>.list`、套件定義檔 `packages/<套件>.sh`
（第一個是 `packages/docker.sh`，上游 docker-ce 套組）、`lib/offline.sh` 的離線包格式與檢查、README、測試。

## Promises

- PR-SET-01 — `sets/<名稱>.list` 每行一個套件，可寫 `名稱=版本`（含 `*` 萬用字元）；空行與 `#` 註解行忽略。
- PR-SET-02 — 清單沒寫版本的套件，取製作當下的最新版。
- PR-BLD-01 — `build` 在 `ubuntu:<版本代號>` 容器內解析相依並下載，不改動有網路的電腦的 apt 設定。
- PR-BLD-02 — 套件定義檔宣告的上游來源只加在容器內，加入前核對金鑰指紋；不符時 build 失敗。
- PR-BLD-03 — 離線包檔名為 `<套件組名稱>-offline-<版本代號>-<架構>.tar.gz`，預設寫到 `dist/`。
- PR-BLD-04 — 離線包扁平，只含 .deb、`versions.txt`（每個 .deb 的套件名與確切版本）與 `SHA256SUMS`。
- PR-BLD-05 — 沒有 docker 或 `docker info` 失敗時，build 失敗並說明要安裝 docker 或加入 docker 群組；build 不提權。
- PR-BLD-06 — `dist/` 下寫出的離線包屬於執行 build 的操作者。
- PR-BLD-07 — 離線包已存在時，先印出舊檔的大小與日期再 `confirm_change`；`-y` 略過確認，無終端機且沒有 `-y` 時結束碼 2。
- PR-BLD-08 — `--set` 名稱不存在時結束碼 2 並列出有效的套件組；`--release` 不在支援清單時結束碼 2 並列出支援的版本代號。
- PR-BLD-09 — 無終端機時缺 `--set` 或 `--release`，結束碼 2；終端機上以單選選單詢問。
- PR-BLD-10 — `build --dry-run` 只印出將執行的指令，不下載、不寫檔。
- PR-INS-01 — `install` 解開離線包後先驗證 `SHA256SUMS`；任何一個 .deb 不符或缺漏就停止，不安裝。
- PR-INS-02 — 安全解包只接受扁平的 .deb、`versions.txt`、`SHA256SUMS`；其他條目、子目錄、連結一律拒絕。
- PR-INS-03 — 離線包的版本代號或架構和本機不同時，拒絕安裝。
- PR-INS-04 — 在暫存目錄產生索引，以 apt 只讀這個暫存來源安裝；不寫入 `/etc/apt`。
- PR-INS-05 — 確認前列出將新裝與將升級的套件；已是相同或較新版本的套件不重裝、不降版。
- PR-INS-06 — 將升級的套件屬於宣告 `INTERRUPTS_SERVICE` 的定義檔時，確認前多印一行該服務會重啟的警告。
- PR-INS-07 — 安裝成功後，依清單順序執行各套件定義檔的 `post_install`；失敗記為 `[FAIL]`，其餘仍執行。
- PR-INS-08 — 無終端機時缺 `--tar` 結束碼 2；終端機上列出 `dist/` 下符合本機版本代號與架構的離線包單選。
- PR-INS-09 — `install --dry-run` 只印出將執行的指令，不確認、不安裝；仍先要求提權。
- PR-DEF-01 — 直接執行 `packages/<套件>.sh` 時拒絕並說明要經入口腳本。
- PR-DEF-02 — `packages/docker.sh` 的 `post_install` 執行 `systemctl enable --now docker`，重跑結果相同。
- PR-CLI-01 — `--help </dev/null` 結束碼 0；不帶參數且無終端機結束碼 2；未知子命令或參數結束碼 2。
- PR-CLI-02 — 選單與 `--help` 顯示 `build [連網]` 與 `install [停機 提權]`。

## Out of scope

- 整台離線主機的系統套件更新（離線版 apt upgrade）：規模屬另一個工具，等套件組做法上線後再評估。
- 離線包簽章：需先決定金鑰管理。
- 自動移除套件組拿掉的套件，以及在離線主機記錄套件組：不做，README 寫手動清理步驟。
- 跨架構製作（qemu）、podman、一次 build 多個版本代號、`--step` 分步模式。
- 舊 `docker.sh` 與舊離線包檔名的相容。

## Decisions

- 一支入口腳本＋套件定義檔＋套件組清單 → [ADR 0002](../adr/0002-one-entry-script-with-package-definitions-and-sets.md)
- 用 apt 從暫存本地來源安裝 → [ADR 0003](../adr/0003-install-with-apt-from-a-temporary-local-source.md)
- 只在容器裡製作 → [ADR 0004](../adr/0004-build-only-inside-an-ubuntu-container.md)
- 整個 repo 帶到離線主機、離線包放 dist/ → [ADR 0001](../adr/0001-carry-whole-repo-with-bundles-in-dist.md)
- 入口命名 `offline-pkg.sh`（避免與 `lib/offline.sh` 混淆）；否決 `offline.sh`。
- Docker 只用上游 docker-ce 套組；否決保留 Ubuntu docker.io 或兩者並存（腳本與測試加倍）。
- 版本代號支援清單寫死在入口腳本；否決從有網路的電腦讀取。
- 不支援 `--step`；否決分步模式（步驟少，接續指令整個重跑即可）。

## Open questions

- 清單的 `名稱=版本` 萬用字元要用 apt 原生語法，還是 build 時以 `apt-cache madison` 前綴比對換成確切版本？兩者的 epoch（`5:`）處理不同；實作前在 noble 容器實測決定。
- `apt-ftparchive` 不在離線主機上時怎麼辦（apt-utils 未裝的最小系統）：失敗並說明，或改用離線包內附？
