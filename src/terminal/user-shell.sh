# The shell of a terminal tab, interactive: $SHELL, else the login shell of the account, else
# /bin/sh. Run by TerminalSession.qml with /bin/sh.
usable() {
    case $1 in
        */nologin | */false) return 1 ;;    # accounts that are not meant to open a shell
        /*) [ -f "$1" ] && [ -x "$1" ] ;;
        *) return 1 ;;
    esac
}
# Read from the environment: bash, as sh, makes up a SHELL of its own when there is none.
shell=$(printenv SHELL)
usable "$shell" || shell=$(getent passwd "$(id -u)" | cut -d : -f 7)
usable "$shell" || shell=/bin/sh
export SHELL="$shell"
exec "$shell" -i
