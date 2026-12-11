# 詞彙表

**離線包**：
在「有網路的電腦」上製作的一個 `.tar.gz`，只含 `.deb` 檔，沒有子目錄。檔名是
`<名稱>-offline-<版本代號>-<架構>.tar.gz`（例：`docker-offline-noble-amd64.tar.gz`），
只能裝在相同 Ubuntu 版本代號、相同架構的「離線主機」上。
_避免_：安裝包、bundle、tarball

**有網路的電腦**：
執行 `build` 製作離線包的機器。須與要安裝的「離線主機」同一個 Ubuntu 版本代號與架構，
相依套件的版本才會吻合。
_避免_：線上機、build 機

**離線主機**：
執行 `install`、沒有網路的 Ubuntu 機器；離線包與整個 repo 都要帶過去。
_避免_：GitLab 伺服器、目標機、server、內網機
