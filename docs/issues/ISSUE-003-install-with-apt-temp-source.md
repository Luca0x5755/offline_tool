# 讓 offline-pkg.sh install 驗證離線包並以 apt 從暫存本地來源安裝

## Done when

- `./offline-pkg.sh install --tar <離線包> [-y]` 解開後先依 `SHA256SUMS` 驗證；任何 .deb 不符或缺漏就 `[FAIL]` 並停止，不呼叫 apt（PR-INS-01）。
- 安全解包只接受扁平的 .deb、`versions.txt`、`SHA256SUMS`；子目錄、連結、其他檔名一律拒絕（PR-INS-02）。
- 離線包檔名的版本代號或架構和本機不同時拒絕（PR-INS-03）。
- 在暫存目錄用 `apt-ftparchive` 產生索引，`apt-get` 以 `-o` 覆寫只讀這個來源安裝；`/etc/apt` 下沒有任何檔案被建立或修改（PR-INS-04）。
- 確認前列出將新裝與將升級的套件（apt 模擬結果）；已是相同或較新版本的套件不重裝、不降版（PR-INS-05）。
- 無終端機且沒有 `--tar` 時結束碼 2；無終端機且沒有 `-y` 時結束碼 2（PR-INS-08 無人值守部分）。
- `install --dry-run` 只印指令，不確認、不安裝；第一行仍 `require_elevation`（PR-INS-09）。
- `tests/test-offline-pkg.sh` 以假 apt-get、apt-ftparchive、sha256sum 覆蓋以上各項，`bash tests/run.sh` 全綠。

## Context

規格：`docs/issues/ISSUE-001-package-set-offline-bundles.md`。安裝方式依 `docs/adr/0003-install-with-apt-from-a-temporary-local-source.md`。離線包格式由 ISSUE-002 決定（扁平 .deb＋`versions.txt`＋`SHA256SUMS`）。這張票不處理套件定義檔的 `post_install` 與停機警告（ISSUE-005），也不處理終端機上挑選離線包的選單（ISSUE-006）。

## Blocked by

Blocked by: ISSUE-002

## Notes

- 子命令標籤是 `install [停機 提權]`；`require_elevation` 在參數解析之前；所有 root 指令經 `as_root "$dry"`；確認用 `confirm_change`（ops-script 規則）。
- apt 只讀暫存來源的寫法可參考 pyapt：`-o Dir::Etc::sourcelist=<暫存 list> -o Dir::Etc::sourceparts=- -o APT::Get::List-Cleanup=0`，來源行 `deb [trusted=yes] file:<暫存目錄> ./`；`Dir::State::Lists` 也要指向暫存目錄，否則會動到系統的清單快取。暫存目錄必須是 apt 的 `_apt` 使用者讀得到的位置（`/tmp` 下 mktemp 的目錄權限要開），否則 apt 會警告 sandbox 無法存取。
- 「已有較新版本就不降版」是 apt 的預設行為，但要用 `apt-get install <套件名>`（不是 `./x.deb` 檔案路徑），並且以 `versions.txt` 的套件名呼叫。
- 待決問題（規格 Open questions）：離線主機沒有 `apt-ftparchive`（apt-utils）時怎麼辦。預設做法是 `[FAIL]` 並說明要先裝 apt-utils；若實作時發現更好的做法，決定後寫進 PR 的設計決定。
- 舊 `docker.sh install` 用的 `install_debs`（`dpkg -i`）留給 ISSUE-007 一併移除，這張票不要刪它。
- 解包沿用 `lib/offline.sh` 的 `check_offline_tar`／`unpack_offline_tar`，ISSUE-002 已放寬接受兩個固定檔名。
