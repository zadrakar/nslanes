# --- text ----------------------------------------------------------------------------------------------------
# Outside a UTF-8 locale (ssh without LANG) only ASCII: the terminal may not know the rest, and column(1) would print
# "—" (none) as \xe2\x80\x94
none=— sign_ok=✔ sign_warn='!' sign_bad=✖ sign_sel=❯ dots=… utf8=1
if [[ $(locale charmap 2>/dev/null) != UTF-8 ]]; then
    none=- sign_ok=+ sign_bad=x sign_sel='>' dots=... utf8=
fi

# printable TEXT – text nslanes did not write itself (names of programs, what a server or a web page said) without
# control characters: they could move the cursor or worse. By the locale (the helper's one knows only bytes).
printable() { printf '%s' "${1//[![:print:]]/?}"; }

# to_plain TEXT – sets plain to the text in the characters the terminal knows
plain=''
to_plain() {
    plain=$1
    if [[ -z $utf8 ]]; then
        plain=${plain//–/-} plain=${plain//—/-} plain=${plain//·/-} plain=${plain//…/...}
        plain=${plain//↑↓/up/down} plain=${plain//→/right} plain=${plain//←/left}
    fi
    plain=${plain//[![:print:]]/?}
}

# fit WIDTH TEXT – sets fitted to the text in exactly WIDTH characters: cut with "…" at the end, or filled with spaces
fitted=''
fit() {
    local w=$1
    fitted=$2
    if (( ${#fitted} > w )); then
        fitted=${fitted:0:$(( w > ${#dots} ? w - ${#dots} : 0 ))}$dots
        fitted=${fitted:0:w}
    fi
    # by characters: printf's own width counts bytes
    printf -v fitted '%s%*s' "$fitted" $(( w - ${#fitted} )) ''
}

# fold WIDTH TEXT – sets lines to the text in pieces of at most WIDTH characters, broken at spaces where possible
lines=()
fold() {
    local w=$1 rest=$2 i
    lines=()
    while (( ${#rest} > w )); do
        for (( i = w; i > w / 2; i-- )); do [[ ${rest:i:1} != ' ' ]] || break; done
        (( i > w / 2 )) || i=$w
        lines+=("${rest:0:i}")
        rest=${rest:i}
        rest=${rest# }
    done
    lines+=("$rest")
}
