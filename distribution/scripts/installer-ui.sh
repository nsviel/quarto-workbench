# SPDX-License-Identifier: GPL-3.0-or-later
# Copied from Organide distribution/scripts/installer-ui.sh.
# Terminal presentation from Desktop QS lib/installer-ui.sh.
# Terminal primitives adapted from Dotfiles lib/ui.sh.
# Columns of the layout: the terminal width, within 40 and 72.
ui_width() {
    local rows columns
    read -r rows columns <<< "$(stty size <&2 2>/dev/null)" || :
    [[ $columns =~ ^[1-9][0-9]*$ ]] || columns=${COLUMNS:-80}
    [[ $columns =~ ^[1-9][0-9]*$ ]] || columns=80
    (( columns > 72 )) && columns=72
    (( columns < 40 )) && columns=40
    ui_columns=$columns
}

# Choose colors and glyphs for the terminal. ui_prepare also obtains the width.
ui_setup() {
    local truecolor=''
    ui_utf8=1 ui_style_accent='' ui_style_rule='' ui_style_muted='' ui_style_ok='' ui_style_warn='' ui_style_error=''
    [[ ${LC_ALL:-${LC_CTYPE:-${LANG:-}}} == *[Uu][Tt][Ff]-8* || ${LC_ALL:-${LC_CTYPE:-${LANG:-}}} == *[Uu][Tt][Ff]8* ]] || ui_utf8=0
    [[ ${TERM:-} != dumb ]] || ui_utf8=0
    if [[ -t 1 && ! ${NO_COLOR+x} && ${TERM:-} != dumb ]]; then
        case ${COLORTERM:-}:${TERM:-} in
            [Tt][Rr][Uu][Ee][Cc][Oo][Ll][Oo][Rr]:*|24bit:*|*:*'-direct'|*:*'-truecolor') truecolor=1 ;;
        esac
        ui_style_rule=90 ui_style_accent=94 ui_style_muted=90 ui_style_ok=92 ui_style_warn=33 ui_style_error=31
        if [[ $truecolor ]]; then
            ui_style_accent='38;2;134;185;218' ui_style_muted='38;2;156;163;175' ui_style_rule='38;2;75;85;99'
            ui_style_ok='38;2;52;211;153' ui_style_warn='38;2;250;204;21' ui_style_error='38;2;248;113;113'
        fi
    fi
}

ui_prepare() {
    [[ ${ui_prepared:-} ]] || { ui_setup; ui_prepared=1; }
    [[ ${ui_columns:-} ]] || ui_width
}

# ui_paint VARIABLE STYLE TEXT: TEXT in a style (accent, muted, rule, ok, warn, error), plain without color.
ui_paint() {
    local -n _ui_out=$1
    local code=''
    case $2 in
        rule) code=$ui_style_rule ;; muted) code=$ui_style_muted ;; ok) code=$ui_style_ok ;;
        warn) code=$ui_style_warn ;; error) code=$ui_style_error ;; accent) code=$ui_style_accent ;;
    esac
    if [[ $code ]]; then _ui_out=$'\033'"[${code}m$3"$'\033[0m'; else _ui_out=$3; fi
}

