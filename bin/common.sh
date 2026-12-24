# Shared by install and bin/quarto-workbench, which set `repo` first.
# Paths follow the XDG Base Directory specification: an unset or relative variable is ignored.
xdg_base() {
    local value=${!1:-}
    if [[ $value == /* ]]; then printf '%s' "$value"; else printf '%s/%s' "$HOME" "$2"; fi
}
config_dir=$(xdg_base XDG_CONFIG_HOME .config)/quarto-workbench
state_dir=$(xdg_base XDG_STATE_HOME .local/state)/quarto-workbench
cache_dir=$(xdg_base XDG_CACHE_HOME .cache)/quarto-workbench
data_home=$(xdg_base XDG_DATA_HOME .local/share)
plugins_dir=$data_home/quarto-workbench/plugins
quickshell_binary=/usr/bin/quickshell
q2_version=2.0.54

find_q2() {
    command -v q2 2>/dev/null || { [[ -x $HOME/.local/bin/q2 ]] && printf '%s\n' "$HOME/.local/bin/q2"; }
}

# Plugin sources and the Qt they are built against. Contents are hashed: checkouts keep timestamps.
plugins_identity() (
    set -o pipefail
    local dependencies digest name arrow library rest
    dependencies=$(LC_ALL=C ldd "$quickshell_binary") || exit 1
    [[ $dependencies != *'not found'* ]] || exit 1
    digest=$(
        cd -- "$repo/plugins" || exit 1
        find . -type f -print0 | LC_ALL=C sort -z | xargs -0 -r sha256sum &&
        sha256sum -- "$quickshell_binary" &&
        while read -r name arrow library rest; do
            if [[ $name == libQt6* && $arrow == '=>' && $library == /* ]]; then
                stat -Lc '%n %s %y' -- "$library" || exit 1
            fi
        done <<< "$dependencies"
    ) || exit 1
    printf '%s\n' "$digest" | sha256sum | cut -d ' ' -f 1
)

plugins_present() {
    [[ -s $1/qml/Dotfiles/Workbench/qmldir && -s $1/qml/Dotfiles/Workbench/libdotfiles-workbench.so &&
       -s $1/qml/QMLTermWidget/qmldir && -s $1/qml/QMLTermWidget/libqmltermwidget.so &&
       -d $1/qml/QMLTermWidget/kb-layouts ]]
}

# The build matching the current sources and Qt.
plugins_current() {
    local identity
    identity=$(plugins_identity) || return 1
    plugins_present "$plugins_dir/$identity" && printf '%s\n' "$plugins_dir/$identity"
}

# QML import path of a build. QMLTermWidget reads its layouts and colour schemes from the first
# root that has schemes: that root is made of the build's layouts and the palette of this repository.
plugins_import_path() {
    local build=$1 palette=$repo/src/core/terminal/imports/QMLTermWidget/color-schemes
    local links=$1/terminal-resources/QMLTermWidget
    if [[ ! -d $links/kb-layouts || $(readlink -- "$links/color-schemes" 2>/dev/null) != "$palette" ]]; then
        source "$repo/src/core/terminal/imports.sh"
        terminal_resource_import "$palette" "$build/qml" "$build/terminal-resources" || return 1
    fi
    printf '%s:%s\n' "$build/terminal-resources" "$build/qml"
}
