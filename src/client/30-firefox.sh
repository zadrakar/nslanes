# --- Firefox -------------------------------------------------------------------------------------------------
ff_root() {
    local d
    for d in "${XDG_CONFIG_HOME:-$HOME/.config}/mozilla/firefox" "$HOME/.mozilla/firefox"; do
        if [[ -f $d/profiles.ini ]]; then
            echo "$d"
            return 0
        fi
    done
    return 1
}

# ff_profile_dir NAME – the directory of a profile from profiles.ini (empty when it does not exist)
ff_profile_dir() {
    local root
    root=$(ff_root) || return 0
    awk -F= -v want="$1" -v root="$root" '
        function flush() {
            if (!found && name == want && path != "") { print (rel ? root "/" path : path); found = 1 }
            name = path = ""; rel = 1
        }
        BEGIN               { rel = 1 }
        /^\[/               { flush(); next }
        $1 == "Name"        { name = substr($0, 6) }
        $1 == "Path"        { path = substr($0, 6) }
        $1 == "IsRelative"  { rel = ($2 == 1) }
        END                 { flush() }' "$root/profiles.ini"
}

# ff_profile_arg ARGS... – what the arguments say about the profile: "name NAME", "path PATH", "other" (the
# profile manager, or -P without a name) or nothing (no profile argument)
ff_profile_arg() {
    local a
    while (( $# )); do
        a=$1
        shift
        case ${a,,} in
            -p|--p)
                if (( $# )) && [[ $1 != -* ]]; then echo "name $1"; else echo other; fi
                return 0 ;;
            -profile|--profile)
                if (( $# )); then echo "path $1"; else echo other; fi
                return 0 ;;
            --profile=*|-profile=*)
                echo "path ${a#*=}"; return 0 ;;
            -profilemanager|--profilemanager)
                echo other; return 0 ;;
        esac
    done
}

# Preferences of nslanes' own profile in user.js (Firefox reads it at every start):
# - widget.disable-workspace-management: otherwise Firefox restores the window to the workspace where it was
#   last – when you are on another one, the window only flashes and disappears.
ff_userjs() {
    local f=$1/user.js line='user_pref("widget.disable-workspace-management", true);'
    grep -qxF -- "$line" "$f" 2>/dev/null || printf '%s\n' "$line" >>"$f"
}

# ff_guard DIR LABEL – a profile can run only once: another "firefox -P X" would only open a window in the
# instance already running, which may be in another tunnel or outside of any.
ff_guard() {
    local dir label=$2 sig pid where running
    dir=$(readlink -f -- "$1") || return 0        # as /proc shows it, also when a symlink leads there
    sig=$(readlink -- "$dir/lock") || return 0    # not running
    pid=${sig##*[:+]}                             # lock -> "IP:+PID"
    if [[ $pid =~ ^[0-9]+$ && -n $(find "/proc/$pid/fd" -lname "$dir/*" -print -quit 2>/dev/null) ]]; then
        where=$(ip netns identify "$pid" 2>/dev/null) || where="?"
        if [[ $where == "$tunnel" ]]; then        # the same tunnel: a new window opens in it
            running=$(tr '\0' '\n' <"/proc/$pid/environ" 2>/dev/null | sed -n 's/^NSLANES_IP=//p') || running=
            [[ $running != "$family" ]] || return 0
            die "Firefox with $label already runs in $tunnel $(ip_desc "$running"). A new window" \
                "would open in it, $(ip_desc "$family") would not apply. Close it, a profile can run only once."
        fi
        case $where in
            '')  where="outside any tunnel" ;;
            '?') where="(PID $pid)" ;;
            *)   where="in the tunnel $where" ;;
        esac
        die "Firefox with $label already runs $where. Close it, a profile can run only once."
    fi
    rm -f -- "$dir/lock"                          # left over from a crash
}

# ff_prepare ARGS... – checks the profile Firefox will use; when the arguments name none, nslanes' own one
# (created when missing) and ff_add=(-P PROFILE)
ff_add=()
ff_prepare() {
    local kind value dir
    read -r kind value <<<"$(ff_profile_arg "$@")"
    case $kind in
        other)
            return 0 ;;    # the profile manager decides; nothing to check
        name)
            dir=$(ff_profile_dir "$value")
            [[ -z $dir ]] || ff_guard "$dir" "the profile \"$value\""    # an unknown one: Firefox says so
            return 0 ;;
        path)
            dir=$(readlink -f -- "$value") || return 0
            [[ ! -d $dir ]] || ff_guard "$dir" "the profile $value"
            return 0 ;;
    esac
    dir=$(ff_profile_dir "$ff_profile")
    if [[ -z $dir ]]; then
        [[ $ff_profile == nslanes ]] ||
            die "the Firefox profile \"$ff_profile\" (NSLANES_FIREFOX_PROFILE) does not exist"
        echo "nslanes: creating the Firefox profile \"$ff_profile\"" >&2
        firefox -CreateProfile "$ff_profile" >/dev/null 2>&1 || die "cannot create the Firefox profile \"$ff_profile\""
        dir=$(ff_profile_dir "$ff_profile")
        [[ -n $dir ]] || die "the Firefox profile \"$ff_profile\" is not there after creating it"
    fi
    [[ $ff_profile != nslanes ]] || ff_userjs "$dir"
    ff_guard "$dir" "the profile \"$ff_profile\""
    ff_add=(-P "$ff_profile")
}

ip_desc() {
    case $1 in
        4) echo "with IPv4 only" ;;
        6) echo "with IPv6 only" ;;
        *) echo "with both IPv4 and IPv6" ;;
    esac
}

