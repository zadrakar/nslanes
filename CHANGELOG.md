# Changelog

What changes for users of nslanes, newest first. The format follows
[Keep a Changelog 1.1](https://keepachangelog.com/en/1.1.0/); *Upgrade notes* come first where an upgrade needs
something from you or behaves differently.

## [Unreleased]

### Upgrade notes

- The user command and the helper must be of the same version (helper API 4): `make install` and packages install both.
- Tunnels that run during the upgrade work on, but show no health until they are stopped and started.
- For scripts:
  - `nslanes --status` prints the overview (as `nslanes` without a terminal does). STATE has new words: *starting*,
    *stopping*, *no reply*, *offline*, *connecting*, *no lease*, *no cable*, *2 files*. TYPE of a network port is `port`
    (was `link`), and `?` when several files have one name (was `conflict`). MODE can be *by hand*. PROXY says *in use*
    (was *active*) and *no tunnel* (was *closing*);
  - `nslanes --proxy` prints `socks5h://` instead of `socks5://`, and the same words;
  - `nslanes-helper list` also prints `! FILE` for a configuration whose name cannot be a tunnel's;
  - a command that does not exist ends with 127, and the tunnel is not started.
- An on-demand tunnel goes down about 10 seconds after its last program, not at once.
- A tunnel started in the menu or with `nslanes-helper start` stays up until you stop it, and switching *permanent* off
  leaves a running tunnel up.
- The main process of `nslanes@TUNNEL.service` now stays for the life of the tunnel, for WireGuard too. Stop a tunnel,
  do not kill that process.
- `EXCLUSIVE` with a prefix that contains another one (`proton proton-nl`) is refused: a tunnel belongs to one group.

- OpenVPN: a key with a passphrase no longer makes systemd ask for it; the start fails and says so. Take the passphrase
  off the key.

### Added

- Tunnel health: the menu, the overview and `systemctl status` tell when a running tunnel has a problem – the server does
  not answer, no network, no lease, no cable. For a failed tunnel the menu says why.
- WireGuard: when the server does not answer, a name in `Endpoint` is resolved again and the next address tried.
- Everything the menu does is an option too: `--status`, `--start`, `--stop [-y]`, `--permanent TUNNEL on|off`;
  `--proxy TUNNEL` shows one proxy.
- `--stop` and *Stop* end your programs in the tunnel first, and ask before they do.
- Stopping a tunnel that is still starting ends the start instead of waiting for it.
- Configurations with a name that cannot be used are reported instead of ignored.

### Changed

- A new menu: a list and one screen per tunnel, always with the same actions in the same order. It stays there after an
  action, shows what it waits for, cancels a slow start with Ctrl+C, scrolls, fits narrow terminals, uses only ASCII
  outside a UTF-8 locale and leaves the terminal as it was.
- Permanent tunnels come up without a network at boot and connect later, instead of failing.
- A proxy connection no longer takes down a permanent or hand-started tunnel of the same exclusive group, and nslanes says
  when a tunnel went down for another.
- `--help` is short; the details are in `man nslanes`. Mistyped options get a hint, also `nslanes TUNNEL -6 PROGRAM`.
- Errors come as notifications only when nslanes has no terminal at all, not when just standard error is redirected.
- OpenVPN: `verb 0` counts as 1 and `mute` is always 50, so that the log says what happens.

### Fixed

Tunnels:

- A script with several short commands could fail: systemd refuses more than five starts of a tunnel within 10 seconds.
- A tunnel that starts slowly (an OpenVPN server that does not answer, up to 90 s) held up every other tunnel.
- After a start or a program was interrupted with Ctrl+C, an on-demand tunnel could stay up for ever, and a second tunnel
  of the same exclusive group could run beside it.
- An on-demand tunnel whose configuration was removed while it ran stayed up, and no tunnel without one could be stopped.
- A tunnel switched to permanent just as it was going down for being idle stayed down.
- A refused *permanent* in an exclusive group left the other tunnel no longer permanent.
- With an error in `nslanes.conf` a stopped tunnel stayed up, its proxy was started over and over, and nslanes blamed sudo.
  Now the error is named, tunnels go down and the proxy closes connections.
- When the proxy could not start with its tunnel (its port taken), nothing said so.
- A proxy switched on for the first time got a port it could never have, when a program had bound it without listening. The
  next port is tried now. On Ubuntu 24.04 nslanes also said that a proxy was on when systemd could not listen on its port.
- After OpenVPN had ended by itself, its proxy did not work for up to five minutes.
- An error message with `<…>` in it could be shown wrongly as a notification.
- nslanes did not work after `su` with the runtime directory of the other user (`XDG_RUNTIME_DIR`).
- Files of programs killed together with nslanes (`-4`/`-6`) stayed in `/run/nslanes/tmp` until the next boot.
- WireGuard: a tunnel whose `AllowedIPs` contain the network of its own `Address` (`10.0.0.2/24`) did not start.
- OpenVPN: certificates with a readable copy before them (easy-rsa) and a comment after `remote`, `proto` or `verb` were
  refused.
- WireGuard: when another program has the tunnel's `ListenPort`, the reason is said.
- Network ports: the list and the tunnel could read `SHARE=` differently.
- Network ports: a network that keeps `dhcpcd` busy without giving a lease could stretch the 30 seconds of a start to 90.
- Network ports: when NetworkManager could not be asked whether it manages a port, the tunnel took it.
- Network ports: a port that NetworkManager had connected without giving it an address counted as left alone, and the tunnel
  took it. It is refused now, as every port NetworkManager manages.
- Ctrl+Z while a tunnel started made every other nslanes command for it wait. So did a command whose messages
  could not be written (Ctrl+S in the terminal, a full pipe); one that found no free port for a proxy could hold up
  switching a proxy on for every other tunnel too.
- Other files of yours in `/etc/netns/TUNNEL/` were deleted when the tunnel went down.

Programs in a tunnel:

- Firefox and other GTK programs took no keys where ibus listens on an abstract socket (Ubuntu 22.04, Mint 21): "Unable to
  connect to ibus". They use its portal now.
- Names stopped resolving in a running program when the main network's `resolv.conf` was replaced (another Wi-Fi,
  NetworkManager or systemd-resolved). They work again within about 2 seconds.
