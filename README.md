# Android 15 GKI 6.6.118 container compatibility check

This project tests the arm64 4 KiB GKI release
[android15-6.6-2026-01_r15](https://source.android.com/docs/core/architecture/kernel/gki-android15-6_6-release-builds).
It is an independent build experiment. The kernel release string identifies the
target module interface. The build is unofficial and has no device certification.

Run the manual **GKI container compatibility** workflow in a public repository
on standard Ubuntu runners. Choose the baseline, the container variant, or both.
The baseline starts from the embedded Google configuration. Both variants use
the same ACK revision, Android Clang r510928, 33 upstream arm64 symbol lists,
module signature protection, and CFI. The container variant adds the options in
[features.txt](features.txt) and the SysV IPC layout patch by
[ll1zt](https://github.com/ll1zt/tb322fc-droidspaces-kernel/tree/42fc23218d42aa6dfec0f343f6814ac7bdd5ad3e/patches).
The build checks SHA-256 before using either external binary data or the patch.

Each job produces a raw Linux kernel, the final configuration, symbol CRCs, BTF
type information, checksums and the corresponding source archive. Artifacts
expire after one day. The Linux source and its changes are covered by the
kernel's COPYING and LICENSES files. The archive contains the base tree. The
container artifact also includes the exact patch applied by build.sh.

To reproduce on Linux x86-64, install the Ubuntu prerequisites from
[the workflow](.github/workflows/build.yml) and run
**bash build.sh containers /path/to/a/new/directory** or select **baseline**.
The output directory must be new. Check SHA256SUMS in the results directory.
A successful compile does not establish device boot or hardware support.
No device image, signing material, deployment or flashing workflow is provided.

## Optional Btrfs experiment

Select `btrfs` explicitly in the build workflow, or use
`bash build.sh btrfs /path/to/a/new/directory`. The existing `both` option
still produces only the baseline and containers builds. The experiment uses
the containers configuration and adds built-in Btrfs with POSIX ACL support.
It verifies the selected dependencies, including the block cgroup I/O path
and Zstd. The extra `virtio-modules.tar.gz` contains the installed
`modules.dep` and the matching PCI and disk module closure in load order.
It is intended for a disposable emulator. No modules are loaded by the build.

Compare the BTF layouts (especially `struct blkcg_gq`), symbol CRCs and
consumer requirements before interpreting any results. A successful build
does not establish binary compatibility or authorize deployment.

The separate `punt-control` option starts from the same container baseline
with Btrfs off. It sets the default of the hidden BLK_CGROUP_PUNT_BIO bool
under BLK_CGROUP and includes the exact Kconfig diff in the artifact.
Compare the final configuration against `containers` first. Only use this
as a single-variable control when that bool is the sole effective change.
Then compare the old and new CRC values and record offsets against `btrfs`.

The `btrfs-private` variant uses the exact `btrfs` configuration and applies
[`blkcg-private.patch`](blkcg-private.patch) on top of the common IPC patch.
The extra spinlock and pending bio list are kept next to the original
`blkcg_gq` in one private allocation. The work item, reference lifetime,
root-group fallback, vendor field and module version checks are retained.
The patch targets only the pinned ACK commit and is included in the artifact.
Check all pre-existing exports, structure layouts, and actual driver loads.
Exercise non-root cgroups under writeback, since root-only I/O skips the
asynchronous queue. This is a research kernel for isolated testing.

## Diskless Arm64 tests

The manual **Arm64 kernel smoke tests** workflow takes a successful build run
and the two raw Image SHA-256 values. It checks the downloads before running
either image under QEMU TCG on the generic Arm virt board with no attached
storage or network. The tiny guest init uses real syscalls to test namespaces,
private tmpfs root changes and interprocess communication. The baseline is a
negative control for PID and IPC namespaces and both IPC mechanisms.
These checks do not use Android, vendor modules, or tablet hardware.

On Ubuntu with qemu-system-arm, gcc-aarch64-linux-gnu, libc6-dev-arm64-cross
and cpio installed, run **bash smoke/run.sh containers /path/to/Image**.
Use **baseline** for the control. Only use a trusted image. The guest init is
compiled into a temporary initramfs on each run.

The optional **upstream_checks** input (locally, **UPSTREAM_CHECKS=true**)
also runs the upstream Linux arm64 **droidspaces check** in the disposable
guests. Each archive and executable is verified against the pinned SHA-256
values for [v6.5.0](https://github.com/ravindu644/Droidspaces-OSS/releases/tag/v6.5.0)
and [v7.6.0](https://github.com/ravindu644/Droidspaces-OSS/releases/tag/v7.6.0).
No Debian package is installed. Only the check subcommand runs, and only inside
the guest. The expected results are 10 of 10 mandatory checks for the container
variant and two missing namespace features on the baseline. Optional features
depend on the guest environment. This does not test an Android installation.
