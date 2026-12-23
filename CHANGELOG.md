# Changelog

What changes for users of nslanes, newest first. The format follows
[Keep a Changelog 1.1](https://keepachangelog.com/en/1.1.0/); *Upgrade notes* come first where an upgrade needs
something from you or behaves differently.

## [Unreleased]

### Upgrade notes

- Tunnels that run during the upgrade show *up* without health data until they are restarted.
- The main process of `nslanes@TUNNEL.service` now stays for the life of the tunnel, for WireGuard too. Stop a tunnel,
  do not kill that process: the unit would fail and the tunnel go down.
- Column STATE of the overview has new words (*no reply*, *offline*, *starting*, *reconnect*, *no lease*, *no cable*)
  for scripts that read it.
- `EXCLUSIVE` with a prefix that contains another one (`proton proton-nl`) is refused: a tunnel belongs to one group.

### Added

- Tunnel health: the menu and the overview (and, in one word, `systemctl status`) tell when a running tunnel has a
  problem – the server does not answer, no network, no lease, no cable.
- WireGuard: when the server does not answer, a name in `Endpoint` is resolved again and the next address tried.

### Changed

- The menu fits the width of the terminal and uses only ASCII outside a UTF-8 locale.
- OpenVPN: `verb 0` counts as 1 and `mute` is off, so that the log says what happens.

### Fixed

- A tunnel that starts slowly (an OpenVPN server that does not answer, up to 90 s) held up every other tunnel.
- `nslanes TUNNEL -6 PROGRAM` says that the option goes before the tunnel.
- A tunnel switched to permanent just as the watcher was taking it down for being idle stayed down.
- `-4`/`-6` could be refused when two programs asked for the first self-test after boot at the same time.
- Names of programs could send control characters to the terminal through the overview.
- Names stopped resolving in a running program when the main network's `resolv.conf` was replaced (another Wi-Fi,
  NetworkManager or systemd-resolved): the program lost the tunnel's own one. It comes back within about 2 seconds, also
  in programs that live on after the one that started them.
- With an error in `nslanes.conf` a tunnel that was stopped stayed up, though systemd called it down, and nslanes blamed
  sudo instead of naming the error.
- Without a terminal (`2>file`, a menu, a script) a program's standard error came only after it had ended, and not at all
  when nslanes was killed. A program's own exit status 125 is passed on there too.
- OpenVPN: certificates with a readable copy before them (easy-rsa) and a comment after `remote`, `proto` or `verb` were
  refused.
- WireGuard: a tunnel whose `AllowedIPs` contain the network of its own `Address` (`10.0.0.2/24`) did not start.
- A start interrupted with Ctrl+C went on, nothing took that on-demand tunnel down any more, and a second tunnel of the
  same exclusive group could run beside it.
- A refused *permanent* in an exclusive group left the other tunnel no longer permanent.
- Other files of yours in `/etc/netns/TUNNEL/` were deleted when the tunnel went down.
- `nslanes --proxy TUNNEL on` from a shell in a tunnel could choose a port that is taken in the main network.
- `nslanes TUNNEL PROGRAM` ended with 130 after Ctrl+C also when the program went on and ended with a status of its own.
- Environment variables that are not valid UTF-8 were missing in the program; a program with `=` in its path did not run.
- `nslanes --proxy` said that no proxy is on when the helper could not be asked.
- When the proxy could not start with its tunnel (its port taken), an on-demand tunnel stayed up for ever. The menu says now
  that the proxy did not start.
- With an error in `nslanes.conf` the proxy was started over and over; now it closes connections.
- `-4`/`-6` stayed refused until the next boot when the self-test failed once.

### Security

- OpenVPN: with a comment after the tag of a block (`<key> # mine`), or a tag in capitals, parts of the key, or the user
  name and password, were written to the journal as directives left out. The comment is accepted now; a line that starts
  with `<` and does not begin a block is refused.
- Programs in a tunnel could ask names outside it (systemd-resolved, mdns) after the main network's `nsswitch.conf` had
  been replaced while they ran, for example by a package upgrade: now for about 2 seconds at most.
