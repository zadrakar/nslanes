#!/bin/bash
# run.sh TEST IMAGE… – run one test (wg, ovpn, link) in a VM per image, $NSLANES_VM_JOBS at the same time
# (default 3; 2 GiB of memory each).
# Example: tests/vm/run.sh link ~/vm/debian-13.qcow2 ~/vm/ubuntu-24.04.img ~/vm/arch.qcow2
set -euo pipefail
(( $# >= 2 )) || { echo "usage: run.sh wg|ovpn|link IMAGE…" >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)
out=${NSLANES_VM_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/nslanes-vm}
test=$1; shift
[[ -r $here/test-$test.sh ]] || { echo "run.sh: no test $test (wg, ovpn, link)" >&2; exit 2; }
if [[ $test == link ]]; then
    # a second card in the same subnet as the main one, with DHCP and a "device on the desk" at 10.0.2.100:80
    # that only this card reaches (its traffic is recorded), and a third one with nothing on it
    export VMTEST_QEMU_EXTRA="-netdev user,id=n2,net=10.0.2.0/24,guestfwd=tcp:10.0.2.100:80-cmd:$here/bench-http.sh
 -device virtio-net-pci,netdev=n2,mac=52:54:00:12:34:57
 -object filter-dump,id=d2,netdev=n2,file=$out/@NAME@-port.pcap
 -netdev hubport,id=n3,hubid=7 -device virtio-net-pci,netdev=n3,mac=52:54:00:12:34:58"
fi
names=() max=${NSLANES_VM_JOBS:-3}
for img in "$@"; do
    n=$test-$(basename "${img%.*}"); n=${n//[^A-Za-z0-9.-]/-}
    names+=("$n")
    while (( $(jobs -rp | wc -l) >= max )); do wait -n; done
    "$here/vmtest.sh" "$n" "$img" "test-$test.sh" &
done
wait
if [[ $test == link ]]; then
    # what nslanes' dhcpcd sent on the port: from the first tunnel there (bench, 10.0.2.50) to the one before the
    # main network shares the port (mark, 10.0.2.49)
    for n in "${names[@]}"; do
        echo "$n: $("$here/dhcp-check.py" "$out/$n-port.pcap" 10.0.2.50 10.0.2.49 "$n")"
    done
fi
