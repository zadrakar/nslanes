# SPDX-License-Identifier: MIT
# bash completion for nslanes: the options and what follows them, the tunnel name, then the command and its own arguments

_nslanes() {
    local cur=${COMP_WORDS[COMP_CWORD]} i=1 option=${COMP_WORDS[1]-} words=''
    if (( COMP_CWORD > 1 )); then
        case $option in
            --start|--stop|--permanent|--proxy|--port|--status|--list|--version)
                case $option:$COMP_CWORD in
                    --stop:2)                         words="-y $(nslanes --list 2>/dev/null)" ;;
                    --stop:3)                         [[ ${COMP_WORDS[2]} != -y ]] || words=$(nslanes --list 2>/dev/null) ;;
                    --start:2|--permanent:2|--proxy:2) words=$(nslanes --list 2>/dev/null) ;;
                    --permanent:3|--proxy:3)          words='on off' ;;
                    --port:2)                         words=$(nslanes --port 2>/dev/null | cut -d' ' -f1) ;;
                    --port:3)                         words='keep share' ;;
                esac
                mapfile -t COMPREPLY < <(compgen -W "$words" -- "$cur")
                return 0 ;;
        esac
    fi
    while (( i < COMP_CWORD )) && [[ ${COMP_WORDS[i]} == -* ]]; do
        (( i++ ))
    done
    if (( COMP_CWORD == i )); then
        if [[ $cur == -* ]]; then
            words='-4 -6 --ipv4 --ipv6 --help'
            (( COMP_CWORD == 1 )) && words+=' --status --start --stop --permanent --proxy --port --list --version'
        else
            words=$(nslanes --list 2>/dev/null)
        fi
        mapfile -t COMPREPLY < <(compgen -W "$words" -- "$cur")
    elif declare -F _command_offset >/dev/null; then
        _command_offset $(( i + 1 ))
    else
        mapfile -t COMPREPLY < <(compgen -c -- "$cur")
    fi
}
complete -F _nslanes nslanes
