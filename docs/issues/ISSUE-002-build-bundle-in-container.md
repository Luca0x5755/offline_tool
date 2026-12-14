# 讓 offline-pkg.sh build 在容器內為只含 Ubuntu 套件的套件組製作離線包

## Done when

- `./offline-pkg.sh build --set <名稱> --release <版本代號>` 讀 `sets/<名稱>.list`（每行一個套件名，空行與 `#` 註解行忽略），在 `ubuntu:<版本代號>` 容器內解析相依並下載，寫出 `dist/<名稱>-offline-<版本代號>-<架構>.tar.gz`（PR-SET-01 不含版本的部分、PR-SET-02、PR-BLD-01、PR-BLD-03）。
- 離線包扁平，只含 .deb、`versions.txt`（每行 `套件名 確切版本`）與 `SHA256SUMS`（`sha256sum` 格式）（PR-BLD-04）。
- 沒有 docker 指令或 `docker info` 失敗：`[FAIL]` 並附修正方法（安裝 docker、`sudo usermod -aG docker $USER` 後重新登入）；build 全程不經 sudo（PR-BLD-05）。
- `dist/` 寫出的檔案屬於執行者，不是 root（PR-BLD-06）。
- `build --dry-run` 只印指令，不呼叫真的 docker、不寫檔（PR-BLD-10）。
- `--help </dev/null` 結束碼 0；不帶參數且無終端機結束碼 2；未知子命令或參數結束碼 2；`--help` 與選單顯示 `build [連網]`（install 列可先寫上 `install [停機 提權]` 並以「尚未實作」die）（PR-CLI-01、PR-CLI-02）。
- `tests/test-offline-pkg.sh` 以假 docker 覆蓋以上各項，`bash tests/run.sh` 全綠；舊的 `tests/test-docker*.sh` 仍綠。

## Context

規格：`docs/issues/ISSUE-001-package-set-offline-bundles.md`。結構依 `docs/adr/0002-one-entry-script-with-package-definitions-and-sets.md`，製作方式依 `docs/adr/0004-build-only-inside-an-ubuntu-container.md`。這是第一張票（tracer bullet）：只處理 Ubuntu 官方源的套件、只吃參數；選單、覆寫確認、套件定義檔、版本指定都在後續票。詞彙見 `GLOSSARY.md`。

## Blocked by

Blocked by: none

## Notes

- 照 `/ops-script` 寫入口腳本：skeleton 結構、`#/` 子命令表、測試接縫 `OFFLINE_PKG_LIB=1`、source `lib/ops-lib.sh` 與 `lib/offline.sh` 前檢查檔案存在。可參考現有 `docker.sh` 的寫法，但它在 ISSUE-007 才刪除，這張票不要動它。
- 相依解析不要沿用 `apt-cache depends --recurse`：它列出所有替代項與虛擬套件提供者。在容器內改用 `cp /var/lib/dpkg/status /tmp/pristine-status` 後 `apt-get install --download-only --no-install-recommends -o Dir::State::status=/tmp/pristine-status -o Dir::Cache::Archives=<輸出>`（airgap-docker 的做法）。注意：status 用容器原始的，不是 `/dev/null`，否則會把 essential 套件全抓進來。
- 容器內要跑的腳本放在 repo 裡（例如 `lib/build-in-container.sh`），以唯讀方式掛進容器；輸出目錄掛載後用 `--user "$(id -u):$(id -g)"` 或製作完 `chown`，確保 PR-BLD-06。容器內 apt 需要 root，所以「容器內 root、寫檔時歸還」要想清楚。
- `versions.txt` 從下載到的 .deb 用 `dpkg-deb -f <deb> Package Version` 產生，不要從檔名猜（檔名的 epoch 被編碼成 `%3a`）。
- 架構取有網路的電腦的 `dpkg --print-architecture`（同架構限制）；非 Ubuntu 的有網路的電腦沒有 dpkg 時改用 `docker info` 或 `uname -m` 對應，擇一並在 PR 設計決定說明。
- 支援的版本代號清單寫死在入口腳本（例如 `jammy noble`）；這張票對不在清單的值可以先簡單 exit 2，完整訊息在 ISSUE-006。
- `lib/offline.sh` 的 `bundle_name`、`check_offline_tar` 要配合新檔名與新內容調整；`check_offline_tar` 放寬為接受 `versions.txt`、`SHA256SUMS`。舊 `docker.sh` 仍用這些函式，改動要讓舊測試維持綠，或在同一張票把舊測試對應更新。
- 假 docker 加在 `tests/stubs.sh`：記錄呼叫，`run` 時在掛載的輸出目錄放幾個假 .deb、假 `versions.txt` 來源；`FAKE_DOCKER_MISSING`、`FAKE_DOCKER_INFO_FAIL` 這類開關模擬錯誤。
