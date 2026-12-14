# offline_tool

在【有網路的電腦】為一個【套件組】製作【離線包】，連同整個 repo 帶到斷網的【離線主機】，用 apt 安裝或升級。
入口只有一支 `offline-pkg.sh`：`build` 製作離線包，`install` 安裝。詞彙見 [GLOSSARY.md](GLOSSARY.md)，結構的理由見 [docs/adr/](docs/adr/)。

> apt、dpkg、systemd 的真實動作只用假指令測過，尚未在實機試跑。

```bash
./offline-pkg.sh            # 終端機上進入選單
./offline-pkg.sh --help     # 子命令與參數
```

## 建立套件組

套件組是 `sets/<名稱>.list`，每行一個套件；可寫 `名稱=版本`（`*` 萬用字元，例 `docker-ce=5:27.*`），沒寫版本就取製作當下的最新版。空行與 `#` 開頭的行忽略。

repo 附一個 [sets/docker.list](sets/docker.list)，列出上游 docker-ce 套組（docker-ce、docker-ce-cli、containerd.io、docker-buildx-plugin、docker-compose-plugin）。

只含 Ubuntu 官方套件的套件組不需要任何定義檔，建一個清單就能用：

```bash
printf 'jq\n' > sets/tools.list
./offline-pkg.sh build --set tools --release noble
```

上游來源（像 Docker 的 apt 來源與金鑰指紋）寫在 `packages/<套件>.sh` 套件定義檔，只在 build 的容器內加入，不改動有網路的電腦的 apt 設定；清單點到定義檔所屬的任何一個套件就會啟用它。

## build（有網路的電腦）

需要 docker，且操作者能不加 sudo 執行 `docker info`（在 docker 群組裡）。腳本在 `ubuntu:<版本代號>` 容器內解析相依並下載，所以有網路的電腦不必和離線主機同一個 Ubuntu 版本，但要同一個架構。

```bash
./offline-pkg.sh build --set docker --release noble
```

寫出 `dist/<套件組>-offline-<版本代號>-<架構>.tar.gz`（例：`dist/docker-offline-noble-amd64.tar.gz`）。沒給 `--set` 或 `--release` 時，終端機上以選單挑；沒有終端機就必須明確給。輸出的離線包已存在時，先印出舊檔的大小與日期再確認，`-y` 略過確認。`--dry-run` 只印將執行的指令。

## 搬運

把整個 repo（含 `dist/`）複製到【離線主機】。用 zip 或 USB 複製；git bundle 不含 `dist/`，離線包要另外複製。

## install（離線主機）

```bash
./offline-pkg.sh install
```

腳本先驗證離線包內的 `SHA256SUMS`，再以 apt 從暫存的本地來源安裝，不寫入 `/etc/apt`。確認前列出將新裝與將升級的套件；已是相同或較新版本的套件不重裝、不降版。將升級的套件若屬於會中斷服務的定義檔（例：docker），確認前多印一行警告。安裝成功後依套件組清單的順序執行各定義檔的安裝後動作（docker 會 `systemctl enable --now docker`）。

離線主機要有 `apt-ftparchive`（`apt-utils` 套件）。需要 root 的指令由腳本自己經 sudo 執行，不要用 `sudo ./offline-pkg.sh`。

無人值守（排程、CI）時要明確給參數：

```bash
./offline-pkg.sh build --set docker --release noble -y
./offline-pkg.sh install --tar dist/docker-offline-noble-amd64.tar.gz -y
```

Docker 發佈的埠會直接寫 iptables，ufw 規則擋不住；要限制來源網段請另行處理。

## 更新

套件更新（修補漏洞、換版本）就是重新 build 再 install：在【有網路的電腦】重跑 `build`（清單沒寫版本的套件會取到最新版），搬運後在【離線主機】再跑 `install`。已是相同或較新版本的套件不會動。

從套件組拿掉的套件不會被自動移除。要在【離線主機】手動清理：

```bash
sudo apt remove <套件>
sudo apt autoremove      # 先看它列出的清單，確認都是不再需要的相依再同意
```

## 常見問題排查

- **install 說離線包是別的版本或架構**：離線包是為別的 Ubuntu 版本代號或架構製作的。用 `--release` 指定離線主機的版本代號，在同架構的【有網路的電腦】重跑 `build`。
- **讀不出離線包的版本**：檔名被改過。改回 `<套件組>-offline-<版本代號>-<架構>.tar.gz`。
- **SHA256SUMS 不符，或離線包無法安全解開**：檔案損壞或複製不完整；重新複製，或重跑 `build`。
- **build 說沒有 docker 或 `docker info` 失敗**：安裝 docker，並把操作者加入 docker 群組後重新登入；build 不會自己提權。
- **找不到 apt-ftparchive**：離線主機沒裝 `apt-utils`；它不在離線包內，要先用別的方式裝上。
- **docker 服務沒有啟動**（`[WARN]`／`[FAIL]`）：`systemctl status docker` 看狀態、`journalctl -u docker` 看原因；排除後 `sudo systemctl enable --now docker`。
- **缺少 lib/…**：只帶了腳本本身。整個 repo 一起帶。

## 測試

在 Linux 或 WSL 執行：

```bash
bash tests/run.sh
```
