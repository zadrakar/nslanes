#!/bin/bash
# images.sh [NAME…] – download the cloud images of the systems under test (default: all) into $NSLANES_VM_IMAGES
# (default ~/.cache/nslanes-vm/images) and check them against the checksums their distributions publish next to
# them. An image that is there and matches stays. Prints the paths of the images.
# images.sh --list: the names.
set -euo pipefail
dir=${NSLANES_VM_IMAGES:-${XDG_CACHE_HOME:-$HOME/.cache}/nslanes-vm/images}
# FILE  directory  image  checksum file (the last two: patterns when the name has a version)
table() {
    cat <<'END'
debian-13.qcow2 https://cloud.debian.org/images/cloud/trixie/latest/ debian-13-genericcloud-amd64.qcow2 SHA512SUMS
ubuntu-24.04.img https://cloud-images.ubuntu.com/noble/current/ noble-server-cloudimg-amd64.img SHA256SUMS
ubuntu-22.04.img https://cloud-images.ubuntu.com/jammy/current/ jammy-server-cloudimg-amd64.img SHA256SUMS
arch.qcow2 https://geo.mirror.pkgbuild.com/images/latest/ Arch-Linux-x86_64-cloudimg.qcow2 Arch-Linux-x86_64-cloudimg.qcow2.SHA256
fedora-45.qcow2 https://dl.fedoraproject.org/pub/fedora/linux/releases/45/Cloud/x86_64/images/ Fedora-Cloud-Base-Generic-45-[0-9.]*x86_64.qcow2 Fedora-Cloud-45-[0-9.]*-x86_64-CHECKSUM
tumbleweed.qcow2 https://download.opensuse.org/tumbleweed/appliances/ openSUSE-Tumbleweed-Minimal-VM.x86_64-Cloud.qcow2 openSUSE-Tumbleweed-Minimal-VM.x86_64-Cloud.qcow2.sha256
END
}
if [[ ${1:-} == --list ]]; then
    table | while read -r file _; do echo "${file%.*}"; done
    exit 0
fi
fetch() { curl -fsSL --retry 3 --connect-timeout 20 "$@"; }
# the last name in a directory listing that matches PATTERN
listed() { fetch "$1" | grep -oE "\"$2\"" | tr -d '"' | sort -V | tail -n 1; }
mkdir -p "$dir"
found=0 rc=0
while read -r file url image sums; do
    name=${file%.*}
    (( $# == 0 )) || [[ " $* " == *" $name "* ]] || continue
    found=$(( found + 1 ))
    [[ $image != *'['* ]] || image=$(listed "$url" "$image") || image=
    [[ $sums != *'['* ]] || sums=$(listed "$url" "$sums") || sums=
    [[ -n $image && -n $sums ]] || { echo "images.sh: $name: not found in $url" >&2; rc=1; continue; }
    text=$(fetch "$url$sums") || { echo "images.sh: $name: no $url$sums" >&2; rc=1; continue; }
    # "SUM  NAME", "SUM *NAME" or "SHA256 (NAME) = SUM"; the checksum file of one image may name it differently
    # (openSUSE: with its snapshot)
    line=$(grep -F -- "$image" <<<"$text" | grep -v '^#' | head -n 1) || true
    [[ -n $line || $sums != "$image".* ]] || line=$text
    sum=$(grep -oE '\b([0-9a-f]{128}|[0-9a-f]{64})\b' <<<"$line" | head -n 1) || true
    [[ -n $sum ]] || { echo "images.sh: $name: no checksum in $url$sums" >&2; rc=1; continue; }
    if (( ${#sum} == 128 )); then tool=sha512sum; else tool=sha256sum; fi
    if [[ ! -f $dir/$file ]] || ! echo "$sum  $dir/$file" | "$tool" -c --status; then
        echo "images.sh: downloading $name" >&2
        # an unfinished .part is overwritten by the next try
        if fetch -o "$dir/$file.part" "$url$image" && echo "$sum  $dir/$file.part" | "$tool" -c --status; then
            mv -f "$dir/$file.part" "$dir/$file"
        else
            echo "images.sh: $name: the download failed or does not match its checksum" >&2
            rc=1
            continue
        fi
    fi
    echo "$dir/$file"
done < <(table)
(( found )) || { echo "images.sh: unknown system (images.sh --list)" >&2; exit 2; }
exit "$rc"
