# port_cmd TUNNEL share|keep – who has a network port while its tunnel is down. Root only: an administrator decides
# (sudo with a password, not the group's rule), because a shared port lets the network manager configure whatever
# is plugged in. keep: SHARE=no, and NetworkManager leaves the port alone – its entry in nm_conf, which nslanes
# keeps (+=, so other files' lists stay). share: SHARE=yes, and the entry goes. Only NetworkManager is configured
# here; for systemd-networkd it says what is left to do.
nm_conf=/etc/NetworkManager/conf.d/90-nslanes.conf
port_cmd() {
    local name=$1 mode=$2
    [[ $mode == @(share|keep) ]] || die "usage: nslanes-helper port TUNNEL share|keep"
    check_name "$name"
    [[ $(tunnel_type "$name") == link ]] || die "$name is not a network port (TUNNEL.link)"
    lock "$name"
    check_name "$name"
    shared_lock
    port_plan "$name" "$mode"
    port_apply "$name" "$mode"
    shared_unlock
    unlock
    port_say "$name" "$mode"
}

# port_plan TUNNEL share|keep|release [FILE LABEL] – which port it is and the list for NetworkManager afterwards; a
# file with more than that list in it stops everything here, before anything changes. release: the tunnel is being
# removed, its port leaves the list. With both locks held, up to port_apply.
port_dev='' port_mac='' port_spec='' port_list=() port_had='' port_soft=''
port_plan() {
    local name=$1 mode=$2 d v line n=0 w other='' specs=() words=() comment_re='^[[:space:]]*(#.*)?$'
    link_read "$name" "${@:3}"
    port_dev='' port_mac='' port_list=() port_had=''
    # the port as it is now: in the main network, or in the tunnel (recorded at its start)
    if [[ -n $link_dev ]]; then
        port_spec=interface-name:$link_dev port_dev=$link_dev
        port_mac=$(link_mac_of "$port_dev")
    else
        port_spec=mac:$link_mac port_mac=$link_mac
        for d in /sys/class/net/*; do
            [[ -e $d/device ]] || continue
            [[ $(<"$d/address") == "$port_mac" || $(link_mac_of "${d##*/}") == "$port_mac" ]] && port_dev=${d##*/}
        done
    fi
    if [[ ( -z $port_mac || -z $port_dev ) && -r $tmp_dir/$name.port ]] && read -r d v _ <"$tmp_dir/$name.port"; then
        port_dev=${port_dev:-$d} port_mac=${port_mac:-$v}
    fi
    # the same port by its other name: share and release remove both entries
    if [[ -n $link_dev && -n $port_mac ]]; then other=mac:$port_mac
    elif [[ -n $link_mac && -n $port_dev ]]; then other=interface-name:$port_dev; fi

    [[ -d /etc/NetworkManager ]] || return 0
    if [[ -e $nm_conf ]]; then
        port_had=1
        while IFS= read -r line || [[ -n $line ]]; do
            n=$(( n + 1 ))
            [[ $line =~ $comment_re || $line =~ ^[[:space:]]*\[keyfile\][[:space:]]*$ ]] && continue
            [[ $line =~ ^[[:space:]]*unmanaged-devices[[:space:]]*\+?=(.*)$ ]] ||
                die "$nm_conf, line $n: more than the list of ports nslanes keeps there – move the rest to a file of your own"
            IFS=';,' read -ra words <<<"${BASH_REMATCH[1]}"
            for w in "${words[@]}"; do
                w=${w#"${w%%[![:space:]]*}"} w=${w%"${w##*[![:space:]]}"}
                [[ -n $w ]] && specs+=("$w")
            done
        done <"$nm_conf"
    fi
    for w in "${specs[@]}"; do
        [[ ${w,,} == "${port_spec,,}" || ( -n $other && $mode != keep && ${w,,} == "${other,,}" ) ]] || port_list+=("$w")
    done
    [[ $mode != keep ]] || port_list+=("$port_spec")
}

# replace FILE MODE TEXT – a new file in its place, never a half-written one (a full disk)
replace() {
    local tmp=${1%/*}/.${1##*/}.tmp
    (umask 077; printf '%s' "$3" >"$tmp") && chmod "$2" "$tmp" && mv -fT "$tmp" "$1" || die "$1 cannot be written"
}

