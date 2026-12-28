# VM tests

Each test boots a throwaway copy of a distribution's cloud image, installs the current working tree of this
repository there (`make install`, uncommitted changes included) and runs a script as a root service that exercises
nslanes as a test user who logs in over ssh – with the context SELinux gives a user's login. The VM has no access
to the host beyond qemu's user networking. The log shows every command with its output and exit status; the main
outcome of each feature is checked (`PASS`, `FAIL`, or `WARN` for what depends on the internet), and `run.sh` ends with
0 (all passed), 1 (a check failed) or 2 (a test did not finish).

| Test | What it covers | Systems |
|---|---|---|
| `wg` | a local WireGuard server in the VM; tunnel, DNS, `-4`/`-6`, on demand (down about 10 s after the last program), `--start`, `--stop`, `--permanent`, many commands and starts in a row, a tunnel whose configuration is removed while it runs, proxy (pause, a program holding its port under a forged process name), stop while a program runs, a port somebody has only bound, a taken `ListenPort`, another member of the group (subcommands and tunnel names that are refused, the state is not writable, a stop of a tunnel in use, messages nobody reads must not hold up others), exclusive groups, a mistyped key that must not reach the journal, files in `/etc` replaced while programs run, nscd, an error in the settings, a new version installed over running scripts, a foreign namespace or interface of the same name, leftovers, umask, the Makefile's check of the install path; what providers' and wg-quick's configurations carry: `PresharedKey`, `MTU`, `Endpoint` by name, `PostUp`/`PreDown`/`Table`/`SaveConfig` (left out, never run); the message without systemd as the init system | all |
| `ovpn` | a local OpenVPN server (user name and password); pushed addresses, routes and DNS, directives that must be left out (`up`, `setenv`, `management`, a line split at 255 bytes, a pushed `verb` or `bind-dev`), proxy, reconnect (SIGUSR1) with a watcher for gaps, a flood of foreign packets, openvpn killed (its proxy too), a server that asks a question, a key with a passphrase, wrong password (the reason is kept), a server that does not answer (other tunnels start meanwhile, an interrupted start is taken back, a permanent tunnel is up and *connecting*), unit-only subcommands; a second server over TCP with client certificates only and `tls-auth`, two `remote` lines (the first refuses, the second by name) | all |
| `link` | network ports with two more network cards: a "device on the desk" in the main network's subnet, DHCP (`dhcpcd`; on demand it goes down once nothing runs in it), a network without DHCP (the start fails, a permanent tunnel is up with *no lease*), refusals (main port, virtual device, VLAN on the port, a port networkd or NetworkManager manages), a namespace called `1`, a port shared with the main network (`SHARE=yes`, `nslanes-helper port share|keep`: NetworkManager or networkd uses it while no tunnel has it), stop while a program runs, dhcpcd killed, the script's guard and `bash -p`, and what dhcpcd sends on the port (recorded by qemu, checked by `dhcp-check.py`) | all |
| `health` | the state of running tunnels: WireGuard (idle, wrong key, dead server, two peers, `PersistentKeepalive`, no network), the endpoint's name resolved again, or for the first time after a permanent tunnel has started without it, OpenVPN (server gone and back, `verb 0`, `mute`, `keepalive`), the watcher ended or killed, who can read the files; about 11 minutes | all |
| `menu` | the menu in tmux: keys (an arrow in two pieces, F5), the list and a tunnel's screen, every action (Firefox is a stand-in; *Share port* with a password for sudo), questions, a start cancelled with Ctrl+C, the configuration of the open tunnel removed, the terminal closed while a tunnel starts, why a tunnel failed, colours, narrower windows, the terminal afterwards | all |
| `ibus` | typing in a tunnel: a GTK window on a hidden display (Xvfb) with ibus outside the tunnel gets real key presses – also from a terminal with another `XDG_CACHE_HOME` (AppImage). Where ibus listens on an abstract socket (Ubuntu 22.04), also that no key arrives without `IBUS_USE_PORTAL`, which nslanes sets; elsewhere that it is left alone | all |

`ovpn` and `link` also check that the main network's routes and `resolv.conf` stay as they were. Every test ends with
the units that failed and with what SELinux or AppArmor denied. `lib.sh` installs the packages on each distribution (Debian's names, translated) and
builds `microsocks` from its release where the distribution has none (Fedora, openSUSE). Two things the cloud
images do differently from an installed system are set right first: the label of `/sys` underneath the mounted
sysfs (SELinux; the log shows the one found), and the test's own OpenVPN servers run unconfined – the policy
under test is the one of the client nslanes starts.

## Requirements

`qemu-system-x86_64` with KVM, `qemu-img`, `xorriso`, `git`, `flock`, `python3`, `curl`; 2 GiB of memory per VM.
`images.sh` downloads the cloud images of Debian 13, Ubuntu 24.04 and 22.04 (the oldest versions: systemd 249, util-linux
2.37, OpenVPN 2.5), Arch Linux, Fedora 45 and openSUSE Tumbleweed (both with SELinux) into `$NSLANES_VM_IMAGES` (default
`~/.cache/nslanes-vm/images`), checks them against the distributions' checksums and prints their paths.

The images stay unchanged (each run uses an overlay in `$TMPDIR`). The VMs download packages from the
distributions' mirrors.

## Running

```bash
mapfile -t images < <(tests/vm/images.sh)
for t in wg ovpn link health menu ibus; do tests/vm/run.sh $t "${images[@]}"; done
```

Three VMs run at the same time (`NSLANES_VM_JOBS`); a VM takes 2–6 minutes (`health` 11). Logs go to `$NSLANES_VM_DIR` (default
`~/.cache/nslanes-vm`), named after the test and the image: `link-debian-13.log`; for `link` also the recorded
traffic of the port (`link-debian-13-port.pcap`). One VM alone: `tests/vm/vmtest.sh NAME IMAGE test-wg.sh`.

In CI `.github/workflows/vm.yml` runs them on Debian and Fedora after a push to `main` or a pull request that changes the
sources (`ibus` on Ubuntu 22.04 too), on all six systems every week and by hand.

On Ubuntu, `-4`/`-6` are refused (util-linux 2.39 and older) – the log shows the refusal instead of the result.
Three VMs at a time need about 8 GB of memory (2 GiB each, their overlays in `$TMPDIR`); the six images take
3 GB.
