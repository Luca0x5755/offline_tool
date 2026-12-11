# offline_tool

在【有網路的電腦】製作 Ubuntu 套件的離線包，連同整個 repo 帶到斷網的【離線主機】安裝。
一種套件一支腳本；目前有 `docker.sh`。詞彙見 [GLOSSARY.md](GLOSSARY.md)，結構的理由見 [ADR 0001](docs/adr/0001-one-script-per-package-with-shared-lib.md)。

> apt、dpkg、systemd 的真實動作只用假指令測過，尚未在實機試跑。

## Docker

```bash
./docker.sh            # 終端機上進入選單
./docker.sh --help     # 子命令與參數
```

1. 在【有網路的電腦】執行 `./docker.sh build`：打包 docker.io、docker-compose-v2 與全部相依的 .deb，
   預設寫到 `dist/docker-offline-<版本代號>-<架構>.tar.gz`（例：`dist/docker-offline-noble-amd64.tar.gz`）。
   有網路的電腦必須和離線主機同一個 Ubuntu 版本代號與架構，相依版本才會吻合。
2. 把整個 repo（含 `dist/`）複製到【離線主機】。用 zip 或 USB 複製；git bundle 不含 `dist/`，離線包要另外複製。
3. 在【離線主機】執行 `./docker.sh install`：檢查離線包的版本與本機相同、列出套件、確認後 `dpkg -i`，再啟用並啟動 docker 服務。
   需要 root 的指令由腳本自己經 sudo 執行，不要用 `sudo ./docker.sh`。

無人值守（排程、CI）時要明確給參數：

```bash
./docker.sh build --tar dist/docker-offline-noble-amd64.tar.gz
./docker.sh install --tar dist/docker-offline-noble-amd64.tar.gz -y
```

Docker 發佈的埠會直接寫 iptables，ufw 規則擋不住；要限制來源網段請另行處理。

### 常見問題排查

- **install 說離線包是別的版本**：離線包是在別的 Ubuntu 版本或架構上打的。在與離線主機相同版本的【有網路的電腦】重跑 `build`。
- **讀不出離線包的版本**：檔名被改過。改回 `docker-offline-<版本代號>-<架構>.tar.gz`。
- **dpkg -i 失敗（相依錯誤）**：離線包缺相依，或兩台的版本不同。在【有網路的電腦】重跑 `build` 再安裝。
- **docker 服務沒有啟動**（`[WARN] docker 服務沒有啟動`）：`systemctl status docker` 看狀態、`journalctl -u docker` 看原因；排除後 `sudo systemctl enable --now docker`。
- **離線包無法安全解開**：檔案損壞或複製不完整；重新複製，或在【有網路的電腦】重跑 `build`。
- **缺少 lib/…**：只帶了腳本本身。整個 repo 一起帶。

## 測試

在 Linux 或 WSL 執行：

```bash
bash tests/run.sh
```
