# nslanes – per-program VPN tunnels in Linux network namespaces

nslanes runs chosen programs through VPN tunnels while the rest of the machine keeps its normal network. Every
tunnel lives in its own network namespace, several can run at once, and each program picks its lane:

```bash
nslanes warp firefox                  # a separate Firefox profile through Cloudflare WARP
nslanes proton-nl                     # a shell; whatever you start from it goes through the tunnel
nslanes -4 warp curl https://…        # this program uses only IPv4 (-6: only IPv6)
nslanes --proxy warp on               # a SOCKS5 proxy into warp on 127.0.0.1, for programs that stay outside
nslanes lab firefox                   # only the device on the desk's cable (a network port, see below)
nslanes                               # live overview of the tunnels; Enter on one offers its actions
```

Tunnels are WireGuard (wg-quick configuration files) or OpenVPN (`.ovpn` files), as providers export them – or a
network port of the machine: programs in it then reach only what is on that cable, which the rest of the system
does not see.

## Why it exists

The author wanted a second Firefox and single programs (a download manager) to go through free VPNs
(Cloudflare WARP, Proton) – each through a different one, some at the same time – while the rest of the machine
keeps its normal network, Tailscale and a home WireGuard hub untouched. Existing tools either change the main
network (veth pairs, NAT, firewall rules: vopono, VPN containers) or only create the namespace and leave
everything else to the user (dadevel/wg-netns, namespaced-openvpn).

## What makes it different

- **The main network is not touched:** no veth, NAT, `ip_forward`, iptables/nftables rules or policy routing
  there – it coexists with Tailscale, other WireGuard tunnels and Docker.
- **Kill switch by construction:** the namespace contains only `lo` and the tunnel device; the encrypted
  socket stays outside. A tunnel that goes down leaves its programs without any network.
- **Several tunnels at once,** chosen per program. Tunnels **on demand** (up with the first program, down after
  the last one, also waiting for processes that linger) or **permanent**.
- **A SOCKS5 proxy per tunnel** on localhost for programs that must stay in the main network or use several
  tunnels at once. It brings an on-demand tunnel up at the first connection (socket activation) and lets it
  go down when idle.
- **IPv4-only or IPv6-only per program** (`-4`, `-6`) without changing the tunnel – for sites that misbehave
  over one family.
- **Exclusive groups** for providers that allow one connection per account (free Proton).
- **Firefox integration:** its own profile in the tunnel, guarded against running in two places (otherwise a
  new window could open in an instance outside the tunnel).
- **A live terminal menu** with the state of every tunnel, its programs and proxy.
- **WireGuard and OpenVPN** behave the same: same commands, kill switch, proxy, `-4`/`-6`. OpenVPN
  configurations are reduced to an allowlist of directives first, so a downloaded file cannot run commands
  as root or change the main network's DNS.
