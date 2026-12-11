#!/usr/bin/env bash
# 假的 apt-cache、apt-get、dpkg、systemctl、sudo：放在 $T/bin、排在 PATH 最前面。
# 每次呼叫記一行到 $T/calls（指令與參數），測試從這裡看腳本做了什麼。
# 本機版本由 $T/os-release（OFFLINE_OS_RELEASE 指向它）與 FAKE_ARCH 決定。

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
if [[ "$1" == --print-architecture ]]; then echo "${FAKE_ARCH:-amd64}"; exit 0; fi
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
