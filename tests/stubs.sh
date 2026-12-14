#!/usr/bin/env bash
# 假的 apt-cache、apt-get、dpkg、systemctl、sudo、docker：放在 $T/bin、排在 PATH 最前面。
# 每次呼叫記一行到 $T/calls（指令與參數），測試從這裡看腳本做了什麼。
# 本機版本代號由 $T/os-release（OFFLINE_OS_RELEASE 指向它）決定；假 dpkg 回報的架構預設 amd64（FAKE_DPKG_ARCH 可改）。
# 假 docker 的開關：FAKE_DOCKER_INFO_FAIL（docker info 失敗）、FAKE_DOCKER_RUN_FAIL（docker run 失敗）；
# 沒有 docker、沒有 dpkg 的情境用 make_safe_path，因為執行測試的機器可能真的裝了它們（WSL 會帶出 Windows 的 docker）。

make_stubs() {
  mkdir -p "$T/bin"
  : >"$T/calls"
  printf 'NAME="Ubuntu"\nVERSION_CODENAME=%s\n' "${1:-noble}" >"$T/os-release"
  export OFFLINE_OS_RELEASE="$T/os-release" CALLS="$T/calls" PATH="$T/bin:$PATH"

  cat >"$T/bin/apt-cache" <<'SH'
#!/usr/bin/env bash
echo "apt-cache $*" >>"$CALLS"
[[ -z "${FAKE_APTCACHE_FAIL:-}" ]] || exit 100
cat <<'OUT'
docker.io
  Depends: containerd
  Depends: <virtual-thing>
containerd
docker-compose-v2
<virtual-thing>
libc6:i386
OUT
SH

  cat >"$T/bin/apt-get" <<'SH'
#!/usr/bin/env bash
echo "apt-get $*" >>"$CALLS"
[[ "$1" == download ]] || exit 1
shift
for p in "$@"; do : >"${p}_1.0_amd64.deb"; done
SH

  cat >"$T/bin/dpkg" <<'SH'
#!/usr/bin/env bash
if [[ "$1" == --print-architecture ]]; then echo "${FAKE_DPKG_ARCH:-amd64}"; exit 0; fi
echo "dpkg $*" >>"$CALLS"
exit "${FAKE_DPKG_RC:-0}"
SH

  cat >"$T/bin/systemctl" <<'SH'
#!/usr/bin/env bash
echo "systemctl $*" >>"$CALLS"
exit "${FAKE_SYSTEMCTL_RC:-0}"
SH

  cat >"$T/bin/sudo" <<'SH'
#!/usr/bin/env bash
[[ -z "${FAKE_SUDO_DENY:-}" ]] || exit 1
while [[ "${1:-}" == -* ]]; do shift; done
[[ $# -gt 0 ]] || exit 0
echo "sudo $*" >>"$CALLS"
exec "$@"
SH
  # 假 docker：info 看 FAKE_DOCKER_INFO_FAIL；run 時在掛成 /out 的目錄放假 .deb、versions.txt、SHA256SUMS，
  # 模擬容器內腳本的產出（容器內腳本自己的行為由 tests/lib/test-build-in-container.sh 驗）。
  cat >"$T/bin/docker" <<'SH'
#!/usr/bin/env bash
echo "docker $*" >>"$CALLS"
case "${1:-}" in
  info) [[ -z "${FAKE_DOCKER_INFO_FAIL:-}" ]] || exit 1; exit 0 ;;
  run)
    [[ -z "${FAKE_DOCKER_RUN_FAIL:-}" ]] || exit 125
    shift
    while (($#)); do
      if [[ "$1" == -v ]]; then
        shift
        rest=${1#*:}
        if [[ "${rest%%:*}" == /out ]]; then outdir=${1%%:*}; fi
      fi
      shift
    done
    printf 'a\n' >"$outdir/a_1.0_amd64.deb"
    printf 'b\n' >"$outdir/b_1%3a2.0_amd64.deb"
    printf 'a 1.0\nb 2:2.0\n' >"$outdir/versions.txt"
    (cd "$outdir" && sha256sum -- *.deb >SHA256SUMS)
    ;;
  *) exit 1 ;;
esac
SH

  chmod +x "$T/bin/"*
}

# make_bundle 路徑 [檔名...]：造一個合規的離線包（扁平的 .deb）。
make_bundle() {
  local out=$1 src
  shift
  src="$(mktemp -d "$T/src.XXXX")"
  (($#)) || set -- containerd_1.0_amd64.deb docker.io_1.0_amd64.deb
  (cd "$src" && touch "$@" && tar czf "$out" -- "$@")
}

# make_safe_path [不要的假指令...]：在 $T/safebin 造一個只放必要工具與假指令的目錄，印出路徑。
# 用來模擬「沒有 docker」「沒有 dpkg」：把 PATH 設成它，真的 docker、dpkg 就不在了。
# 裡面的 uname 是假的：-m 回報 $FAKE_UNAME_M（預設 x86_64），其餘轉給真的。要在 make_stubs 之後呼叫。
make_safe_path() {
  local d="$T/safebin" t f skip real_uname
  mkdir -p "$d"
  for t in bash env sed tar gzip mktemp dirname basename cat cp mv rm mkdir rmdir chmod id sort grep wc cut tr \
    tail head ls touch sha256sum stat readlink awk date find sleep; do
    if f=$(command -v "$t"); then ln -sf "$f" "$d/$t"; fi
  done
  for f in "$T/bin/"*; do
    t=${f##*/}
    for skip in "$@"; do [[ "$t" == "$skip" ]] && continue 2; done
    ln -sf "$f" "$d/$t"
  done
  real_uname=$(command -v uname)
  rm -f "$d/uname"
  cat >"$d/uname" <<SH
#!/usr/bin/env bash
if [[ "\${1:-}" == -m ]]; then echo "\${FAKE_UNAME_M:-x86_64}"; exit 0; fi
exec "$real_uname" "\$@"
SH
  chmod +x "$d/uname"
  printf '%s\n' "$d"
}
