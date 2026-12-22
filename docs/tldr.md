# nslanes

> Run programs through VPN tunnels, each tunnel in its own network namespace.
> See also: `ip-netns`, `wg`, `openvpn`.
> More information: <https://github.com/zadrakar/nslanes>.

- Show the tunnels in a live menu (start, stop, proxy, shell and more):

`nslanes`

- Run a command through a tunnel:

`nslanes {{tunnel}} {{curl https://ipinfo.io}}`

- Open a shell in a tunnel:

`nslanes {{tunnel}}`

- Open Firefox with its own profile in a tunnel:

`nslanes {{tunnel}} firefox`

- Let a program use only IPv4 or only IPv6 (the option comes before the tunnel):

`nslanes {{-4|-6}} {{tunnel}} {{command}}`

- Switch a SOCKS5 proxy into a tunnel on 127.0.0.1 on or off:

`nslanes --proxy {{tunnel}} {{on|off}}`

- List the proxies that are on, with their ports:

`nslanes --proxy`

- Use a network port only for nslanes, or share it with the main network:

`nslanes --port {{tunnel}} {{keep|share}}`
