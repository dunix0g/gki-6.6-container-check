#!/usr/bin/env bash
# Test the unmodified artifact in a short-lived Arm virt machine. No disk or NIC.
set -euo pipefail
export LC_ALL=C
variant=${1:?expected baseline or containers}
case "$variant" in baseline|containers) ;; *) exit 2 ;; esac
image=$(realpath "${2:?supply a raw Image file}")
test -f "$image"
src=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
mkdir -p "$tmp"/fs/{dev,devices,proc,sys,stage}
touch "$tmp/fs/gki-test-guest"
aarch64-linux-gnu-gcc -Wall -Wextra -Werror -O2 -static -DVARIANT="\"$variant\"" \
    "$src/init.c" -o "$tmp/fs/init" -lrt
cd "$tmp"
if [[ ${UPSTREAM_CHECKS:-false} == true ]]; then
    mkdir -p fs/{tmp,var/lib,run,etc}
    while read -r version name archive_digest elf_digest; do
        pkg="droidspaces_${version}-1_arm64.deb"
        curl -q -fsSL --proto '=https' --retry 2 --max-time 60 \
            "https://github.com/ravindu644/Droidspaces-OSS/releases/download/v$version/$pkg" -o "$pkg"
        printf '%s  %s\n' "$archive_digest" "$pkg" | sha256sum -c -
        dpkg-deb --fsys-tarfile "$pkg" | tar -xOf - ./usr/bin/droidspaces > "fs/$name"
        printf '%s  %s\n' "$elf_digest" "fs/$name" | sha256sum -c -
        chmod 0755 "fs/$name"
    done < "$src/upstream.sha256"
    test -x fs/check65 && test -x fs/check76 || exit 1
fi
(cd fs && find . -print0 | cpio --null -o --format=newc --owner=0:0) > initramfs.cpio
sha256sum "$image"
qemu-system-aarch64 --version
timeout -k 10s 180s qemu-system-aarch64 \
    -machine virt,gic-version=3 -accel tcg -cpu max -smp 2 -m 1536M \
    -nodefaults -display none -serial stdio -monitor none -nic none -no-reboot \
    -kernel "$image" -initrd initramfs.cpio \
    -append 'console=ttyAMA0,115200 earlycon=pl011,0x9000000 rdinit=/init' \
    | tr -d '\r' | tee boot.log
grep -Fxq "SMOKE PASS $variant" boot.log
grep -Fxq "SMOKE kernel $variant 6.6.118-android15-8-g350f378eb496-ab14943902-4k aarch64" boot.log
if grep -Eq 'SMOKE (ERROR|FAIL)|Kernel panic|Oops:|BUG:|WARNING: CPU:' boot.log; then exit 1; fi
if [[ ${UPSTREAM_CHECKS:-false} == true ]]; then
    python3 -I -B "$src/verify.py" "$variant" boot.log
fi
