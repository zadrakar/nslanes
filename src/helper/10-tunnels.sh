# --- settings ------------------------------------------------------------------------------------------------
# /etc/nslanes/nslanes.conf: KEY=value lines, read (never sourced); unknown keys are ignored.
exclusive=() port_base=1081 settings_bad=''
read_settings() {
    local line key value
    [[ -r $settings_file ]] || return 0
    while IFS= read -r line || [[ -n $line ]]; do
        line=${line%%#*}
        [[ $line =~ ^[[:space:]]*([A-Z_]+)[[:space:]]*=[[:space:]]*(.*[^[:space:]]|)[[:space:]]*$ ]] || continue
        key=${BASH_REMATCH[1]} value=${BASH_REMATCH[2]}
        if [[ $value =~ ^\"(.*)\"$ || $value =~ ^\'(.*)\'$ ]]; then
            value=${BASH_REMATCH[1]}
        fi
        case $key in
            EXCLUSIVE)
                read -ra exclusive <<<"$value"
                local p
                for p in "${exclusive[@]}"; do
                    [[ $p =~ ^[a-z0-9][a-z0-9-]*$ ]] || die "$settings_file: invalid prefix in EXCLUSIVE: $p"
                    # a tunnel belongs to one group
                    [[ " ${exclusive[*]}" != *" $p-"* ]] || die "$settings_file: EXCLUSIVE has $p and a longer prefix that starts with $p-: keep one"
                done
                ;;
            PROXY_PORT_BASE)
                [[ $value =~ ^[0-9]{1,5}$ ]] && (( 10#$value >= 1 && 10#$value <= 65417 )) ||
                    die "$settings_file: PROXY_PORT_BASE must be a port between 1 and 65417"
                port_base=$((10#$value))
                ;;
        esac
    done <"$settings_file"
}

# --- tunnels -------------------------------------------------------------------------------------------------
# tunnel_files NAME – its configurations; tunnel_type NAME – wg (NAME.conf), ovpn (NAME.ovpn),
# link (NAME.link, a network port), conflict (more than one of them: refused) or nothing
tunnel_files() {
    local ext
    for ext in conf ovpn link; do
        [[ ! -f $conf_dir/$1.$ext ]] || echo "$1.$ext"
    done
}
tunnel_type() {
    local files
    files=$(tunnel_files "$1")
    case $files in
        '')          ;;
        *$'\n'*)     echo conflict ;;
        *.conf)      echo wg ;;
        *.ovpn)      echo ovpn ;;
        *.link)      echo link ;;
    esac
}

# configurations whose name cannot be a tunnel's: "! FILE"
unused_files() {
    local f n
    for f in "$conf_dir"/*.conf "$conf_dir"/*.ovpn "$conf_dir"/*.link; do
        n=${f##*/}
        [[ ! -f $f || ${n%.*} =~ $name_re ]] || printf '! %s\n' "$(printable "$n")"
    done
}
# "NAME TYPE" per configured tunnel, sorted; "NAME link share" for a network port the main network uses while the tunnel
# is down (SHARE=yes)
tunnels() {
    local f n t
    local -A seen=()
    for f in "$conf_dir"/*.conf "$conf_dir"/*.ovpn "$conf_dir"/*.link; do
        [[ -f $f ]] || continue
        n=${f##*/}
        n=${n%.*}
        [[ $n =~ $name_re && -z ${seen[$n]:-} ]] || continue
        seen[$n]=1
        t=$(tunnel_type "$n")
        [[ $t != link ]] || ! link_shared "$n" || t+=' share'
        echo "$n $t"
    done | sort
}
tunnel_names() { tunnels | cut -d' ' -f1; }

check_name() {
    [[ -n $(tunnel_names) ]] || die "there are no tunnels yet – run nslanes to see how to add one"
    [[ $1 =~ $name_re ]] || die "unknown tunnel '$1' (available: $(tunnel_names | xargs))"
    case $(tunnel_type "$1") in
        wg|ovpn|link) ;;
        conflict) die "tunnel $1 has several configurations in $conf_dir ($(tunnel_files "$1" | xargs)) – keep one of them" ;;
        *)        die "unknown tunnel '$1' (available: $(tunnel_names | xargs))" ;;
    esac
}

# The exclusive group of a tunnel (the prefix from EXCLUSIVE it starts with), or nothing
group_of() {
    local p
    for p in "${exclusive[@]}"; do
        if [[ $1 == "$p"-* ]]; then
            echo "$p"
            return 0
        fi
    done
}