- Without a terminal (`2>file`, a script) a program's standard error came only after it had ended, and not at all when
  nslanes was killed. A program's own exit status 125 is passed on there too.
- `nslanes TUNNEL PROGRAM` ended with 130 after Ctrl+C also when the program went on and ended with a status of its own.
- Environment variables that are not valid UTF-8 were missing in the program; a program with `=` in its path did not run.
- `-4`/`-6` could be refused when two programs asked for the first self-test after boot at the same time, and stayed
  refused until the next boot when it failed once.

Menu and options:

- Keys such as F5 ran an action in the menu.
- Ctrl+C in the menu could, rarely, leave the terminal without echo.
- The menu now and then lost a key pressed just as it was about to redraw, and the next one counted for another screen.
- Names of programs could send control characters to the terminal through the overview.
- `nslanes --proxy TUNNEL on` from a shell in a tunnel could choose a port that is taken in the main network.
- `nslanes --proxy` said that no proxy is on when the helper could not be asked.

### Security

- A program in a tunnel could pass itself off as the tunnel's proxy (with a forged process name) and get the proxy
  connections of other users.
- The environment of a program was visible to every user in `ps` for a moment at its start.
- WireGuard: a mistyped key was written to the journal.
- OpenVPN: a server could raise the log level (`verb`) until OpenVPN wrote the session's keys to the journal.
- OpenVPN: a server could choose the device of the main network the encrypted connection takes (`bind-dev`), past another
  VPN there.
- OpenVPN: a server could have systemd ask for a password with a text of its own, on the console and the terminals, while
  the tunnel waited for the answer.
- OpenVPN: packets sent to its port by anybody slowed the tunnel down to a fraction.
- OpenVPN: with a comment after the tag of a block (`<key> # mine`), or a tag in capitals, parts of the key, or the user
  name and password, were written to the journal as directives left out. The comment is accepted now; a line that starts
  with `<` and does not begin a block is refused.
- Programs in a tunnel could ask names outside it (systemd-resolved, mdns) after the main network's `nsswitch.conf` had
  been replaced while they ran, for example by a package upgrade: now for about 2 seconds at most. The same with a `hosts:`
  line there that is indented or has a space before the colon.
- Name lookups in a tunnel no longer leave through nscd (`/run/nscd/socket`) when the machine runs one.
- Firefox: the check whether a profile already runs outside the tunnel failed when a symlink leads to the profile; the
  window could open there.
- The README's security notes now say that a host firewall does not protect programs that listen in a tunnel: its
  namespace has none.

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
