# --- OpenVPN -------------------------------------------------------------------------------------------------
# OpenVPN never reads the provider's file, only a copy written here line by line from what is allowed: an
# allowlist, not a denylist, because many directives run code as root (up, down, route-up, plugin, dns-updown …),
# open OpenVPN to other users (management) or break the tunnel (dev, user, chroot, daemon …), and new versions
# add more. Every line of the copy is short (OpenVPN reads lines in pieces of 255 bytes: the rest of a longer
# line would count as a new one) and free of control characters; inside a key block only PEM, base64 or hex is
# written, so a block can never end early or hide a directive.
declare -A ovpn_keep=() ovpn_blocks=() ovpn_files=() ovpn_protos=()
for w in client tls-client pull nobind remote-random remote-random-hostname port rport resolv-retry \
    connect-retry connect-retry-max connect-timeout server-poll-timeout float explicit-exit-notify \
    persist-key persist-tun persist-remote-ip cipher data-ciphers data-ciphers-fallback ncp-ciphers auth \
    tls-version-min tls-version-max tls-cipher tls-ciphersuites tls-groups tls-timeout hand-window tran-window \
    key-direction remote-cert-tls remote-cert-ku remote-cert-eku ns-cert-type verify-x509-name \
    ping ping-restart ping-exit keepalive reneg-sec reneg-bytes reneg-pkts replay-window mute-replay-warnings \
    tun-mtu tun-mtu-extra mssfix fragment mtu-disc sndbuf rcvbuf fast-io comp-lzo compress allow-compression \
    mute auth-nocache pull-filter dhcp-option dns; do
    ovpn_keep[$w]=1
done
# key material only inline: a file name could point at another tunnel's secrets, which OpenVPN would send
for w in ca cert key tls-auth tls-crypt tls-crypt-v2 pkcs12 extra-certs; do ovpn_blocks[$w]=1 ovpn_files[$w]=1; done
ovpn_files[crl-verify]=1
# client protocols only (tcp-server would listen in the main network)
for w in udp udp4 udp6 tcp tcp4 tcp6 tcp-client tcp4-client tcp6-client; do ovpn_protos[$w]=1; done
unset w

