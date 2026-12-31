#!/usr/bin/env bash
# Compile Android Common Kernel on a clean Linux x86-64 host.
set -euo pipefail
export LC_ALL=C
variant=${1:?select a build variant}
case $variant in baseline|containers|btrfs|punt-control|btrfs-private) ;; *) exit 2 ;; esac
repo=$(cd "$(dirname "$0")" && pwd)
mkdir -- "${2:?pass a new empty working directory}"
cd "$2"
work=$PWD
out=$work/out
results=$work/results
mkdir "$results" "$out"
ack=350f378eb496c856c82d81aace74f992c9e2041e
clang_rev=62dc563017359bca29c4a08f5f27d8ecae763462
ipc_rev=42fc23218d42aa6dfec0f343f6814ac7bdd5ad3e
release=6.6.118-android15-8-g350f378eb496-ab14943902-4k

download() {
    curl -q -fLsS --proto '=https' --retry 3 --max-time 240 "$1" -o "$2"
    printf '%s  %s\n' "$3" "$2" | sha256sum --check -
}
fetch_tree() {
    local dir=$1 remote=$2 rev=$3
    git init -q "$dir"
    git -C "$dir" remote add origin "$remote"
    local -a opts=(--depth=1 --no-tags)
    if [[ $# == 4 ]]; then
        git -C "$dir" sparse-checkout set --cone "$4"
        opts+=(--filter=blob:none)
    fi
    git -C "$dir" -c protocol.version=2 fetch -q "${opts[@]}" origin "$rev"
    git -C "$dir" checkout -q --detach "$rev"
    test "$(git -C "$dir" rev-parse HEAD)" = "$rev"
}

download https://dl.google.com/android/gki/gki-certified-boot-android15-6.6-2026-01_r15.zip \
    google.zip e866666b0d9b8321e61f8e4351f872cca3a39ce36dfc56e5cc331d89881e9224
printf 'Fetching ACK %s\n' "$ack"
fetch_tree common https://github.com/aosp-mirror/kernel_common.git "$ack"
printf 'Fetching Android Clang %s\n' "$clang_rev"
fetch_tree llvm https://android.googlesource.com/platform/prebuilts/clang/host/linux-x86 \
    "$clang_rev" clang-r510928
export PATH="$work/llvm/clang-r510928/bin:$PATH"
export LD_LIBRARY_PATH="$work/llvm/clang-r510928/lib:${LD_LIBRARY_PATH:-}"
clang --version | tee "$results/clang.txt"
grep -Fq 'based on r510928' "$results/clang.txt"
grep -Fq '477610d4d0d988e69dbc3fae4fe86bff3f07f2b5' "$results/clang.txt"
pahole --version
python3 -I -B "$repo/prepare.py" "$out"
cp "$out/.config" reference.config
if [[ $variant != baseline ]]; then
    download "https://raw.githubusercontent.com/ll1zt/tb322fc-droidspaces-kernel/$ipc_rev/patches/0001-kabi-sysvipc-6.6.patch" \
        ipc.patch f451ff74cc6a69ed3198da3f3aac42497bc7bece36103d08bc6ddb8169597377
    git -C common apply --check "$work/ipc.patch"
    git -C common apply "$work/ipc.patch"
    test "$(git -C common diff --name-only)" = include/linux/sched.h
    cp ipc.patch "$results/"
    while read -r feature; do
        common/scripts/config --file "$out/.config" --enable "$feature"
    done < "$repo/features.txt"
    common/scripts/config --file "$out/.config" --disable TRIM_UNUSED_KSYMS
    if [[ $variant == btrfs || $variant == btrfs-private ]]; then
        common/scripts/config --file "$out/.config" --enable BTRFS_FS --enable BTRFS_FS_POSIX_ACL
        if [[ $variant == btrfs-private ]]; then
            patch="$repo/blkcg-private.patch"
            git -C common apply --check --whitespace=error "$patch"
            git -C common apply --whitespace=error "$patch"
            git -C common diff --check -- block
            test "$(git -C common diff --name-only)" = \
                $'block/blk-cgroup.c\nblock/blk-cgroup.h\ninclude/linux/sched.h'
            cp "$patch" "$results/"
        fi
    elif [[ $variant == punt-control ]]; then
        # A promptless bool cannot be reliably selected by editing .config.
        # Set only its default in the pinned source and save the exact diff.
        python3 -I -B - <<'PY'
from pathlib import Path

path = Path("common/block/Kconfig")
old = "config BLK_CGROUP_PUNT_BIO\n\tbool\n"
text = path.read_text()
if text.count(old) != 1:
    raise SystemExit("Review the block cgroup configuration")
path.write_text(text.replace(old, old + "\tdefault y if BLK_CGROUP\n"))
PY
        git -C common diff --check -- block/Kconfig
        git -C common diff -- block/Kconfig > "$results/punt-control.patch"
        test -s "$results/punt-control.patch"
    fi
fi
export ARCH=arm64 LLVM=1 LLVM_IAS=1 CROSS_COMPILE_COMPAT=arm-linux-gnueabi-
export KBUILD_BUILD_USER=gki KBUILD_BUILD_HOST=linux KBUILD_BUILD_VERSION=1
export KBUILD_BUILD_TIMESTAMP
KBUILD_BUILD_TIMESTAMP=$(git -C common show -s --format=%cD HEAD)
build=(make -C common O="$out" KERNELRELEASE="$release")
"${build[@]}" olddefconfig
common/scripts/diffconfig reference.config "$out/.config" | tee "$results/changes.txt"
for flag in ARM64_4K_PAGES MODULES MODVERSIONS MODULE_SIG MODULE_SIG_ALL MODULE_SIG_PROTECT \
    SYSTEM_TRUSTED_KEYRING LTO_NONE CFI_CLANG DEBUG_INFO_BTF; do
    grep -qx "CONFIG_$flag=y" "$out/.config" || { echo "Missing $flag"; exit 1; }
done
if [[ $variant != baseline ]]; then
    grep -qx '# CONFIG_TRIM_UNUSED_KSYMS is not set' "$out/.config" || { echo "Expected TRIM_UNUSED_KSYMS disabled"; exit 1; }
    ! grep -q '^CONFIG_UNUSED_KSYMS_WHITELIST=' "$out/.config" || { echo "Unexpected UNUSED_KSYMS_WHITELIST"; exit 1; }
    while read -r feature; do
        grep -qx "CONFIG_$feature=y" "$out/.config" || { echo "Missing $feature"; exit 1; }
    done < "$repo/features.txt"
    if [[ $variant == btrfs || $variant == btrfs-private ]]; then
        for feature in BTRFS_FS BTRFS_FS_POSIX_ACL BLK_CGROUP_PUNT_BIO CRYPTO_XXHASH \
            RAID6_PQ XOR_BLOCKS ZSTD_COMPRESS ZSTD_DECOMPRESS; do
            grep -qx "CONFIG_$feature=y" "$out/.config" || { echo "Missing $feature"; exit 1; }
        done
    elif [[ $variant == punt-control ]]; then
        grep -qx 'CONFIG_BLK_CGROUP=y' "$out/.config"
        grep -qx 'CONFIG_BLK_CGROUP_PUNT_BIO=y' "$out/.config"
        grep -qx '# CONFIG_BTRFS_FS is not set' "$out/.config"
    fi
else
    grep -qx 'CONFIG_TRIM_UNUSED_KSYMS=y' "$out/.config" || { echo "Missing TRIM_UNUSED_KSYMS"; exit 1; }
fi
cp "$out/.config" "$results/kernel.config"
df -h .
"${build[@]}" -s -j"$(nproc)" Image modules
cmp "$out/.config" "$results/kernel.config"
test "$(cat "$out/include/config/kernel.release")" = "$release"
test -s "$out/Module.symvers"
if [[ $variant != baseline ]]; then
    ! grep -q '^[[:space:]]*"' "$out/include/generated/gki_module_unprotected.h" || { echo "Expected empty gki_module_unprotected.h"; exit 1; }
else
    grep -q 'module_layout' "$out/include/generated/gki_module_unprotected.h"
fi
grep -q '^[[:space:]]*"' "$out/include/generated/gki_module_protected_exports.h"
cp "$out/arch/arm64/boot/Image" "$out/Module.symvers" "$out/abi_symbollist.raw" \
    "$out/include/config/kernel.release" \
    "$out/include/generated/gki_module_unprotected.h" \
    "$out/include/generated/gki_module_protected_exports.h" "$results/"
llvm-objcopy --dump-section .BTF="$results/vmlinux.btf" "$out/vmlinux" "$out/btf-copy.elf"
test -s "$results/vmlinux.btf"
# Check that the files being published describe this exact arm64 Image.
python3 -I -B - "$results" "$release" <<'PY'
import gzip
from pathlib import Path
import sys

root = Path(sys.argv[1])
image = (root / "Image").read_bytes()
if image[56:60] != b"ARM\x64" or b"Linux version " + sys.argv[2].encode() + b" " not in image:
    raise SystemExit("Unexpected Image architecture or release")
start = image.index(b"IKCFG_ST") + 8
end = image.index(b"IKCFG_ED", start)
if gzip.decompress(image[start:end]) != (root / "kernel.config").read_bytes():
    raise SystemExit("Image configuration differs from the checked configuration")
btf = (root / "vmlinux.btf").read_bytes()
if not btf.startswith(b"\x9f\xeb\x01\x00") or image.count(btf) != 1:
    raise SystemExit("BTF mismatch between Image and vmlinux")
print("Verified Image architecture, release, embedded configuration and BTF")
PY
if [[ $variant == btrfs || $variant == btrfs-private ]]; then
    # Use the same build's module signatures and dependency metadata for a
    # disposable Arm64 virt guest. Never put the build tree in the artifact.
    stage=$work/modules-staged
    "${build[@]}" -s INSTALL_MOD_PATH="$stage" INSTALL_MOD_STRIP=1 modules_install
    moddir=$stage/lib/modules/$release
    test -s "$moddir/modules.dep"
    python3 -I -B "$repo/pack_virtio.py" "$moddir" "$results/virtio-modules.tar.gz"
    cp "$repo/pack_virtio.py" "$results/"
fi
# Include the exact corresponding kernel sources. Exclude the build tree and keys.
git -C common archive --format=tar --prefix=common/ HEAD | zstd -T2 -3 -o "$results/common.tar.zst"
cp "$repo/build.sh" "$repo/prepare.py" "$repo/features.txt" "$repo/README.md" "$results/"
printf '%s\n' "$variant" > "$results/variant.txt"
cd "$results"
sha256sum -- * > SHA256SUMS
sha256sum --check SHA256SUMS
