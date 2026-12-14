# 離線主機上用 apt 從暫存的本地來源安裝，不用 dpkg -i

## 決定

- `install` 解開離線包並驗證 `SHA256SUMS` 後，在暫存目錄用 `apt-ftparchive` 產生 Packages 索引，再以 `apt-get install` 只讀這個來源安裝（`-o Dir::Etc::sourcelist=… -o Dir::Etc::sourceparts=-` 之類的覆寫），不寫入 `/etc/apt`。
- 離線包格式不變：仍是扁平的 .deb 加固定檔名的紀錄；索引在離線主機上安裝時才產生。

## 否決的做法

- **`dpkg -i` 一次裝全部 .deb**：原本的做法，最簡單，Docker 官方的離線安裝也這樣做。但 dpkg 預設會把比已裝版本舊的套件降版，降版時不檢查相依（dpkg(1)）；離線主機更新過後再裝舊的離線包，可能把 libc6 這類系統套件降回舊版。多個檔案一次 `-i` 遇到 Pre-Depends 時，順序也沒有文件保證。
- **在離線包裡附預先產生的 apt 套件庫（Packages、Release）**：離線主機不必有 `apt-ftparchive`，但離線包不再扁平，安全解包的檢查要放寬到子目錄。
- **把本地來源寫進 `/etc/apt/sources.list.d` 並設 `trusted=yes`**：kubespray-offline 的做法，但會改動離線主機的 apt 設定，且要處理本地來源與既有來源的優先順序。

## 為什麼

套件要定期更新，`install` 同時是第一次安裝與升級。apt 會自己排安裝順序、跳過已是最新的套件、不降版，正好符合升級的需求。代價是離線主機需要 `apt-ftparchive`（apt-utils，Ubuntu server 預設已裝）。
