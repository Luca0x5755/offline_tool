#!/usr/bin/env bash
# 套件定義檔：Docker 上游 docker-ce 套組（約定見 docs/adr/0002）。
# 只被入口腳本 offline-pkg.sh source；只放變數宣告與 post_install，不在 source 時執行任何指令。

# 直接執行時拒絕（與入口腳本拒絕被 source 的方向相反）。
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  printf '✗ packages/docker.sh 是套件定義檔，不能直接執行\n    請經入口腳本使用：offline-pkg.sh build --set <套件組> --release <版本代號>\n' >&2
  exit 2
fi

# 上游 apt 來源，只在 build 的容器內加入。
# 來源與指紋出處：https://docs.docker.com/engine/install/ubuntu/
#   金鑰 https://download.docker.com/linux/ubuntu/gpg，指紋 9DC8 5822 9FC7 DD38 854A E2D8 8D81 803C 0EBF CD88。
# shellcheck disable=SC2034 # 這些變數由入口腳本 source 後讀取
PKG_REPO_URL="https://download.docker.com/linux/ubuntu"
# shellcheck disable=SC2034
PKG_REPO_KEY_URL="https://download.docker.com/linux/ubuntu/gpg"
# shellcheck disable=SC2034
PKG_REPO_KEY_FPR="9DC858229FC7DD38854AE2D88D81803C0EBFCD88"
# apt 來源行的 component（deb URL 版本代號 component），與套件組無關。
# shellcheck disable=SC2034
PKG_REPO_COMPONENT="stable"

# 這個定義檔所屬的套件：套件組清單點到其中任何一個，build 就在容器內加入上游來源。
# shellcheck disable=SC2034
PKG_PACKAGES=(docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin)

# 升級這個定義檔的套件會讓服務重啟：install 在確認前警告（ADR 0002）。
# 服務名與影響只用來組警告文字，live-restore 不在這裡設定。
# shellcheck disable=SC2034
INTERRUPTS_SERVICE=1
# shellcheck disable=SC2034
PKG_SERVICE_NAME="docker"
# shellcheck disable=SC2034
PKG_INTERRUPT_NOTE="執行中的容器會停止"

# 安裝後動作；約定：接收 $dry、不呼叫 die 或 exit、以回傳值表示失敗。
# 重跑結果相同：systemctl enable --now 對已啟用且執行中的服務不會有任何改變。
post_install() {
  as_root "$1" systemctl enable --now docker
}
