# SPDX-License-Identifier: GPL-3.0-or-later

# The Linux targets: root file systems, publishers, checksums, the defaults.

const WHO = "bysl cleanroom"

const USAGE = """
Installs the shipped installer on a cold system (a fresh WSL distribution, a Windows
Sandbox, a root file system in a user namespace), starts BAYSOL there, runs a short fit
and uninstalls. Not part of `bysl precommit`: it needs the built installer and downloads
root file systems.

    bysl cleanroom [--target NAME]... [--installer FILE] [--workload DIR]
                   [--project NAME] [--cache DIR] [--dry-run] [--runner]

    --target NAME     a target, repeatable: ubuntu, fedora, debian, almalinux, rocky,
                      opensuse-tumbleweed, arch (x86-64 only), gentoo, slackware, void,
                      void-musl, alpine (default: every one this processor has an image
                      for). A musl target (alpine, void-musl) must refuse the .run
    --installer FILE  the shipped installer: the squashfs .run (it needs FUSE) on
                      Linux, the .exe on Windows
    --workload DIR    the folder of the workload projects (bysl fits export); the fit
                      runs --project from it; without it the fit is skipped (on the
                      Sandbox too)
    --project NAME    the workload project of the fit (default SASDMJ9)
    --cache DIR       root file systems and the scratch of the runs (default: a
                      cleanroom folder in the structure cache; on a WSL host a folder
                      on the Windows side, /mnt/<drive>/...)
    --dry-run         prints the plan and every command; runs nothing
    --runner          the Windows runner target: the .exe is installed on THIS machine
                      by a fresh user, a fit runs, then the install is removed. Also
                      chosen on a GitHub runner (GITHUB_ACTIONS=true) with no Sandbox

Gating: the file decides. An .exe runs in the Windows Sandbox (a Windows x64 host), or in
the runner target (`--runner`, or a GitHub runner without a Sandbox); a .run
runs in the WSL targets (a Windows host, or an x86-64 WSL host that cannot make user
namespaces, through wsl.exe). A Linux host (x86-64 or arm64, WSL or not) runs the targets
in rootless user namespaces (`unshare --map-root-user --map-auto`: a root file system
unpacked, entered with chroot; needs util-linux, `newuidmap` and a /etc/subuid range, no
sudo, no container runtime). A skipped run is a FAILURE (`FAILED (skipped)`), so a run
that cannot happen on this host exits 1. The dry run lists every plan and exits 0. A macOS
host runs a .dmg under `sandbox-exec`: an empty home, the builder's home and tools hidden,
the same macOS as the host.
"""

"The blob store of Docker Hub, and an anonymous pull token for a repository of it."
const REGISTRY = "https://registry-1.docker.io/v2/"
pull_token(repo) =
    "https://auth.docker.io/token?service=registry.docker.io&" *
    "scope=repository:$repo:pull"

"The blobs of Red Hat's UBI 9 minimal image (anonymous)."
const UBI_BLOBS = "https://registry.access.redhat.com/v2/ubi9/ubi-minimal/blobs/sha256:"

"Where Void publishes its root file systems (sha256sum.txt lists the sums)."
const VOID_LIVE = "https://repo-default.voidlinux.org/live/current/"