# ovpn_sanitise TUNNEL – writes the copy OpenVPN gets to $ovpn_dir/TUNNEL.conf (root, 0600); a leftover .tmp of
# a refused configuration is removed by tunnel_down
ovpn_sanitise() {
    local name=$1 conf=$conf_dir/$1.ovpn out=$ovpn_dir/$1.conf line word rest tag='' skip='' pem='' had='' auth=0 fd n=0
    local dropped=() blocks=()
    local -A seen=()
    [[ -r $conf ]] || die "$conf is missing"
    prepare_run_dir
    (umask 077 && : >"$out.tmp")
    exec {fd}>"$out.tmp"
    # emit LINE – one line of the copy
    emit() {
        [[ ${#1} -lt 200 && ! $1 =~ [[:cntrl:]] ]] || die "$conf:$n: a line too long or with control characters – not taken"
        printf '%s\n' "$1" >&"$fd"
    }
    while IFS= read -r line || [[ -n $line ]]; do
        n=$(( n + 1 ))
        line=${line%$'\r'}
        line=${line//$'\t'/ }
        if [[ -n $tag ]]; then                          # inside a block, up to its end tag
            if [[ $line =~ ^\ *\</([a-z0-9-]+)\> && ${BASH_REMATCH[1]} == "$tag" ]]; then    # OpenVPN ignores what follows
                [[ -n $skip || -n $had || $tag == pkcs12 ]] || die "$conf:$n: no PEM data (-----BEGIN …) in <$tag>"
                [[ -n $skip ]] || emit "</$tag>"
                tag='' skip='' pem=''
            elif [[ -z $skip ]]; then
                line=${line#"${line%%[! ]*}"} line=${line%"${line##*[! ]}"}
                if [[ $line =~ ^-----(BEGIN|END)\ [A-Za-z0-9\ -]{1,60}-----$ ]]; then
                    emit "$line"
                    if [[ $line == -----BEGIN* ]]; then pem=1 had=1; else pem=''; fi
                elif [[ -z $pem && $tag != pkcs12 && $line != *-----BEGIN* && $line != *-----END* ]]; then
                    :    # around the PEM parts: the readable copy of a certificate (easy-rsa), left out
                elif [[ $line =~ ^[A-Za-z0-9+/=]{1,100}$ ]]; then
                    emit "$line"
                elif [[ ! $line =~ ^\ *(#.*)?$ ]]; then  # comments and empty lines are left out
                    die "$conf:$n: unexpected content in <$tag> – not taken"
                fi
            fi
            continue
        fi
        line=${line#"${line%%[! ]*}"}                   # leading white space
        [[ -z $line || $line == [\#\;]* ]] && continue
        if [[ $line =~ ^\<([a-z0-9-]+)\>(\ +[#\;].*|\ *)$ ]]; then
            tag=${BASH_REMATCH[1]}
            if [[ -n ${ovpn_blocks[$tag]:-} ]]; then
                had=''
                emit "<$tag>"
            else
                skip=1
                blocks+=("<$tag>")
            fi
            continue
        fi
        # never go on: what follows may be a key or a password, not directives
        [[ ! $line =~ ^[\"\']?\< ]] || die "$conf:$n: starts with < but is not the beginning of a block – not taken"
        if [[ $line =~ ^(--)?([a-z0-9-]+)(\ +(.*))?$ ]]; then
            word=${BASH_REMATCH[2]} rest=${BASH_REMATCH[4]:-}
        else
            word=${line%% *} rest=''
        fi
        case $word in
            remote|proto|verb) rest=${rest%% [#;]*} ;;  # checked below: without a comment after the value
        esac
        rest=${rest%"${rest##*[! ]}"}                   # trailing white space
        case $word in
            auth-user-pass)                             # only TUNNEL.auth, whatever the file names
                auth=1
                [[ -f $conf_dir/$name.auth ]] ||
                    die "$conf needs a user name and password: put them into $conf_dir/$name.auth (two lines, mode 600)"
                emit "auth-user-pass $conf_dir/$name.auth"
                ;;
            remote)
                [[ $rest =~ ^[A-Za-z0-9._:-]+(\ +[0-9]{1,5}(\ +([a-z0-9-]+))?)?$ ]] &&
                    { [[ -z ${BASH_REMATCH[3]:-} ]] || [[ -n ${ovpn_protos[${BASH_REMATCH[3]}]:-} ]]; } ||
                    die "$conf:$n: remote $rest – not a server address, port and client protocol"
                emit "remote $rest"
                ;;
            proto)
                [[ -n ${ovpn_protos[$rest]:-} ]] || die "$conf:$n: proto $rest is not a client protocol"
                emit "proto $rest"
                ;;
            verb)                                       # higher levels log keys and packets to the journal
                [[ $rest =~ ^[0-9]+$ ]] || die "$conf:$n: verb $rest"
                (( 10#$rest <= 4 )) || rest=4
                (( 10#$rest >= 1 )) || rest=1           # 0 prints nothing: no reason of a failure, no health
                emit "verb $rest"
                ;;
            *)
                if [[ -n ${ovpn_files[$word]:-} ]]; then
                    die "$conf:$n: $word refers to a file – nslanes takes certificates and keys only inline (<$word>…</$word>)"
                elif [[ -n ${ovpn_keep[$word]:-} ]]; then
                    emit "$word${rest:+ $rest}"
                elif [[ -z ${seen[$word]:-} ]]; then
                    seen[$word]=1
                    # the name of a directive only: anything else could be a secret in the wrong place
                    if [[ $word =~ ^[a-z0-9-]{1,40}$ ]]; then dropped+=("$word"); else dropped+=("line $n"); fi
                fi
                ;;
        esac
    done <"$conf"
    exec {fd}>&-
    [[ -z $tag ]] || die "$conf: the block <$tag> does not end"
    (( ${#dropped[@]} == 0 )) || warn "$conf: left out (not needed in a namespace, or not safe): ${dropped[*]}"
    (( ${#blocks[@]} == 0 )) || warn "$conf: blocks left out: ${blocks[*]}"
    (( auth )) || [[ ! -f $conf_dir/$name.auth ]] || warn "$conf_dir/$name.auth is not used: the configuration has no auth-user-pass"
    mv -f "$out.tmp" "$out"
}

# ovpn_run TUNNEL – the namespace, then OpenVPN in the main network for the life of the tunnel. OpenVPN must not
# notify systemd itself: it would name itself the main process, and when it then ended on its own, the unit
# would stay "active (exited)" without a tunnel. Its up script reports ready instead; when OpenVPN ends, this
# process ends with an error, so the unit fails and ExecStopPost cleans up.
#
# It must not ask anybody for anything: with systemd it would run systemd-ask-password as root, on every terminal, also with
# a text of the server's (a challenge after an auth-token, in spite of --auth-retry none), and wait for ever. So that
# program is not there for it, in a mount namespace of its own; what is mounted outside (namespaces) still appears.
# shellcheck disable=SC2016    # expanded by sh
no_prompt_sh='ask=$(command -v systemd-ask-password) && { mount --bind /dev/null "$ask" || exit 1; }
    exec openvpn "$@"'
ovpn_run() {
    local name=$1 rc args help line reason='' last='' part='' what touched
    uptime_now; touched=$up_now
    command -v openvpn >/dev/null || die "openvpn is not installed (OpenVPN tunnels need it)"
    ns_create "$name"
    ovpn_sanitise "$name"
    echo "# nslanes: DNS from the OpenVPN server of $name (written when it connects)" >"/etc/netns/$name/resolv.conf"
    # the filters first, so that one in the configuration cannot win: a server could raise the verbosity until OpenVPN
    # logs keys. They compare what the server wrote, and OpenVPN then removes quotes and backslashes ("verb" 9, \ verb 9):
    # an option that starts with one is ignored too. Further on in a word it accepts neither. And bind-dev: the server
    # could choose the device of the main network the encrypted connection takes, past another VPN there.
    # shellcheck disable=SC1003    # one backslash
    args=(--pull-filter ignore verb --pull-filter ignore mute --pull-filter ignore bind-dev
          --pull-filter ignore '"' --pull-filter ignore "'" --pull-filter ignore '\'
          --config "$ovpn_dir/$name.conf" --dev "ov-$name" --dev-type tun --persist-tun
          --ifconfig-noexec --route-noexec --script-security 2 --up "$HELPER ovpn-up $name" --up-restart
          --setenv NSLANES_NOTIFY_SOCKET "${NOTIFY_SOCKET:-}" --suppress-timestamps
          --nobind --auth-retry none --mute 50)
    # --nobind: never listen in the main network. --auth-retry none: a refused password ends OpenVPN (and fails
    # the unit) instead of asking for one or retrying for ever; "nointeract" would also slow every reconnect to 10 s.
    # --mute 50: a low "mute" in the configuration would hide the lines about reconnecting that are read below; with
    # none, everybody who sends packets to OpenVPN's port gets a line for each, and the loop below holds OpenVPN up.
    help=$(openvpn --help 2>&1) || true
    # data channel offload (OpenVPN ≥ 2.6) creates a device of its own kind: not tested in another namespace
    [[ $help != *--disable-dco* ]] || args+=(--disable-dco)
    # OpenVPN ≥ 2.7 would run its own DNS script, which changes the main network's DNS
    [[ $help != *--dns-updown* ]] || args+=(--dns-updown disable)
    # openvpn is a direct child of this process (its up script checks that; env, unshare and sh exec it). Its output goes on
    # to the journal unchanged, and the reason of a failure is kept for nslanes' own message; with lastpipe the
    # loop runs in this shell.
    shopt -s lastpipe
    set +e
    health_write "$name" connecting "waiting for the server"
    ready_early "$name"
    # shellcheck disable=SC2016    # expanded by sh
    env -u NOTIFY_SOCKET unshare --mount --propagation slave sh -c "$no_prompt_sh" openvpn "${args[@]}" </dev/null 2>&1 | while :; do
        # a connected OpenVPN is silent for hours: the timeout keeps the health file fresh
        uptime_now
        (( up_now - touched < 20 )) || { ovpn_health "$name" look; touched=$up_now; }
        if IFS= read -r -t 25 line; then
            line=$part$line part=
        elif (( $? > 128 )); then
            part+=$line
            continue
        else
            break
        fi
        printf '%s\n' "$line"
        case $line in
            *'Inactivity timeout'*)                ovpn_health "$name" "ping-restart" ;;
            *'SIGUSR1[soft,'*)                     what=${line#*'SIGUSR1[soft,'}; ovpn_health "$name" "${what%%']'*}" ;;
            *'SIGUSR1['*|*'Restart pause'*)        ovpn_health "$name" '' ;;
        esac
        case $line in
            *'Exiting due to fatal error'*) ;;
            *) last=$line ;;
        esac
        case $line in
            *AUTH_FAILED*|*auth-failure*)   reason="the server refused the user name or password ($conf_dir/$name.auth)" ;;
            *'Options error:'*)             reason="openvpn: ${line#*Options error: }" ;;
            'ERROR: could not read '*|'ERROR: Failed retrieving username or password'*)
                [[ -n $reason ]] || reason="openvpn wants to ask for a password (a key with a passphrase?), but nobody can answer in a tunnel" ;;
            *'Exiting due to fatal error'*) [[ -n $reason ]] || reason="openvpn: ${last:-fatal error}" ;;
            # connected: what went wrong on the way is past (OpenVPN ≥ 2.7 reports a pushed option it refuses
            # as an "Options error" too, and goes on)
            # (the up script has written the health; again here in case a line about the reconnect came late).
            # At the beginning of the line: further on it may be a text of the server.
            'Initialization Sequence Completed'*)
                reason=''
                health_get "$name"
                [[ $health_state == ok ]] || health_write "$name" ok "connected since $(printf '%(%H:%M)T')"
                ;;
        esac
    done
    rc=${PIPESTATUS[0]}
    set -e
    die "${reason:-openvpn ended (exit status $rc)}"
}

# ovpn_health TUNNEL REASON|look – OpenVPN lost its connection (REASON may be empty): connecting, or offline while the
# main network has no default route. look: only refresh the file and tell the two apart again.
ovpn_health() {
    local name=$1 why=$2
    health_get "$name"
    if [[ $why == look ]]; then
        if [[ $health_state != @(connecting|offline) ]]; then health_touch "$name"; return 0; fi
        why=
    elif [[ $health_state == connecting && -z $why ]]; then
        return 0    # the reason is known already
    fi
    if ! has_default_route; then
        health_write "$name" offline "no network"
    elif [[ $health_state == connecting && -z $why ]]; then
        health_touch "$name"
    else
        health_write "$name" connecting "reconnecting${why:+: $why}"
    fi
}

# netmask_prefix 255.255.255.0 → 24
netmask_prefix() {
    local o n=0 octets
    IFS=. read -ra octets <<<"$1"
    for o in "${octets[@]}"; do
        case $o in
            255) n=$(( n + 8 )) ;; 254) n=$(( n + 7 )) ;; 252) n=$(( n + 6 )) ;; 248) n=$(( n + 5 )) ;;
            240) n=$(( n + 4 )) ;; 224) n=$(( n + 3 )) ;; 192) n=$(( n + 2 )) ;; 128) n=$(( n + 1 )) ;;
        esac
    done
    echo "$n"
}

# ovpn_up TUNNEL – OpenVPN's up script, at the first connection and at every reconnect (the device stays):
# move the device into the namespace, configure it from what the server pushed (OpenVPN's environment), default
# routes through it, DNS; then report the tunnel ready. Pushed routes are not used: the namespace contains only
# the tunnel, so default routes are all it needs.
# shellcheck disable=SC2154    # script_type, dev, tun_mtu, ifconfig_* … are set by OpenVPN
ovpn_up() {
    local name=$1 iface=ov-$1 i v d n servers=() search=()
    [[ ${script_type:-} == up && ${dev:-} == "$iface" ]] || die "ovpn-up: not called by OpenVPN for $iface"
    if ! ip -n "$name" link show "$iface" >/dev/null 2>&1; then
        ip link set "$iface" netns "/run/netns/$name"
    fi
    # after SIGUSR1/ping-restart OpenVPN keeps the device (--persist-tun) and calls this with "restart" and the
    # previous values, so removing the addresses would only take the routes away for a moment; if the server then
    # pushes something else, OpenVPN replaces the device and calls this again with "init"
    [[ ${script_context:-} == restart ]] || ip -n "$name" address flush dev "$iface"
    if [[ ${tun_mtu:-} =~ ^[0-9]+$ ]]; then
        ip -n "$name" link set "$iface" mtu "$tun_mtu"
    fi
    if [[ -n ${ifconfig_local:-} ]]; then
        if [[ -n ${ifconfig_netmask:-} ]]; then         # topology subnet
            ip -n "$name" -4 address replace "$ifconfig_local/$(netmask_prefix "$ifconfig_netmask")" dev "$iface"
        elif [[ -n ${ifconfig_remote:-} ]]; then        # net30, p2p
            ip -n "$name" -4 address replace "$ifconfig_local" peer "$ifconfig_remote" dev "$iface"
        else
            ip -n "$name" -4 address replace "$ifconfig_local/32" dev "$iface"
        fi
    fi
    if [[ -n ${ifconfig_ipv6_local:-} ]]; then
        ip -n "$name" -6 address replace "$ifconfig_ipv6_local/${ifconfig_ipv6_netbits:-128}" dev "$iface" nodad
    fi
    ip -n "$name" link set "$iface" up
    [[ -n ${ifconfig_local:-}${ifconfig_ipv6_local:-} ]] || die "the server gave $iface no address"
    [[ -z ${ifconfig_local:-} ]] || ip -n "$name" -4 route replace default dev "$iface"
    [[ -z ${ifconfig_ipv6_local:-} ]] || ip -n "$name" -6 route replace default dev "$iface"

    # DNS: the old form (dhcp-option DNS/DNS6/DOMAIN/DOMAIN-SEARCH in foreign_option_N) and the --dns form of
    # OpenVPN ≥ 2.6 (dns_server_N_address_M, dns_search_domain_N); only well-formed values are written
    for (( i = 1; ; i++ )); do
        v=foreign_option_$i
        [[ -n ${!v:-} ]] || break
        read -r _ n d <<<"${!v}"
        case $n in
            DNS|DNS6)             servers+=("$d") ;;
            DOMAIN|DOMAIN-SEARCH) search+=("$d") ;;
        esac
    done
    for v in $(compgen -A variable dns_server_ | sort -V); do
        [[ $v =~ ^dns_server_[0-9]+_address_[0-9]+$ ]] && servers+=("${!v}")
    done
    for v in $(compgen -A variable dns_search_domain_ | sort -V); do
        search+=("${!v}")
    done
    # OpenVPN 2.6 also passes pushed --dns values in the old form: resolv_write keeps each value once
    resolv_write "$name" "DNS from the OpenVPN server of $name" "${servers[*]}" "${search[*]}" ||
        warn "the server of $name pushed no DNS server – names will not resolve in the tunnel"

    ready
    health_write "$name" ok "connected since $(printf '%(%H:%M)T')"
}

