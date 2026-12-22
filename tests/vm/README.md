# VM tests

Each test boots a throwaway copy of a distribution's cloud image, installs the current working tree of this
repository there (`make install`, uncommitted changes included) and runs a script as root that exercises nslanes
from a test user's point of view. The VM has no access to the host beyond qemu's user networking. Nothing is
decided automatically: the log shows every command with its output and exit status – read it, or compare it with
the log of the previous release.

| Test | What it covers | Systems |
|---|---|---|
| `wg` | a local WireGuard server in the VM; tunnel, DNS, `-4`/`-6`, proxy (pause, a program holding its port), stop while a program runs, a foreign namespace or interface of the same name, leftovers, umask, the Makefile's check of the install path | Debian, Ubuntu |
| `ovpn` | a local OpenVPN server (user name and password); pushed addresses, routes and DNS, directives that must be left out (`up`, `setenv`, `management`, a line split at 255 bytes), proxy, reconnect (SIGUSR1) with a watcher for gaps, openvpn killed, wrong password, unit-only subcommands | Debian, Ubuntu |
| `link` | network ports with two more network cards: a "device on the desk" in the main network's subnet, DHCP (`dhcpcd`), a network without DHCP, refusals (main port, virtual device, VLAN on the port, a port networkd manages, a namespace called `1`), stop while a program runs, dhcpcd killed, the script's guard and `bash -p`, and what dhcpcd sends on the port (recorded by qemu) | Debian, Ubuntu, Arch |

Every test ends with whether the main network's routes and `resolv.conf` stayed as they were.

## Requirements

`qemu-system-x86_64` with KVM, `qemu-img`, `xorriso`, `git`, `flock`; 2 GiB of memory per VM. Cloud images
(with cloud-init):

- Debian 13: <https://cloud.debian.org/images/cloud/trixie/latest/debian-13-genericcloud-amd64.qcow2>
- Ubuntu 24.04: <https://cloud-images.ubuntu.com/noble/current/noble-server-cloudimg-amd64.img>
- Arch Linux: <https://geo.mirror.pkgbuild.com/images/latest/Arch-Linux-x86_64-cloudimg.qcow2>

The images stay unchanged (each run uses an overlay in `$TMPDIR`). The VMs download packages from the
distributions' mirrors.

## Running

```bash
tests/vm/run.sh wg   ~/vm/debian-13.qcow2 ~/vm/ubuntu-24.04.img
tests/vm/run.sh ovpn ~/vm/debian-13.qcow2 ~/vm/ubuntu-24.04.img
tests/vm/run.sh link ~/vm/debian-13.qcow2 ~/vm/ubuntu-24.04.img ~/vm/arch.qcow2
```

The VMs of one call run at the same time; a run takes 2–5 minutes. Logs go to `$NSLANES_VM_DIR` (default
`~/.cache/nslanes-vm`), named after the test and the image: `link-debian-13.log`; for `link` also the recorded
traffic of the port (`link-debian-13-port.pcap`). One VM alone: `tests/vm/vmtest.sh NAME IMAGE test-wg.sh`.

On Ubuntu 24.04, `-4`/`-6` are refused (util-linux 2.39) – the log shows the refusal instead of the result.