- **Network ports too:** a port of the machine works as a tunnel – one program in the network on that cable
  (a device on the desk with the same address as one in production, a colleague's network), the rest of the
  system where it was.
- **Small and auditable:** bash, iproute2, util-linux and systemd; configurations exactly as providers export
  them (wgcf, Proton's WireGuard and OpenVPN downloads).

## Quick start

```bash
git clone https://github.com/zadrakar/nslanes && cd nslanes
sudo make install                                   # to /usr/local (an AUR package is planned)
sudo usermod -aG nslanes "$USER"                    # then log in again (a reboot is simplest)
sudo install -m 600 ~/Downloads/NL-FREE-1.conf /etc/nslanes/tunnels/proton-nl.conf
nslanes proton-nl curl https://ipinfo.io
```

### Requirements

- Linux with systemd as the init system (tested with 249–262) and the unified cgroup hierarchy (cgroup v2, the
  default since systemd 247), bash ≥ 5, iproute2, util-linux, sudo.
- WireGuard tunnels: `wireguard-tools` (`wg`, `wg-quick strip`) and the WireGuard kernel module (in Linux
  since 5.6).
- OpenVPN tunnels: `openvpn` ≥ 2.6.
- Network ports with DHCP: `dhcpcd` (Debian and Ubuntu: `dhcpcd-base`).
- For the proxy: `microsocks`, `nftables`, `systemd-socket-proxyd` (part of systemd; Debian and Ubuntu ship
  it in the package `systemd`).
- Optional: `libnotify` (errors as notifications when started from a launcher), Firefox, zsh or
  bash-completion for completion.
- `-4`/`-6` are optional and need more (see below); nslanes checks them on each machine.
- Building: `make`, `git` (for the version; or `make VERSION=x.y.z`).

Tested daily on Arch Linux, and in VMs ([tests/vm](tests/vm/README.md)) on Arch, Debian 13, Fedora 45, openSUSE
Tumbleweed, Ubuntu 24.04 and Ubuntu 22.04 – with SELinux enforcing on Fedora and openSUSE and AppArmor on Debian
and Ubuntu, nothing denied. On Ubuntu `-4`/`-6` are refused: util-linux 2.39 and older have no
`setpriv --seccomp-filter`, which came with 2.40. OpenVPN 2.5 to 2.7 (2.5 knows no `dns` directive: DNS from
`dhcp-option` only); network ports with dhcpcd 7.1 to 10.5. Firefox from a snap (Ubuntu's default) or Flatpak is
not tested.

### Tunnels

A tunnel is a file in `/etc/nslanes/tunnels/` (root, mode 600): `NAME.conf` for WireGuard, `NAME.ovpn` for
OpenVPN or `NAME.link` for a network port – one of them per name. A name has at most 12 characters: lowercase letters, digits and dashes.

- **WireGuard** (`NAME.conf`, wg-quick format): `Address`, `DNS` and `MTU` are used; `PreUp`, `PostUp`,
  `Table` and similar wg-quick extensions are ignored.
- **OpenVPN** (`NAME.ovpn`, a client configuration): the user name and password, when the provider needs them,
  go into `NAME.auth` (two lines). Certificates and keys must be inline (`<ca>…</ca>`, as providers usually
  export them); a configuration that names a file for them is refused. The address, DNS servers and MTU come
  from the server; pushed routes are not used (the namespace has default routes through the tunnel). See
  [OpenVPN configurations](#openvpn-configurations) for what is kept of the file.
- **Network port** (`NAME.link`): the port and its addresses or `DHCP=yes`; see
  [Network ports](#network-ports).

```bash
# Cloudflare WARP through wgcf (keep its account file private)
wgcf register && wgcf generate
sudo install -m 600 wgcf-profile.conf /etc/nslanes/tunnels/warp.conf

# Proton: account.protonvpn.com → Downloads → WireGuard configuration
sudo install -m 600 ~/Downloads/NL-FREE-1.conf /etc/nslanes/tunnels/proton-nl.conf

# Proton over OpenVPN: account.protonvpn.com → Downloads → OpenVPN configuration files; the OpenVPN user name
# and password (Account → OpenVPN / IKEv2 username) into NAME.auth
sudo install -m 600 ~/Downloads/no-free-1.protonvpn.udp.ovpn /etc/nslanes/tunnels/proton-no.ovpn
sudo install -m 600 /dev/null /etc/nslanes/tunnels/proton-no.auth
sudoedit /etc/nslanes/tunnels/proton-no.auth      # line 1 the user name, line 2 the password
```

## Usage

```bash
nslanes                                 # live list of the tunnels (in a pipe: a plain overview)
nslanes TUNNEL                          # a shell in the tunnel (NSLANES_TUNNEL says which one)
nslanes TUNNEL COMMAND …                # a command in the tunnel, arguments unchanged
nslanes TUNNEL firefox …                # Firefox with the profile "nslanes"
nslanes -4|-6 TUNNEL …                  # the program uses only IPv4 / only IPv6 (NSLANES_IP=4 or 6; also
                                        # --ipv4, --ipv6)
nslanes --proxy                         # the proxies that are on, with their ports and state
nslanes --proxy TUNNEL on|off           # a SOCKS5 proxy into the tunnel on 127.0.0.1:PORT
nslanes --port                          # network ports: only for nslanes, or shared with the main network
nslanes --port TUNNEL keep|share        # switch that (asks for your sudo password)
nslanes --list                          # the names of the tunnels
nslanes --version                       # versions, and whether -4/-6 work here
man nslanes                             # the same and more
nslanes warp curl -s https://www.cloudflare.com/cdn-cgi/trace    # check: warp=on
```

- **The menu** (`nslanes` in a terminal) shows each tunnel's type (wg / ovpn / link), state (below),
  mode (permanent / on demand), proxy and the programs running in it, under column headings, refreshed every
  2 s; VPN tunnels come first and network ports after them, each in its own colour. Enter on a tunnel offers
  what makes sense now: *start* / *stop* (stopping takes the network away from its programs), *stop+end* and
  *end* (end the programs: TERM, after 5 s KILL), *permanent* / *on-demand*, *proxy-on* / *proxy-off*,
  *share port* / *keep port* (network ports, below; asks for your sudo password), *shell*, *firefox*.
- **State:** *up*, *down* or *failed* – and when a running tunnel has a problem, the problem: *no reply* (the VPN
  server does not answer), *offline* (this machine has no network), *starting*, *reconnect* (OpenVPN), *no lease*,
  *no cable* (network ports). The menu of the tunnel says more, e.g. how old the last WireGuard handshake is. See [Tunnel health](#tunnel-health).
- **On demand or permanent:** an on-demand tunnel comes up with the first program and goes down once nothing
  runs in it; a short-lived unit `nslanes-reap-TUNNEL` waits for processes that end later (Firefox). A
  permanent tunnel (*permanent* in the menu, or `systemctl enable nslanes@TUNNEL`) runs from boot.
- **Firefox:** without a profile argument nslanes adds `-P nslanes` and creates that profile on first use.
  `NSLANES_FIREFOX_PROFILE=default-release` takes your normal profile into the tunnel instead; `-P NAME` or
  `--profile PATH` are respected. Every profile is checked: when it already runs elsewhere (outside any tunnel,
  or in another one), nslanes refuses – Firefox would only open a new window in the running instance, outside
  the tunnel you asked for. Into its own profile nslanes writes the preference
  `widget.disable-workspace-management = true` (`user.js`): otherwise Firefox may restore the window to another
  workspace, where it seems to flash and vanish.
- **Only IPv4 or only IPv6** applies to the program started, not to the tunnel: other programs in it keep both
  families. The program gets a seccomp filter (`setpriv --seccomp-filter`) that refuses sockets of the other
  family with `EAFNOSUPPORT`, so it falls back to the allowed family at once, and its own `/etc/resolv.conf`
  with only the DNS servers of that family. Because of `no_new_privs`, `sudo` and setuid programs do not work
  in such a program or shell. It is a preference, not a barrier: `io_uring` or 32-bit system calls get around
  it (they still go only through the tunnel).
  It needs x86_64 or aarch64, util-linux ≥ 2.40 (`setpriv --seccomp-filter`), seccomp in the kernel, and
  permission to bind-mount over `/etc/resolv.conf` in the namespace. The helper tests all that in a
  throwaway namespace (a success counts until the next boot); where it fails, `-4`/`-6` are refused with the reason and everything else works.
- Started without a terminal (a launcher, a panel), errors show up as notifications.

## Proxy

For a program that cannot run in a tunnel itself, or should use several tunnels at once – a download manager
spreading downloads over several VPNs gets each tunnel as a SOCKS5 proxy. A process lives in one network
namespace only, which is why it takes proxies.

```bash
nslanes --proxy warp on        # proxy for warp: socks5://127.0.0.1:1081
nslanes --proxy                # warp  socks5://127.0.0.1:1081  listening
curl -x socks5h://127.0.0.1:1081 https://www.cloudflare.com/cdn-cgi/trace    # warp=on
nslanes --proxy warp off
```

- **How:** the first *on* picks a free port (from 1081) and keeps it in
  `/etc/systemd/system/nslanes-proxy@TUNNEL.socket.d/port.conf`, also after *off*. Systemd listens on
  `127.0.0.1:PORT` in the main network (`nslanes-proxy@TUNNEL.socket`). The first connection starts
  `nslanes-proxy@TUNNEL.service`: the helper brings the tunnel up, starts `microsocks` inside it as `nobody`
  on the tunnel's `127.0.0.1:1080` and turns into `systemd-socket-proxyd` inside the tunnel, which hands it the
  connections from the socket still listening in the main network. No veth, NAT or firewall rule in the main
  network.
- **Up and down:** five minutes after the last connection the proxy ends and an on-demand tunnel goes down;
  the next connection brings it up again. *on* lasts across reboots. *stop* pauses the proxy too (otherwise
  its next connection would bring the tunnel straight back): its port stays taken, connections are closed,
  and *start* or a reboot resumes it.
- **Kill switch:** microsocks runs in the namespace, so it has no way out when the tunnel is down. It
  resolves names through the tunnel's DNS – let the client send names (`socks5h://` in curl).
- **When the tunnel cannot come up** (another tunnel of its exclusive group is in use), the proxy closes
  connections at once, so the program tries another proxy; after 10 s without a connection it tries again.
- **Who can use it:** any program of any local user (127.0.0.1, no password); nothing outside the machine.
  A connection to it may also switch an idle tunnel of the same exclusive group, as `nslanes TUNNEL` does.

## Settings

`/etc/nslanes/nslanes.conf` (`KEY=value` lines, read but never executed; an example is installed the first
time):

```bash
EXCLUSIVE="proton"      # tunnels proton-* run one at a time (free Proton allows one connection)
PROXY_PORT_BASE=1081    # the first port tried for a new proxy
```

With `EXCLUSIVE`, starting `proton-pl` takes a running `proton-nl` down – or is refused while programs run in
it. Making one permanent makes the others of the group on demand.

## How it works

- **The tunnel:** `nslanes@TUNNEL.service` runs `nslanes-helper up`, which creates the WireGuard interface
  `wg-TUNNEL` in the main network and moves it into the namespace `TUNNEL` (the recipe from
  [wireguard.com/netns](https://www.wireguard.com/netns/)). Its UDP socket stays in the main network, so
  encrypted packets take the normal way (Wi-Fi roaming included), but programs in the namespace see only the
  tunnel. Routes come from `AllowedIPs`, like wg-quick.
  The helper stays and watches the tunnel ([Tunnel health](#tunnel-health)).
- **OpenVPN** works the same way: `openvpn` runs in the main network for the life of the tunnel (a child of
  the helper, in the same unit) and creates its tun device `ov-TUNNEL` there; its up script – the helper
  again – moves the device into the namespace, gives it the pushed address (IPv4 and IPv6) and MTU, default
  routes through it and the pushed DNS servers. It runs again after every reconnect: the device stays in
  the namespace meanwhile (`--persist-tun`); when the server pushes a new address, OpenVPN replaces the
  device and the tunnel has no network for about a second. Nothing leaks either way – the namespace has no
  other way out. Data channel offload is off (`--disable-dco`). OpenVPN reconnects by itself when the network
  drops; when it ends (a refused password, a fatal error, killed), the unit fails, the namespace is removed
  and the tunnel shows as *failed* – it is not restarted automatically, not even a permanent one; *start*
  tries again. A server that does not answer at all fails the start after systemd's start timeout (90 s by
  default).
- **Network ports** (`NAME.link`): the helper moves the port itself into the namespace and sets its static
  addresses, or runs `dhcpcd` there for the life of the tunnel (a child of the helper, with its own
  `/run/dhcpcd` and the helper as its script, which writes the DNS servers and reports ready at the first
  lease). When the tunnel goes down, the helper moves the port straight back – the kernel would do it only once
  the namespace is destroyed, which a program still running there delays.
- **DNS:** each namespace has `/etc/netns/TUNNEL/resolv.conf` (from `DNS =`, or what the OpenVPN server
  pushes) and an `nsswitch.conf` without `resolve` and `mdns`, which would ask outside the tunnel;
  `ip netns exec` puts them in place of the files in `/etc`. Where `/etc/nsswitch.conf` does not exist (openSUSE
  keeps the default in `/usr/etc`), there is nothing to replace: nslanes refuses to start a tunnel if that
  default asks anything but `files`, `dns` and `myhostname` – copy it to `/etc/nsswitch.conf` then.
- **ping** works in the tunnel: the namespace gets the main network's `net.ipv4.ping_group_range`.
- **Root work:** only root may enter a namespace. `nslanes` calls `nslanes-helper` through sudo (members of the
  group `nslanes`, `/etc/sudoers.d/50-nslanes`, only the user subcommands); the helper enters the namespace and
  switches back to the calling user before running the program. The environment (DISPLAY, D-Bus …) goes
  through a file in `$XDG_RUNTIME_DIR`, read by the program's side only, so it does not show up in `ps`.
- **nscd:** a name service cache is asked through a Unix socket, which a network namespace does not separate. Programs
  in a tunnel (and its proxy) get an empty directory over `/run/nscd`, so their lookups use the tunnel's DNS.
- **Files at run time** live in `/run/nslanes/`: markers of running programs and of the namespaces nslanes
  created and a lock (readable by root only), paused proxies, the `-4/-6` files and the self-test result.

| Installed file | What it does |
|---|---|
| `bin/nslanes` | the user command and menu |
| `libexec/nslanes-helper` | the root part: tunnels, running programs, proxies, self-test |
| `nslanes@.service` | one tunnel |
| `nslanes-proxy@.socket`, `nslanes-proxy@.service` | the SOCKS5 proxy of a tunnel |
| `/etc/sudoers.d/50-nslanes` | the group `nslanes` may run the helper's user subcommands |
| `sysusers.d/nslanes.conf`, `tmpfiles.d/nslanes.conf` | the group, `/etc/nslanes/tunnels`, `/run/nslanes` |
| `share/man/man1/nslanes.1` | the manual page, generated by `tools/mkman` |
| `share/zsh/site-functions/_nslanes`, `share/bash-completion/completions/nslanes` | completion |

## Tunnel health

An active unit does not mean that the VPN server answers. The main process of `nslanes@TUNNEL.service` watches the
tunnel and writes how it does into `/run/nslanes/health/TUNNEL` (readable by the group `nslanes`; `systemctl status` shows only the state):

- **WireGuard:** the age of the last handshake. An idle tunnel sends nothing, so it looks the same as a dead one; the
  watcher then sends one empty packet (by switching the peer's `persistent-keepalive` on and off), at most every
  5 minutes, every minute while the server does not answer – about 150 bytes each way. Peers with
  `PersistentKeepalive` in the configuration are left alone. When this machine has no route to the server, nothing is
  sent and the state is *offline*.
- **A provider that moves its server:** when a peer does not answer and its `Endpoint` is a name, the watcher resolves
  the name again (in the main network) and gives the peer the next address: at once, then after 1, 2, 5, 10 and every
  15 minutes. The journal says so.
- **OpenVPN** reconnects by itself; the state follows its log.
- **Network ports:** the cable and, with DHCP, the lease.

Stop a tunnel, never kill the main process of its unit: death by a signal fails the unit and takes the tunnel down.

## OpenVPN configurations

OpenVPN never reads `NAME.ovpn` itself. It gets a copy in `/run/nslanes/ovpn/` (root only), written line by
line from what is allowed: the directives a client needs to connect (`client`, `remote`, `proto`, `port`,
`nobind`, `resolv-retry`, ciphers and TLS settings, `remote-cert-tls`, `verify-x509-name`, `ping*`, `keepalive`,
`tun-mtu`, `mssfix`, compression, `verb`, `pull-filter`, `dhcp-option`, `dns` …) and the inline blocks `<ca>`,
`<cert>`, `<key>`, `<tls-auth>`, `<tls-crypt>`, `<tls-crypt-v2>`, `<pkcs12>`, `<extra-certs>`.

- Everything else is left out and named in the journal – for example `up`, `down`, `script-security` and
  `setenv` from Proton's downloads, which would rewrite the main network's DNS.
- Some values are checked or limited: `proto` and the protocol in `remote` must be a client protocol (no
  `tcp-server`), `verb` is lowered to 4 (higher levels log keys), `auth-user-pass` always reads `NAME.auth`
  whatever file it names, and a directive that names a key or certificate file is refused (it could point at
  another tunnel's secrets, which OpenVPN would send to the server).
- Every line of the copy is short and free of control characters, and inside a key block only PEM, base64
  and hex lines are kept: OpenVPN reads a block in pieces of 255 bytes, so the end of a long line there would
  otherwise count as a directive of its own.
- The helper adds what it needs itself: its own device, `--script-security 2` for its own up script only,
  `--ifconfig-noexec`, `--route-noexec`, `--nobind` (OpenVPN never listens in the main network),
  `--auth-retry none` (a refused password ends the tunnel instead of asking or retrying), and
  `--dns-updown disable` (OpenVPN ≥ 2.7 would otherwise change the main network's DNS).

If a configuration does not connect without a directive that was left out, please open an issue: the list is
extended rather than bypassed. The allowlist matters because many directives run commands as root (`up`,
`down`, `route-up`, `plugin`, `dns-updown` …), open OpenVPN to other users (`management`) or write files, and
new OpenVPN versions add more; a downloaded configuration is harmless even if it contains such lines.

## Network ports

A tunnel can also be a network port of the machine, `NAME.link` – a built-in Ethernet port or a USB adapter.
The whole port moves into the namespace:
programs in the tunnel reach only what is on that cable, and the rest of the system does not see the port at
all – not even when it has the same addresses as the main network. For example:

- a spare firewall, switch or camera on the desk with the same address as the one in production: configure or
  flash it from `nslanes lab firefox` while the main network – and the production device – stay as they are;
- a colleague's network to look into, through a second port or a USB adapter, without leaving the network you
  work in.

```ini
# /etc/nslanes/tunnels/lab.link – the device on the desk
DEVICE=enp1s0f0              # the port; or MAC=… (a USB adapter's name can change with the USB socket)
ADDRESS=192.168.1.100/24     # static addresses, IPv4 and IPv6, with their prefix length …
#GATEWAY=192.168.1.1         # … and a default route, when the tunnel should reach further
#DNS=192.168.1.1
```

```ini
# /etc/nslanes/tunnels/xy.link – another network, as a computer plugged into it sees it
MAC=00:e0:4c:68:00:01
DHCP=yes                     # address, gateway and DNS from the network's DHCP server
#SHARE=yes                   # the main network uses the port while no tunnel has it (below)
```

- **Who has the port while the tunnel is down** – one of two, per tunnel:
  - **only nslanes** (the default): the network manager leaves the port alone, so whatever is plugged in stays
    unused until a tunnel takes it. Right for devices on the desk and foreign networks: a network manager would
    configure the port from them – with the desk device's DHCP server it could even route the main network or
    its DNS there. nslanes refuses a port that NetworkManager or systemd-networkd manages, or that has an
    address or a default route in the main network;
  - **shared** (`SHARE=yes`): the main network uses the port like any other while no tunnel has it – the cable
    to your own router is an ordinary connection – and the tunnel takes it at start and gives it back when it
    stops; the network manager configures it again within seconds. Meanwhile the main network has no cable
    there: what went over it moves to another connection, or waits. Only for a cable whose other end you
    trust: plug in a desk device while no tunnel runs and the main network configures itself from it. Another
    tunnel on the same port without `SHARE=yes` refuses the port while the main network has it.

  `nslanes --port TUNNEL keep|share` (*keep port* / *share port* in the menu) switches between them: it sets
  `SHARE=` in the tunnel's file and, with NetworkManager, keeps the port in or out of
  `/etc/NetworkManager/conf.d/90-nslanes.conf` and reloads NetworkManager. It asks for your sudo password – the
  group's sudoers rule does not cover it, an administrator decides. By hand, or for other network managers:
  - NetworkManager: that file, then `sudo nmcli general reload conf`:
    ```ini
    [keyfile]
    unmanaged-devices+=interface-name:enp1s0f0
    ```
    (several devices separated by `;`, or `mac:00:e0:4c:68:00:01`; `+=` adds to lists from other files, `=`
    would replace them). `nmcli device set … managed no` is not enough: NetworkManager forgets it when the port
    comes back from the tunnel and takes it as a new device;
  - systemd-networkd: a `.network` file that matches the port, with `Unmanaged=yes` under `[Link]`;
  - dhcpcd as the machine's network manager (`dhcpcd.service`): `denyinterfaces enp1s0f0` in
    `/etc/dhcpcd.conf`.
- **DHCP** needs `dhcpcd` (Debian and Ubuntu: `dhcpcd-base`). It runs in the tunnel for the tunnel's life with
  nslanes' own script: dhcpcd sets the address and routes, the DNS servers go only into the tunnel's
  `resolv.conf`; dhcpcd's usual hooks, which would change the main network's DNS or the hostname, do not run.
  It sends no host name and no vendor class (which would tell its version and the kernel's). DHCP gives IPv4;
  IPv6 addresses come from router advertisements. Without a lease within 30 s the start fails.
- **Down:** the port goes back to the main network without addresses, down and with its MTU.
- **Without the cable** programs in the tunnel have no network; with DHCP the tunnel takes a lease again when
  the cable returns. A USB adapter unplugged while the tunnel runs is not taken back by itself: stop and start
  the tunnel.
- Not supported yet: Wi-Fi (the whole radio would have to move into the namespace, with its own
  `wpa_supplicant`) and virtual devices such as VLANs. Ports of a bridge or bond and ports that carry VLANs
  or other devices are refused.

## Security notes

- **Membership of the group `nslanes` is control over all tunnels:** a member can start and stop any tunnel
  (cutting other users' programs off) and open proxies that every local user can use.
- A network port tunnel takes its port away from the main network while it runs; only ports that root
  configured in `/etc/nslanes/tunnels` can be taken. Whether the main network may use a port while no tunnel
  has it (`nslanes --port`) is an administrator's decision: it needs sudo with a password, outside the group's
  rule. With DHCP, dhcpcd reads what that network sends: its
  unprivileged part parses the packets, the helper runs as its script with `bash -p` (no functions or
  `BASH_ENV` from the environment), and its state lives in private, non-executable tmpfs in the tunnel.
- The overview shows only your own programs in a tunnel: `ip netns pids` lists processes you may inspect. Whether
  another user's program runs there you learn when a tunnel is refused as being in use.
- Members can read the health of every tunnel: the VPN server's address and when it last answered.
- The proxy is open to every local user (127.0.0.1, no password). It can reach the internet through the
  tunnel only: an nftables table inside the tunnel's namespace stops the proxy (uid `nobody`) from reaching
  the namespace's own addresses, so services that programs in the tunnel bind to localhost stay private.
- While the proxy is on, its port is held by systemd even when the tunnel is stopped, so no other local user
  can take it over. After *off* the port is free; point programs elsewhere before switching a proxy off.
  Inside the tunnel the proxy refuses to start when a program there already listens on its port 1080.
- The helper never runs a program as root, accepts only configured tunnel names, takes no paths or
  environment from the caller, and refuses its unit-only subcommands outside their own systemd units.
  It never removes a network namespace or interface of a tunnel's name that it did not create.
- sudo logs every command it runs, so the command lines of `nslanes TUNNEL COMMAND …` end up in the journal
  (secrets in arguments too). The sudoers file is meant for the usual `env_reset` defaults; do not combine
  it with `setenv` or `!env_reset`.
- OpenVPN configurations are reduced to an allowlist of directives (above); their credentials stay in
  `/etc/nslanes/tunnels/` (root only).
- A namespace separates the network only; it is not a sandbox. Programs still see your files and desktop.

Report vulnerabilities privately – see [SECURITY.md](SECURITY.md).

## Limits

- When a program hands work to something running outside the tunnel, that work goes outside the tunnel:
  a link opened through `xdg-open` in your main browser, `systemd-run --user`, D-Bus activated services,
  desktop portals – anything reached through a Unix socket, which a network namespace does not separate.
- When a file in `/etc` that a tunnel has its own version of (`resolv.conf`, `nsswitch.conf`) is replaced while a program
  runs – NetworkManager and systemd-resolved do that when the network changes, a package upgrade may – the kernel drops
  the tunnel's version from that program's view. nslanes puts it back within about 2 seconds; until then names may not
  resolve, or (a replaced `nsswitch.conf` with `resolve` or `mdns`) be asked outside the tunnel. The same holds for nscd's
  socket when `/run/nscd` itself is removed and created again. It does not do so in a mount namespace a program makes
  itself (sandboxes), nor once the tunnel has gone down: a program that lives on then has no network, but names may be
  asked through systemd-resolved outside the tunnel. End such programs (*stop+end* in the menu).
- Without a terminal on standard error it goes through a pipe: with `2>&1` its lines and those of standard output may
  swap places.
- Systemd is required; there is no rootless mode.

## Debugging

```bash
systemctl status nslanes@warp nslanes-proxy@warp.socket nslanes-proxy@warp
journalctl -u nslanes@warp -u nslanes-proxy@warp -u nslanes-reap-warp
sudo ip netns exec warp wg show
journalctl -u nslanes@proton-no          # OpenVPN's own log, and what was left out of the configuration
sudo ip -n proton-no address show ov-proton-no
journalctl -u nslanes@lab                # a network port: dhcpcd's log, refusals
sudo ip -n lab address show
```

In OpenVPN's log, `sitnl_send: rtnl: generic error (-101): Network is unreachable` is harmless when the main
network has no IPv6 route: OpenVPN looks for a default gateway it does not need here (routes are not
executed).

`mount of /sys failed: Permission denied` (SELinux) comes from `ip netns exec` when the directory `/sys`
underneath the mounted sysfs has a wrong label – cloud images, or a system relabelled while running. In the VM
tests it hit only commands started from system contexts (cloud-init, `systemd-run`), never from a user's login
or nslanes' own units. The label the policy wants:

```bash
sudo mount --bind / /mnt && sudo chcon "$(matchpathcon -n /sys)" /mnt/sys; sudo umount /mnt
```

## Uninstall

```bash
sudo make uninstall      # keeps /etc/nslanes, proxy ports and the group
```

Then, if wanted: `sudo rm -r /etc/nslanes /etc/systemd/system/nslanes-proxy@*.socket.d`,
`sudo groupdel nslanes`.

## Releasing

Every commit that changes something for users adds a line under *Unreleased* in [CHANGELOG.md](CHANGELOG.md).

1. `CHANGELOG.md`: the version's section with its date; commit.
2. `make release-check VERSION=X.Y.Z`: a clean tree, no such tag yet, the changelog section dated, `make check`.
3. Push the release commit to `main`.
4. On exactly that commit: the VM tests on all six systems – `gh workflow run vm.yml --ref main`, then
   `gh run list --workflow vm.yml --commit SHA` until all are green (or [by hand](tests/vm/README.md)) – and real
   hardware: providers, ports and cables, Firefox, suspend and resume.
5. Tag that commit `vX.Y.Z` and push the tag: `release.yml` creates the release page from the changelog.
6. `gh workflow list --all`: GitHub switches the weekly VM tests off after 60 days without activity in the
   repository; `gh workflow enable vm.yml` switches them back on.
7. In the AUR clone: update `pkgver`, `updpkgsums`, `makepkg --printsrcinfo > .SRCINFO`, build in a clean chroot
   (`pkgctl build`), push.

## Licence

MIT, see [LICENSE](LICENSE).
