# Changelog

What changes for users of nslanes, newest first. The format follows
[Keep a Changelog 1.1](https://keepachangelog.com/en/1.1.0/); *Upgrade notes* come first where an upgrade needs
something from you or behaves differently.

## [Unreleased]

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