"""
The Linux targets. `refresh`: what the guest runs before the install command, to bring
the package index of a bare image up to date. `file`/`url`/`sha256`: the root file
system, its publisher's address and the SHA-256 of the file (checked on every download).
`manager`: the package manager of the distribution (`Platform.install_command` gives the
`fuse3` command). `musl`: a musl system (only the glibc check runs there).

Verified by an HTTP GET/HEAD and the publisher's checksum file:
- opensuse-tumbleweed: `refresh` sets short zypper download timeouts (30 s, 2 tries), so a
  slow mirror of the repository fails an attempt quickly and the next attempt of the retry
  loop (`retry_script`) gets another mirror; with the defaults one attempt took minutes
  and five attempts ended after 29 minutes on a mirror that did not answer (2026-12-22).
- ubuntu: cloud-images.ubuntu.com/wsl/noble holds only manifests now, so the WSL root file
  system is taken from the Ubuntu Base release (cdimage.ubuntu.com/ubuntu-base, 24.04.5);
  SHA256SUMS of releases/noble/release lists the sum.
- fedora: dl.fedoraproject.org releases/45/Container/x86_64/images, Fedora-WSL-Base-45-1.4
  (gzip tar); the sum is in Fedora-Container-45-1.4-x86_64-CHECKSUM.
- almalinux, rocky, opensuse-tumbleweed, arch, gentoo: the filesystem layer of the
  image of the distribution on Docker Hub, pinned by its digest (the digest is the
  SHA-256). Arch publishes x86-64 only. Guix and NixOS have no official single root file
  system and are not targets.
- slackware: the `current` image of aclemons/slackware on Docker Hub, by digest.
- void, void-musl: repo-default.voidlinux.org/live/current, sha256sum.txt.
- debian: cdimage.debian.org cloud/trixie/latest, debian-13-nocloud-amd64.tar.xz; the
  sum is the SHA-512 of SHA512SUMS, the SHA-256 here is of the downloaded file.
- alpine: dl-cdn.alpinelinux.org v3.25 minirootfs (latest-releases.yaml lists the sum).
"""
const LINUX_TARGETS = [
    (name = "ubuntu", label = "Ubuntu 24.04", manager = :apt, musl = false,
        file = "ubuntu-base-24.04.5-base-amd64.tar.gz",
        url = "https://cdimage.ubuntu.com/ubuntu-base/releases/noble/release/" *
              "ubuntu-base-24.04.5-base-amd64.tar.gz",
        sha256 = "e77b6f10c2590cef872b33ee9f635a0e3fd1f57fb074c0e52b5c7f56147a0c86",
        arm64 = (file = "ubuntu-base-24.04.5-base-arm64.tar.gz",
            url = "https://cdimage.ubuntu.com/ubuntu-base/releases/noble/release/" *
                  "ubuntu-base-24.04.5-base-arm64.tar.gz",
            sha256 = "a91d5a93010193712d346d761372b7c9db6dfcf093893161c64ca107f05914f2",
        )),
    (name = "fedora", label = "Fedora 45", manager = :dnf, musl = false,
        file = "Fedora-WSL-Base-45-1.4.x86_64.wsl",
        url = "https://dl.fedoraproject.org/pub/fedora/linux/releases/45/Container/" *
              "x86_64/images/Fedora-WSL-Base-45-1.4.x86_64.wsl",
        sha256 = "d20e476140d4cb121b85b1ad2b8fd6bf9fc2750140a7212ad4051ae3c6bd1e23",
        arm64 = (file = "Fedora-WSL-Base-45-1.4.aarch64.wsl",
            url = "https://dl.fedoraproject.org/pub/fedora/linux/releases/45/Container/" *
                  "aarch64/images/Fedora-WSL-Base-45-1.4.aarch64.wsl",
            sha256 = "9a25779562113c10ce8f480857217d52f6a386cee2301752d2a34a320e8fd35c",
        )),
    (name = "opensuse-tumbleweed", label = "openSUSE Tumbleweed", manager = :zypper,
        musl = false,
        refresh = "sed -i -E 's/^#* *download\\.(connect_timeout|transfer_timeout)" *
                  " *=.*/download.\\1 = 30/; s/^#* *download\\.max_silent_tries *=.*/" *
                  "download.max_silent_tries = 2/' /etc/zypp/zypp.conf; " *
                  "zypper --non-interactive clean --all && " *
                  "zypper --non-interactive refresh --force",
        file = "opensuse-tumbleweed-amd64-ea080b0d.tar.gz",
        url = REGISTRY * "opensuse/tumbleweed/blobs/sha256:" *
              "ea080b0d43223113863b641bd9bc7c590e75d9e7e1be65b6d79f4bb41fa50001",
        token_url = pull_token("opensuse/tumbleweed"),
        sha256 = "ea080b0d43223113863b641bd9bc7c590e75d9e7e1be65b6d79f4bb41fa50001",
        arm64 = (file = "opensuse-tumbleweed-arm64-b0518d33.tar.gz",
            url = REGISTRY * "opensuse/tumbleweed/blobs/sha256:" *
                  "b0518d3388720b63d4ab1a1209b32bf6b3cddca8e2e9aa3f68951a0eaaec7eae",
            token_url = pull_token("opensuse/tumbleweed"),
            sha256 = "b0518d3388720b63d4ab1a1209b32bf6b3cddca8e2e9aa3f68951a0eaaec7eae",
        )),
    # the layer of the official debian:trixie-slim image (amd64), by its content digest
    (name = "debian", label = "Debian 13 (trixie)", manager = :apt, musl = false,
        file = "debian-trixie-slim-40748add.tar.gz",
        url = "https://registry-1.docker.io/v2/library/debian/blobs/sha256:" *
              "40748add9f4f6f944f334cbfc286590d6e93f60fb06f6ee7ffa1b894080ad861",
        token_url = "https://auth.docker.io/token?service=registry.docker.io&" *
                    "scope=repository:library/debian:pull",
        sha256 = "40748add9f4f6f944f334cbfc286590d6e93f60fb06f6ee7ffa1b894080ad861",
        arm64 = (file = "debian-trixie-slim-arm64-48fb0092.tar.gz",
            url = "https://registry-1.docker.io/v2/library/debian/blobs/sha256:" *
                  "48fb00926fe468d83ca04ee6775f36350d17e0f328dfcb03aadb5de0c52ae3f6",
            token_url = "https://auth.docker.io/token?service=registry.docker.io&" *
                        "scope=repository:library/debian:pull",
            sha256 = "48fb00926fe468d83ca04ee6775f36350d17e0f328dfcb03aadb5de0c52ae3f6",
        )),
    (name = "alpine", label = "Alpine 3.25 (musl)", manager = :apk, musl = true,
        file = "alpine-minirootfs-3.25.0-x86_64.tar.gz",
        url = "https://dl-cdn.alpinelinux.org/alpine/v3.25/releases/x86_64/" *
              "alpine-minirootfs-3.25.0-x86_64.tar.gz",
        sha256 = "2ca566adec81d9e0002c2a50366c3a139236bfc9b5763165fd02809613bab568",
        arm64 = (file = "alpine-minirootfs-3.25.0-aarch64.tar.gz",
            url = "https://dl-cdn.alpinelinux.org/alpine/v3.25/releases/aarch64/" *
                  "alpine-minirootfs-3.25.0-aarch64.tar.gz",
            sha256 = "d5b86450b26f7c28fd3a9384615e5b7054d1fb16addcabd8444478598dfb7672",
        )),
    (name = "almalinux", label = "AlmaLinux 10", manager = :dnf, musl = false,
        file = "almalinux-10-amd64-f7eb2ddf.tar.gz",
        url = REGISTRY * "library/almalinux/blobs/sha256:" *
              "f7eb2ddfe716bbe5a789e107fd8eb761cff0982c7444fc8f71ff2bd32513a061",
        token_url = pull_token("library/almalinux"),
        sha256 = "f7eb2ddfe716bbe5a789e107fd8eb761cff0982c7444fc8f71ff2bd32513a061",
        arm64 = (file = "almalinux-10-arm64-393cd084.tar.gz",
            url = REGISTRY * "library/almalinux/blobs/sha256:" *
                  "393cd084864e1edb3d8b62a1faef8c3a32a405ba52f353858c2898cdbb0f08cb",
            token_url = pull_token("library/almalinux"),
            sha256 = "393cd084864e1edb3d8b62a1faef8c3a32a405ba52f353858c2898cdbb0f08cb",
        )),
    (name = "rocky", label = "Rocky Linux 10", manager = :dnf, musl = false,
        file = "rockylinux-10-amd64-836c8673.tar.gz",
        url = REGISTRY * "rockylinux/rockylinux/blobs/sha256:" *
              "836c867348db37e345933d604005e9b19aca5a81e465a6c0ca2a48aae9e6c60d",
        token_url = pull_token("rockylinux/rockylinux"),
        sha256 = "836c867348db37e345933d604005e9b19aca5a81e465a6c0ca2a48aae9e6c60d",
        arm64 = (file = "rockylinux-10-arm64-b33a7b37.tar.gz",
            url = REGISTRY * "rockylinux/rockylinux/blobs/sha256:" *
                  "b33a7b37f1ef2b98f7c239ed2cb185855bce631525d5150c27d49d3fe25a16ce",
            token_url = pull_token("rockylinux/rockylinux"),
            sha256 = "b33a7b37f1ef2b98f7c239ed2cb185855bce631525d5150c27d49d3fe25a16ce",
        )),
    # TODO (x86-64): this entry is a best guess and has never run (the image, the first
    # layer only, and the `pacman-key` lines of `refresh`): check it on an x86-64 host.
    # Left out on arm64, where Arch publishes no image (Arch Linux ARM's is not pinned).
    (name = "arch", label = "Arch Linux", manager = :pacman, musl = false,
        refresh = "pacman-key --init && pacman-key --populate && pacman -Syu --noconfirm",
        file = "archlinux-base-amd64-52ce2dfe.tar.gz",
        url = REGISTRY * "library/archlinux/blobs/sha256:" *
              "52ce2dfe644d311786dcc644ac01f8179eb2811d2e0b7febd5a47ffe62c70c73",
        token_url = pull_token("library/archlinux"),
        sha256 = "52ce2dfe644d311786dcc644ac01f8179eb2811d2e0b7febd5a47ffe62c70c73",
        # the official project publishes no pinnable arm64 image: a community build of
        # Arch Linux ARM
        arm64 = (repo = "menci/archlinuxarm",
            manifest = "e14679c4ca6350dada5d18aaa403a3d1bd0d445810f5628f9ff863e1274338f6",
        )),
    (name = "rocky-8", label = "Rocky Linux 8 (glibc too old)", manager = :dnf,
        musl = false,
        refuses = "glibc 2.28",
        file = "rockylinux-8-amd64-940c44c1.tar.gz",
        url = REGISTRY * "rockylinux/rockylinux/blobs/sha256:" *
              "940c44c16cdfda985e35f0c612f47dd3641483ea2d338e3ed740e26bf885a4f4",
        token_url = pull_token("rockylinux/rockylinux"),
        sha256 = "940c44c16cdfda985e35f0c612f47dd3641483ea2d338e3ed740e26bf885a4f4",
        arm64 = (
            file = "rockylinux-8-arm64-584b9ab5.tar.gz",
            url = REGISTRY * "rockylinux/rockylinux/blobs/sha256:" *
                  "584b9ab5a0f2bc5acdb1c26d0d934235b56c837c18c7ad41910f8de84b793a83",
            token_url = pull_token("rockylinux/rockylinux"),
            sha256 = "584b9ab5a0f2bc5acdb1c26d0d934235b56c837c18c7ad41910f8de84b793a83",
        )),
    (name = "almalinux-9", label = "AlmaLinux 9", manager = :dnf, musl = false,
        file = "almalinux-9-amd64-ef535f2a.tar.gz",
        url = REGISTRY * "library/almalinux/blobs/sha256:" *
              "ef535f2a6c419bfc8c2a3ee1a899f3500431dc0b79f77f6aa1ef8426332bcd5f",
        token_url = pull_token("library/almalinux"),
        sha256 = "ef535f2a6c419bfc8c2a3ee1a899f3500431dc0b79f77f6aa1ef8426332bcd5f",
        arm64 = (
            file = "almalinux-9-arm64-851a544c.tar.gz",
            url = REGISTRY * "library/almalinux/blobs/sha256:" *
                  "851a544c70d2d1b2c64d507490de92ecf81fa859e1605a47c366719c7ceeaa59",
            token_url = pull_token("library/almalinux"),
            sha256 = "851a544c70d2d1b2c64d507490de92ecf81fa859e1605a47c366719c7ceeaa59",
        )),
    (name = "amazonlinux", label = "Amazon Linux 2023", manager = :dnf, musl = false,
        file = "amazonlinux-2023-amd64-40685299.tar.gz",
        url = REGISTRY * "library/amazonlinux/blobs/sha256:" *
              "4068529981df3ea9826c7e385c8246b6636bb132fd718e4981c48b3280ccd6ea",
        token_url = pull_token("library/amazonlinux"),
        sha256 = "4068529981df3ea9826c7e385c8246b6636bb132fd718e4981c48b3280ccd6ea",
        arm64 = (
            file = "amazonlinux-2023-arm64-822ea94a.tar.gz",
            url = REGISTRY * "library/amazonlinux/blobs/sha256:" *
                  "822ea94a1a4f8a1a48caf91a2da6d87f7457d193a4f56545151ba62156b81bf0",
            token_url = pull_token("library/amazonlinux"),
            sha256 = "822ea94a1a4f8a1a48caf91a2da6d87f7457d193a4f56545151ba62156b81bf0",
        )),
    (name = "ubuntu-22.04", label = "Ubuntu 22.04", manager = :apt, musl = false,
        file = "ubuntu-22.04-amd64-ba082564.tar.gz",
        url = REGISTRY * "library/ubuntu/blobs/sha256:" *
              "ba082564e6605eeb2e1abc91a762985d2e8afea393433de08e798c1eee36d028",
        token_url = pull_token("library/ubuntu"),
        sha256 = "ba082564e6605eeb2e1abc91a762985d2e8afea393433de08e798c1eee36d028",
        arm64 = (
            file = "ubuntu-22.04-arm64-f74d428f.tar.gz",
            url = REGISTRY * "library/ubuntu/blobs/sha256:" *
                  "f74d428f3a50d80794f319eb7946ab24cf864bf8f7b5ce874517630417932f0c",
            token_url = pull_token("library/ubuntu"),
            sha256 = "f74d428f3a50d80794f319eb7946ab24cf864bf8f7b5ce874517630417932f0c",
        )),
    (name = "debian-12", label = "Debian 12 (bookworm)", manager = :apt, musl = false,
        file = "debian-bookworm-amd64-b1dd3d11.tar.gz",
        url = REGISTRY * "library/debian/blobs/sha256:" *
              "b1dd3d113aab1041fd80cc61d9db7ffbc058f756bf46fc149a0d9aa8b85935f4",
        token_url = pull_token("library/debian"),
        sha256 = "b1dd3d113aab1041fd80cc61d9db7ffbc058f756bf46fc149a0d9aa8b85935f4",
        arm64 = (
            file = "debian-bookworm-arm64-7f1aa0b5.tar.gz",
            url = REGISTRY * "library/debian/blobs/sha256:" *
                  "7f1aa0b5c351d0542b2066749ed47608e5873bcdd1fd14f4df6f0a05cac02f8e",
            token_url = pull_token("library/debian"),
            sha256 = "7f1aa0b5c351d0542b2066749ed47608e5873bcdd1fd14f4df6f0a05cac02f8e",
        )),
    (name = "ubi-minimal", label = "Red Hat UBI 9 minimal", manager = :unknown,
        musl = false, provide = "microdnf install -y fuse3 libatomic tar gzip",
        file = "ubi9-minimal-amd64-37e6ece7.tar.gz",
        url = UBI_BLOBS *
              "37e6ece709553a41a568adc6b7d6d403df708d1face1f93b2dc00120a1047c16",
        sha256 = "37e6ece709553a41a568adc6b7d6d403df708d1face1f93b2dc00120a1047c16",
        arm64 = (
            file = "ubi9-minimal-arm64-fe6ecc6a.tar.gz",
            url = UBI_BLOBS *
                  "fe6ecc6aec5b275a2ab37dee9b2f1dc169506894a6dfd8862c2cebe9eb6f1670",
            sha256 = "fe6ecc6aec5b275a2ab37dee9b2f1dc169506894a6dfd8862c2cebe9eb6f1670",
        )),
    (name = "nixos", label = "Nix layout (no standard loader)", manager = :nix,
        musl = false, refuses = "no standard loader", repo = "nixos/nix",
        manifest = "9b6a776642088021e9251e7cdb47988747008178ca2f7398cb3e1b365bde3372",
        arm64 = (
            manifest = "2fbc8facbd9ecd5ec31c307246c2b571f47c67be7e4ae234055f0b471ab5ac6a",
        )),
    (name = "gentoo", label = "Gentoo (stage3)", manager = :emerge, musl = false,
        refresh = "emerge-webrsync -q",
        file = "gentoo-stage3-amd64-6cbf0b4d.tar.gz",
        url = REGISTRY * "gentoo/stage3/blobs/sha256:" *
              "6cbf0b4d1bd6c075531d65e60dba5c32f4fdd09cd9fdabdbf9b6f687ddf814e7",
        token_url = pull_token("gentoo/stage3"),
        sha256 = "6cbf0b4d1bd6c075531d65e60dba5c32f4fdd09cd9fdabdbf9b6f687ddf814e7",
        arm64 = (file = "gentoo-stage3-arm64-5fa34fb3.tar.gz",
            url = REGISTRY * "gentoo/stage3/blobs/sha256:" *
                  "5fa34fb329d67e0762f0f61f238e6df3f4f2d8f83ae10dd811aba477ee4e3540",
            token_url = pull_token("gentoo/stage3"),
            sha256 = "5fa34fb329d67e0762f0f61f238e6df3f4f2d8f83ae10dd811aba477ee4e3540",
        )),
    (name = "void", label = "Void Linux (glibc)", manager = :xbps, musl = false,
        refresh = "xbps-install -Syu xbps",
        file = "void-x86_64-ROOTFS-20250202.tar.xz",
        url = VOID_LIVE * "void-x86_64-ROOTFS-20250202.tar.xz",
        sha256 = "3f48e6673ac5907a897d913c97eb96edbfb230162731b4016562c51b3b8f1876",
        arm64 = (file = "void-aarch64-ROOTFS-20250202.tar.xz",
            url = VOID_LIVE * "void-aarch64-ROOTFS-20250202.tar.xz",
            sha256 = "01a30f17ae06d4d5b322cd579ca971bc479e02cc284ec1e5a4255bea6bac3ce6",
        )),
    (name = "void-musl", label = "Void Linux (musl)", manager = :xbps, musl = true,
        file = "void-x86_64-musl-ROOTFS-20250202.tar.xz",
        url = VOID_LIVE * "void-x86_64-musl-ROOTFS-20250202.tar.xz",
        sha256 = "27b2945ea7e2ca2a6ab123ce6f284b255adea2182820da25483d700ffe16e7c2",
        arm64 = (file = "void-aarch64-musl-ROOTFS-20250202.tar.xz",
            url = VOID_LIVE * "void-aarch64-musl-ROOTFS-20250202.tar.xz",
            sha256 = "8f66e05401a953d151b3e82d132437840e0b24a51edff27f13202c9010dfa27d",
        )),
    # a community image (github.com/aclemons/docker-slackware), not Slackware's own. BAYSOL
    # knows no Slackware package manager (`:unknown`): the .run can only name the tools,
    # and `provide` is how a Slackware user installs them.
    (name = "slackware", label = "Slackware current", manager = :unknown, musl = false,
        refresh = "slackpkg -batch=on -default_answer=y update",
        provide = "slackpkg -batch=on -default_answer=y install fuse3",
        file = "slackware-current-amd64-f2f164d1.tar.gz",
        url = REGISTRY * "aclemons/slackware/blobs/sha256:" *
              "f2f164d1b5a16e435df53f4f9c9b9e4d5e23a534f6ce3631b81512daa81d216f",
        token_url = pull_token("aclemons/slackware"),
        sha256 = "f2f164d1b5a16e435df53f4f9c9b9e4d5e23a534f6ce3631b81512daa81d216f",
        arm64 = (file = "slackware-current-arm64-1e7ea05a.tar.gz",
            url = REGISTRY * "aclemons/slackware/blobs/sha256:" *
                  "1e7ea05a91fd70c391efe864aa9143f6ac083b9d0a9d5567f065c23e4a357372",
            token_url = pull_token("aclemons/slackware"),
            sha256 = "1e7ea05a91fd70c391efe864aa9143f6ac083b9d0a9d5567f065c23e4a357372",
        )),
]

"The targets a run plans when none is named: every one the processor has an image for."
const DEFAULT_TARGETS = ["ubuntu", "fedora", "debian", "almalinux", "rocky",
    "opensuse-tumbleweed", "arch", "gentoo", "slackware", "void", "void-musl",
    "alpine", "rocky-8", "almalinux-9", "amazonlinux", "ubuntu-22.04", "debian-12",
    "ubi-minimal", "nixos"]
