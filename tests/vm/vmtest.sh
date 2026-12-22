#!/bin/bash
# vmtest.sh NAME IMAGE TEST – boot a throwaway overlay of the cloud image IMAGE with a cloud-init seed that installs
# the current working tree of this repository (uncommitted changes too) and runs TEST (test-wg.sh, test-ovpn.sh,
# test-link.sh, …); what it prints goes to $NSLANES_VM_DIR/NAME.log. The overlay and seed live in $TMPDIR.
# Exit status: 0 every check passed, 1 some failed, 2 the test did not finish.
# VMTEST_QEMU_EXTRA: more qemu options, e.g. further network cards (run.sh link adds them); @NAME@ in it becomes
# NAME (files per VM).
set -euo pipefail
(( $# == 3 )) || { echo "usage: vmtest.sh NAME IMAGE TEST" >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd); repo=$(cd "$here/../.." && pwd)
out=${NSLANES_VM_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/nslanes-vm}
name=$1 img=$(realpath "$2") t=$here/$3 w=${TMPDIR:-/tmp}/nslanes-vmtest/$1
[[ -r $t ]] || { echo "vmtest.sh: no test $t" >&2; exit 2; }
mkdir -p "$out"; rm -rf "$w"; mkdir -p "$w/seed"
extra=${VMTEST_QEMU_EXTRA:-}; extra=${extra//@NAME@/$name}
# the working tree with uncommitted changes; one VM at a time: git stash create takes the index lock
ref=$(flock "$out/.git.lock" git -C "$repo" stash create); ref=${ref:-HEAD}
git -C "$repo" archive --format=tar --prefix=./ "$ref" >"$w/nslanes.tar"
# new files git does not know yet (stash create leaves them out)
mapfile -t new < <(git -C "$repo" ls-files --others --exclude-standard)
(( ${#new[@]} == 0 )) || tar -rf "$w/nslanes.tar" -C "$repo" --transform='s,^,./,' -- "${new[@]}"
{
  echo '#cloud-config'
  echo 'write_files:'
  for f in "$w/nslanes.tar:/root/nslanes.tar" "$t:/root/test.sh"; do
    echo "  - path: ${f#*:}"; echo "    permissions: '0755'"; echo "    encoding: b64"
    echo "    content: $(base64 -w0 "${f%%:*}")"
  done
  echo 'runcmd:'
  # as a service: in the context a system gives its services, not in cloud-init's (SELinux)
  echo '  - [systemd-run, --quiet, --wait, --collect, --unit=nslanes-vmtest, bash, /root/test.sh]'
  echo '  - [poweroff]'
} >"$w/seed/user-data"
printf 'instance-id: %s\nlocal-hostname: %s\n' "$name" "$name" >"$w/seed/meta-data"
xorriso -as mkisofs -quiet -o "$w/seed.iso" -V cidata -J -r "$w/seed" 2>/dev/null
qemu-img create -q -f qcow2 -F qcow2 -b "$img" "$w/disk.qcow2" 6G 2>/dev/null ||
    qemu-img create -q -f qcow2 -F raw -b "$img" "$w/disk.qcow2" 6G
# the test writes to the second serial port; the first one is the console
# shellcheck disable=SC2086    # extra: several options
timeout 900 qemu-system-x86_64 -enable-kvm -cpu host -m 2048 -smp 2 -nographic -no-reboot \
  -drive file="$w/disk.qcow2",if=virtio -drive file="$w/seed.iso",media=cdrom,readonly=on \
  -nic user,model=virtio-net-pci $extra -monitor none -serial file:"$w/console.log" -serial file:"$w/test.log" \
  -display none >/dev/null 2>&1 || echo "$name: qemu rc=$?"
tr -d '\r' <"$w/test.log" >"$out/$name.log"
result=$(sed -n 's/^=== NSLANES-TEST RESULT //p' "$out/$name.log")
if [[ -n $result ]]; then
    rm -rf "$w"
    echo "$name: $result – $out/$name.log"
    grep -E '^(FAIL|WARN) ' "$out/$name.log" | sed "s/^/$name:   /" || true
    [[ $result == *' fail=0 '* ]] || exit 1
else
    echo "$name: did not finish – $out/$name.log, the VM's console in $w/console.log"
    exit 2
fi
