# nslanes

> Run programs through VPN tunnels, each tunnel in its own network namespace.
> See also: `ip-netns`, `wg`, `openvpn`.
> More information: <https://github.com/zadrakar/nslanes>.

- Open the menu of the tunnels (start, stop, proxy, shell and more):

`nslanes`

- Run a command through a tunnel:

`nslanes {{tunnel}} {{curl https://ipinfo.io}}`

- Open Firefox with its own profile in a tunnel (without a command: a shell):

`nslanes {{tunnel}} firefox`

- Let a program use only IPv4 or only IPv6 (the option comes before the tunnel):

`nslanes {{-4|-6}} {{tunnel}} {{command}}`

- Show the tunnels with their state, proxies and programs:

`nslanes --status`

- Bring a tunnel up until it is stopped, or end the programs in it and take it down:

`nslanes {{--start|--stop}} {{tunnel}}`

- Keep a tunnel up now and after every boot, or no longer start it at boot:

`nslanes --permanent {{tunnel}} {{on|off}}`

- Switch a SOCKS5 proxy into a tunnel on 127.0.0.1 on or off:

`nslanes --proxy {{tunnel}} {{on|off}}`