- The same with a `hosts:` line in `/etc/nsswitch.conf` that is indented or has a space before the colon.
- Firefox: the check whether a profile already runs outside the tunnel failed when a symlink leads to the profile; the
  window could open there.
- Name lookups in a tunnel no longer leave through nscd (`/run/nscd/socket`) when the machine runs one.

## [0.3.0] – 2026-12-22

### Upgrade notes

- `dhcpcd` is a new optional dependency (network ports with `DHCP=yes`; Debian and Ubuntu: `dhcpcd-base`).
- `nslanes-helper list` prints a third field, `share`, for a shared network port.
- `nslanes --port` asks for your sudo password: who has a port is an administrator's decision.
- If you set a network port up from `main` before this release with the README's earlier `unmanaged-devices=` in
  `/etc/NetworkManager/conf.d/90-nslanes.conf`, use `unmanaged-devices+=`: the `=` form replaced NetworkManager's
  other lists. `nslanes --port TUNNEL keep` rewrites the file.

### Added

- Network ports as tunnels (`NAME.link`): a whole port of the machine moves into the tunnel, with static
  addresses or DHCP – for a device on the desk or another network that the rest of the system must not see.
- Shared network ports (`SHARE=yes`, `nslanes --port TUNNEL keep|share`): the main network uses the port while no
  tunnel has it.
- Menu: column headings; VPN tunnels first and network ports after them, each in its own colour.
- A manual page, `man nslanes`, and a page for tldr clients (`docs/tldr.md`).
- This changelog, and a release page for every version.
- Tested on six distributions: Arch, Debian 13, Fedora 45, openSUSE Tumbleweed, Ubuntu 24.04 and 22.04 – with
  SELinux and AppArmor.

### Changed

- A clear message on systems that do not run systemd as their init system.

### Fixed

- `make install` while tunnels or programs run: the scripts were overwritten in place, and a running nslanes or
  helper went on reading in the middle of the new version.
- OpenVPN configurations with a `<tls-crypt-v2>` key were refused.
- openSUSE: no tunnel came up, because `/etc/nsswitch.conf` does not exist there (the default is in `/usr/etc`).
- An on-demand tunnel with DHCP never went down by itself.
- A network port stayed in the namespace when its tunnel was stopped while a program ran in it.
- OpenVPN 2.7: a pushed option it refuses was reported as the reason of a later, unrelated end of the tunnel.
- The PROXY column of the menu was shifted by the dash for "none".

## [0.2.0] – 2026-12-22

### Upgrade notes

- `openvpn` is a new optional dependency (OpenVPN tunnels).
- `nslanes-helper list` prints `NAME TYPE` instead of the names only (helper API 2) – for scripts that parse it.

### Added

- OpenVPN tunnels: `NAME.ovpn`, with the user name and password in `NAME.auth`. The configuration is reduced to an
  allowlist of directives, so a downloaded file cannot run commands as root or change the main network's DNS.
- The state *failed* and the column TYPE in the overview and the menu.

### Fixed

- A failed start could clean up the wrong tunnel.

## [0.1.0] – 2026-12-21

The first release.

### Added

- WireGuard tunnels (wg-quick configuration files), each in its own network namespace, on demand or permanent.
- A SOCKS5 proxy per tunnel on 127.0.0.1 for programs that stay in the main network.
- `-4` and `-6`: a program uses only IPv4 or only IPv6; a self-test tells whether the system can do it.
- Exclusive groups for providers that allow one connection per account.
- A live terminal menu, Firefox with its own profile, zsh and bash completion.
- The group `nslanes` with its sudoers rule.

### Security

- Hardened after a security review before the release: a fixed interpreter for the helper, a lock only root can
  open, unit-only subcommands checked against the unit's main process, the proxy's port kept while it is paused,
  and only network namespaces and interfaces nslanes created are ever removed.

[Unreleased]: https://github.com/zadrakar/nslanes/compare/v0.3.0...main
[0.3.0]: https://github.com/zadrakar/nslanes/compare/v0.2.0...v0.3.0
[0.2.0]: https://github.com/zadrakar/nslanes/compare/v0.1.0...v0.2.0
[0.1.0]: https://github.com/zadrakar/nslanes/releases/tag/v0.1.0