# Only printable text reaches the terminal: one physical row per item, no escape sequence from a tool or a hostname.
ui_clean() {
    local -n _ui_out=$1
    _ui_out=${2//[$'\001'-$'\037\177']/ }
}

# ui_fit WIDTH VARIABLE TEXT: TEXT cut to WIDTH columns, with an ellipsis.
ui_fit() {
    local -n _ui_out=$2
    local width=$1 text=$3
    if (( width <= 0 )); then
        _ui_out=''
    elif (( ${#text} > width )); then
        if (( ui_utf8 )); then _ui_out=${text:0:width-1}…; else _ui_out=${text:0:width-3}...; fi
    else
        _ui_out=$text
    fi
}

# ui_wrap WIDTH TEXT: ui_lines receives TEXT cut at spaces into rows of at most WIDTH columns. Nothing is dropped:
# a word longer than a row (a fingerprint, a path) is split, never shortened.
ui_wrap() {
    local width=$1 word line=''
    local -a words
    ui_clean line "$2"
    read -ra words <<< "$line"
    ui_lines=() line=''
    for word in "${words[@]}"; do
        while (( ${#word} > width )); do
            [[ ! $line ]] || { ui_lines+=("$line"); line=''; }
            ui_lines+=("${word:0:width}")
            word=${word:width}
        done
        if [[ $line && $(( ${#line} + ${#word} + 1 )) -gt $width ]]; then ui_lines+=("$line"); line=''; fi
        line+=${line:+ }$word
    done
    [[ ! $line ]] && (( ${#ui_lines[@]} )) || ui_lines+=("$line")
}

# ui_block TEXT [MARK [STYLE [PAINT]]]: wrapped text in the text column; the first row carries MARK in STYLE, the
# next ones align under the text. PAINT, when given, is the style of the text itself.
ui_block() {
    local text=$1 mark=${2:-} style=${3:-} paint=${4:-} row marker='' first=1 pad='  ' lead
    ui_prepare
    [[ ! $mark ]] || pad='    '
    ui_wrap $((ui_columns - 1 - ${#pad} - 1)) "$text"
    for row in "${ui_lines[@]}"; do
        lead=$pad
        if (( first )) && [[ $mark ]]; then ui_paint marker "$style" "$mark"; lead="  $marker "; fi
        first=0
        [[ ! $paint ]] || ui_paint row "$paint" "$row"
        printf '%s%s\n' "$lead" "$row"
    done
}

# ui_cell VARIABLE LEFT RIGHT: the text of one row, LEFT and RIGHT on the two edges of the cell, as exactly ui_columns - 1
# columns (cell margin included). The caller adds the gutter and the style.
ui_cell() {
    local -n _ui_out=$1
    local left right gap inner=$((ui_columns - 3))
    ui_clean left "$2"
    ui_clean right "$3"
    ui_fit "$inner" right "$right"
    ui_fit $(( inner - ${#right} - (${#right} ? 2 : 0) )) left "$left"
    gap=$(( inner - ${#left} - ${#right} ))
    printf -v _ui_out ' %s%*s%s ' "$left" "$gap" '' "$right"
}

# ui_rule_line VARIABLE: a muted separator as wide as the cell; ui_rule prints it.
ui_rule_line() {
    local -n _ui_out=$1
    local line
    printf -v line '%*s' $((ui_columns - 1)) ''
    if (( ui_utf8 )); then line=${line// /╌}; else line=${line// /-}; fi
    ui_paint line rule "$line"
    _ui_out=" $line"
}
ui_rule() {
    local rule
    ui_prepare
    ui_rule_line rule
    printf '%s\n' "$rule"
}

# ui_title TITLE [CONTEXT]: the heading of a screen.
ui_title() {
    local title
    ui_prepare
    ui_width   # a screen starts at the width the terminal has now
    ui_clean title "$1"
    ui_paint title accent "$title"
    printf '\n  %s\n' "$title"
    [[ ! ${2:-} ]] || ui_block "$2" '' '' muted
    ui_rule
}

# ui_row LABEL VALUE [STYLE]: label on the left, value on the right edge.
ui_row() {
    local cell value=${2:-} style=${3:-}
    ui_prepare
    ui_cell cell "$1" "$value"
    if [[ $style ]]; then
        local painted
        ui_paint painted "$style" "$value"
        cell=${cell%"$value "}$painted' '
    fi
    printf ' %s\n' "$cell"
}

# ui_verdict VERDICT TEXT: a result with its symbol; VERDICT is ok, warning, unknown or error.
ui_verdict() {
    local symbol style
    ui_prepare
    case $1 in
        ok) symbol='✓' style=ok ;; warning) symbol='!' style=warn ;; error) symbol='✗' style=error ;;
        *) symbol='?' style=muted ;;
    esac
    (( ui_utf8 )) || case $1 in ok) symbol=+ ;; error) symbol=x ;; esac
    ui_block "$2" "$symbol" "$style"
}
