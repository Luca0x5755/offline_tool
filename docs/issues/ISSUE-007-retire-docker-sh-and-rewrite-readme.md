# 移除 docker.sh，新增 docker 套件組並改寫 README

## Done when

- `docker.sh`、`tests/test-docker.sh`、`tests/test-docker-terminal.sh` 已刪除；`lib/offline.sh` 只剩 `offline-pkg.sh` 用得到的函式（`install_debs` 的 `dpkg -i` 路徑、`resolve_deps`／`parse_dep_pkgs` 等不再使用者移除），`tests/lib/test-offline.sh` 對應更新。
- `sets/docker.list` 存在，列出 docker-ce 套組，可直接 `./offline-pkg.sh build --set docker --release noble`。
- README 改寫為 `offline-pkg.sh` 的用法：建立套件組、build、搬運、install、更新（重新 build 再 install）、常見問題排查；含「從套件組拿掉套件後，在離線主機上手動清理」：`sudo apt remove <套件>`，再 `sudo apt autoremove`（先看它列出的清單再確認）。
- `grep -rn "docker.sh\|dpkg -i" README.md GLOSSARY.md docs/adr lib offline-pkg.sh packages` 沒有指向舊做法的殘留（ADR 否決項的敘述除外）。
- `bash tests/run.sh` 全綠；`bash -n` 與 shellcheck 對 `offline-pkg.sh`、`lib/*.sh`、`packages/*.sh` 零發現（沒有 shellcheck 時說明跳過）。
- 規格 `docs/issues/ISSUE-001-package-set-offline-bundles.md` 的 Promises 搬到持久位置後刪除規格檔（`/implement` 的收尾流程），本機議題全部刪除。

## Context

規格：`docs/issues/ISSUE-001-package-set-offline-bundles.md`。這是最後一張票：前面的票讓新舊兩套並存以保持測試全綠，這張收掉舊的。ADR 0001 已不再提「一種套件一支腳本」，README 的結構說明要與 `docs/adr/` 一致。

## Blocked by

Blocked by: ISSUE-005, ISSUE-006

## Notes

- README 仍要保留「apt、dpkg、systemd 的真實動作只用假指令測過」這類誠實聲明，直到有人實機試跑。
- README 的範例套件組用 `sets/docker.list`；另舉一個只含 Ubuntu 套件的小例子（例如 jq）說明不需要定義檔。
- Docker 發佈埠會繞過 ufw 的提醒保留。
- 刪除前 `grep -rn` 確認沒有其他檔案 source 被移除的函式。
