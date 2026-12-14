# 讓 build 讀取套件定義檔，加入上游 docker-ce 來源並支援版本指定

## Done when

- 套件組清單的一行可寫 `名稱=版本`，版本可含 `*`（例 `docker-ce=5:27.*`）；build 選出符合的確切版本並寫進 `versions.txt`；沒有符合的版本時 `[FAIL]` 並列出可用版本（PR-SET-01 的版本部分）。
- `packages/docker.sh` 宣告上游來源（download.docker.com 的網址、套件組成 docker-ce、docker-ce-cli、containerd.io、docker-buildx-plugin、docker-compose-plugin 中由清單點名者）與金鑰指紋；清單點到定義檔所屬的套件時，build 只在容器內加入該來源，加入前核對指紋，不符時 `[FAIL]`（PR-BLD-02）。
- 直接執行 `packages/docker.sh` 時拒絕並說明要經 `offline-pkg.sh`（PR-DEF-01）。
- 套件定義檔的約定（ADR 0002）在 `packages/` 下有一份範例可循：只有變數宣告與 `post_install` 函式（這張票的 `post_install` 可以先是空殼，ISSUE-005 才執行它）。
- 測試覆蓋：版本指定命中與不命中、指紋不符、有網路的電腦的 apt 設定未被動到、直接執行定義檔被拒；`bash tests/run.sh` 全綠。

## Context

規格：`docs/issues/ISSUE-001-package-set-offline-bundles.md`。定義檔約定見 `docs/adr/0002-one-entry-script-with-package-definitions-and-sets.md`，容器製作見 `docs/adr/0004-build-only-inside-an-ubuntu-container.md`。ISSUE-002 已建好在容器內製作的流程。

## Blocked by

Blocked by: ISSUE-002

## Notes

- 待決問題（規格 Open questions）：`名稱=版本` 的萬用字元要交給 apt 原生語法，還是先用 `apt-cache madison` 前綴比對換成確切版本。先在 `ubuntu:noble` 容器裡實測兩者對 epoch（`5:27.*`）的處理，選一種，寫進 PR 的設計決定。airgap-docker 的做法：`apt-cache madison docker-ce | awk '{print $3}'` 後比對 MAJOR／MAJOR.MINOR／MAJOR.MINOR.PATCH 前綴（注意 `27.1` 不可誤中 `27.10`）。
- 只 pin 清單上寫了版本的套件；docker-ce 與 docker-ce-cli 版本須一致，這件事由使用者在清單上寫一致，腳本不替他推導。
- 金鑰：容器內 `curl` 取 `https://download.docker.com/linux/ubuntu/gpg`，`gpg --show-keys --with-colons` 取指紋比對定義檔的值，再 `gpg --dearmor` 到 `/etc/apt/keyrings/`，來源行用 `signed-by=`。指紋值從 Docker 官方文件取得並在定義檔註明出處。
- 定義檔在主機端被 source（讀變數），容器內只拿到需要的值（網址、指紋、元件），不要把整個定義檔丟進容器執行。
- 拒絕被直接執行的守衛：`[[ "${BASH_SOURCE[0]}" == "$0" ]]` 時印說明、exit 2（與 `docker.sh` 拒絕被 source 方向相反）。