# port_apply TUNNEL share|keep|release – SHARE= in the tunnel's configuration (not for release) and the list
port_apply() {
    local name=$1 mode=$2 conf=$conf_dir/$1.link line v c out='' had='' state n
    if [[ $mode != release ]]; then
        # the first SHARE= line, with its comment, or a new one at the end
        if [[ $mode == share ]]; then v=yes; else v=no; fi
        while IFS= read -r line || [[ -n $line ]]; do
            if [[ $line =~ ^[[:space:]]*SHARE[[:space:]]*= ]]; then
                [[ -z $had ]] || continue
                had=1 c=
                [[ $line != *'#'* ]] || c="    #${line#*#}"
                line="SHARE=$v$c"
            fi
            out+=$line$'\n'
        done <"$conf"
        [[ -n $had ]] || out+="SHARE=$v"$'\n'
        replace "$conf" 0600 "$out"
    fi

    [[ -d /etc/NetworkManager ]] || return 0
    if (( ${#port_list[@]} )); then
        install -d -m 0755 "${nm_conf%/*}"
        out='# nslanes: network ports NetworkManager leaves to nslanes tunnels (nslanes --port TUNNEL keep|share)'
        out+=$'\n[keyfile]\n'"unmanaged-devices+=$(IFS=';'; echo "${port_list[*]}")"$'\n'
        replace "$nm_conf" 0644 "$out"
    else
        [[ -n $port_had || $mode != release ]] || return 0
        rm -f -- "${nm_conf:?}"
    fi
    nm_running || return 0
    if [[ $mode == keep && -n $port_dev && -e /sys/class/net/$port_dev ]]; then
        # connected or connecting: NetworkManager lets go of it first, with its addresses, routes and DNS
        state=$(timeout 5 nmcli -t -g GENERAL.STATE device show "$port_dev" 2>/dev/null) || state=
        [[ -z $state || $state =~ ^(10|20|30)\  ]] || timeout 20 nmcli device disconnect "$port_dev" >/dev/null || true
    fi
    if ! timeout 20 nmcli general reload conf; then
        v="NetworkManager did not reload its configuration – sudo systemctl reload NetworkManager"
        # add and remove have done their work by now
        [[ -z $port_soft ]] || { warn "$v"; return 0; }
        die "$v"
    fi
    [[ -n $port_dev && -e /sys/class/net/$port_dev ]] || return 0
    if [[ $mode != keep ]]; then
        timeout 5 nmcli device set "$port_dev" autoconnect yes 2>/dev/null || true
    else
        for (( n = 0; n < 50; n++ )); do
            state=$(timeout 5 nmcli -t -g GENERAL.STATE device show "$port_dev" 2>/dev/null) || state=
            [[ -n $state && $state != 10* ]] || break
            sleep 0.1
        done
    fi
}

# port_others TUNNEL – the other tunnels on the port of port_plan that are not shared
port_others() {
    local o v od om os
    while read -r o _; do
        [[ $o != "$1" ]] || continue
        v=$( (link_read "$o"; echo "$link_dev|$link_mac|$link_share") 2>/dev/null ) || continue
        IFS='|' read -r od om os <<<"$v"
        [[ -z $os ]] || continue
        [[ ( -n $od && $od == "$port_dev" ) || ( -n $om && $om == "$port_mac" ) ]] || continue
        echo "$o"
    done < <(tunnels | awk '$2 == "link"')
}

port_say() {
    local name=$1 mode=$2 o nm=''
    [[ ! -d /etc/NetworkManager ]] || nm=1
    if [[ $mode == keep ]]; then
        echo "$name: the port ${port_dev:-${port_spec#*:}} is for nslanes only – SHARE=no${nm:+, NetworkManager leaves it alone ($nm_conf)}"
        ! systemctl -q is-active systemd-networkd 2>/dev/null ||
            echo "systemd-networkd runs too: if one of its .network files matches the port, add one that leaves it alone ([Link] Unmanaged=yes, README)"
    else
        echo "$name: the port ${port_dev:-${port_spec#*:}} is shared – SHARE=yes${nm:+, NetworkManager uses it while no tunnel has it}, $name takes it when it starts"
        # a tunnel on the same port that is not shared refuses the port while the main network has it
        for o in $(port_others "$name"); do
            echo "$o uses the same port without SHARE=yes: it refuses the port while the main network has it"
        done
    fi
}

