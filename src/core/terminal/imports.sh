# QMLTermWidget takes both resource paths from the first import root with color schemes.
# Build that resource root in the cache from the active backend and the checked-in palette.
terminal_resource_import() {
    local palette=$1 import_path=$2 destination=$3 backend='' root candidate system_qml
    local -a import_roots=()
    IFS=: read -r -a import_roots <<< "$import_path"
    for root in "${import_roots[@]}"; do
        [[ $root ]] || continue
        candidate=$root/QMLTermWidget
        if [[ -r $candidate/qmldir && -d $candidate/kb-layouts ]]; then
            backend=$candidate
            break
        fi
    done
    if [[ ! $backend ]]; then
        system_qml=$(qmake6 -query QT_INSTALL_QML) || return 1
        [[ $system_qml == /* ]] || return 1
        backend=$system_qml/QMLTermWidget
    fi
    [[ -r $backend/qmldir && -d $backend/kb-layouts && -d $palette ]] || return 1
    backend=$(realpath -e -- "$backend") || return 1
    palette=$(realpath -e -- "$palette") || return 1
    ( umask 077 && mkdir -p -- "$destination/QMLTermWidget" ) &&
        ln -sfnT -- "$backend/kb-layouts" "$destination/QMLTermWidget/kb-layouts" &&
        ln -sfnT -- "$palette" "$destination/QMLTermWidget/color-schemes"
}
