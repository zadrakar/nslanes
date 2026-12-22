# VM tests

Each test boots a throwaway copy of a distribution's cloud image, installs the current working tree of this
repository there (`make install`, uncommitted changes included) and runs a script as a root service that exercises
nslanes as a test user who logs in over ssh – with the context SELinux gives a user's login. The VM has no access
to the host beyond qemu's user networking. Nothing is decided automatically: the log shows every command with its
output and exit status – read it, or compare it with the log of the previous release.

| Test | What it covers | Systems |
|---|---|---|
| `wg` | a local WireGuard server in the VM; tunnel, DNS, `-4`/`-6`, proxy (pause, a program holding its port), stop while a program runs, a foreign namespace or interface of the same name, leftovers, umask, the Makefile's check of the install path; what providers' and wg-quick's configurations carry: `PresharedKey`, `MTU`, `Endpoint` by name, `PostUp`/`PreDown`/`Table`/`SaveConfig` (left out, never run); the message without systemd as the init system | all |
| `ovpn` | a local OpenVPN server (user name and password); pushed addresses, routes and DNS, directives that must be left out (`up`, `setenv`, `management`, a line split at 255 bytes), proxy, reconnect (SIGUSR1) with a watcher for gaps, openvpn killed, wrong password, unit-only subcommands; a second server over TCP with client certificates only and `tls-auth`, two `remote` lines (the first refuses, the second by name) | all |
| `link` | network ports with two more network cards: a "device on the desk" in the main network's subnet, DHCP (`dhcpcd`; on demand it goes down once nothing runs in it), a network without DHCP, refusals (main port, virtual device, VLAN on the port, a port networkd manages, a namespace called `1`, a port networkd or NetworkManager manages), a port shared with the main network (`SHARE=yes`, `nslanes-helper port share|keep`: NetworkManager or networkd uses it while no tunnel has it), stop while a program runs, dhcpcd killed, the script's guard and `bash -p`, and what dhcpcd sends on the port (recorded by qemu, checked by `dhcp-check.py`) | all |

Every test ends with whether the main network's routes and `resolv.conf` stayed as they were, and with what
SELinux or AppArmor denied. `lib.sh` installs the packages on each distribution (Debian's names, translated) and
builds `microsocks` from its release where the distribution has none (Fedora, openSUSE). Two things the cloud
images do differently from an installed system are set right first: the label of `/sys` underneath the mounted
sysfs (SELinux; the log shows the one found), and the test's own OpenVPN servers run unconfined – the policy
under test is the one of the client nslanes starts.

## Requirements

`qemu-system-x86_64` with KVM, `qemu-img`, `xorriso`, `git`, `flock`, `python3`; 2 GiB of memory per VM. Cloud images
(with cloud-init):

- Debian 13: <https://cloud.debian.org/images/cloud/trixie/latest/debian-13-genericcloud-amd64.qcow2>
- Ubuntu 24.04: <https://cloud-images.ubuntu.com/noble/current/noble-server-cloudimg-amd64.img>
- Arch Linux: <https://geo.mirror.pkgbuild.com/images/latest/Arch-Linux-x86_64-cloudimg.qcow2>
- Fedora 45 (SELinux): <https://dl.fedoraproject.org/pub/fedora/linux/releases/45/Cloud/x86_64/images/>
  (`Fedora-Cloud-Base-Generic-45-….qcow2`)
- openSUSE Tumbleweed (SELinux):
  <https://download.opensuse.org/tumbleweed/appliances/openSUSE-Tumbleweed-Minimal-VM.x86_64-Cloud.qcow2>
- Ubuntu 22.04 (the oldest versions: systemd 249, util-linux 2.37, OpenVPN 2.5):
  <https://cloud-images.ubuntu.com/jammy/current/jammy-server-cloudimg-amd64.img>

The images stay unchanged (each run uses an overlay in `$TMPDIR`). The VMs download packages from the
distributions' mirrors.

## Running

```bash
for t in wg ovpn link; do tests/vm/run.sh $t ~/vm/*.qcow2 ~/vm/*.img; done
```

Three VMs run at the same time (`NSLANES_VM_JOBS`); a VM takes 2–5 minutes. Logs go to `$NSLANES_VM_DIR` (default
`~/.cache/nslanes-vm`), named after the test and the image: `link-debian-13.log`; for `link` also the recorded
traffic of the port (`link-debian-13-port.pcap`). One VM alone: `tests/vm/vmtest.sh NAME IMAGE test-wg.sh`.

On Ubuntu, `-4`/`-6` are refused (util-linux 2.39 and older) – the log shows the refusal instead of the result.
Three VMs at a time need about 8 GB of memory (2 GiB each, their overlays in `$TMPDIR`); the six images take
3 GB.
