#!/usr/bin/env bash
# Installation into an empty account: first run, second run, migration, refusals.
# Needs the system packages and network (qmltermwidget sources), or for offline runs:
#   QWB_TEST_DOWNLOADS=<dir with qmltermwidget-*.tar.gz>
set -euo pipefail
repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
tmp=$(mktemp -d /tmp/qwb-install.XXXXXX)
trap 'rm -rf -- "$tmp"' EXIT
unset DISPLAY WAYLAND_DISPLAY HYPRLAND_INSTANCE_SIGNATURE QML_IMPORT_PATH QML2_IMPORT_PATH
export HOME=$tmp/home XDG_RUNTIME_DIR=$tmp/run XDG_CONFIG_HOME=$tmp/config
export XDG_STATE_HOME=$tmp/state XDG_DATA_HOME=$tmp/data XDG_CACHE_HOME=$tmp/cache
mkdir -m 700 -- "$HOME" "$XDG_RUNTIME_DIR"
fail() { printf 'FAIL: %s\n' "$1" >&2; [[ ! -f $tmp/log ]] || cat "$tmp/log" >&2; exit 1; }
run() { "$repo/install" > "$tmp/log" 2>&1; }

if [[ ${QWB_TEST_DOWNLOADS:-} ]]; then
    mkdir -p "$XDG_CACHE_HOME/quarto-workbench/downloads"
    cp -- "$QWB_TEST_DOWNLOADS"/qmltermwidget-*.tar.gz "$XDG_CACHE_HOME/quarto-workbench/downloads/"
fi

# Data left by the Workbench of the dotfiles.
old=$XDG_STATE_HOME/dotfiles/quickshell
mkdir -p "$old/workbench/recovery/sub" "$XDG_CONFIG_HOME/dotfiles/ai"
printf '{"course":"/x"}' > "$old/workbench/state.json"
printf 'typed text' > "$old/workbench/recovery/sub/index copy.qmd"
printf '{"favorites":[]}' > "$old/files.json"
printf 'claude' > "$old/ai-provider"
printf '{"a":1}' > "$XDG_CONFIG_HOME/dotfiles/ai/settings.json"
before=$(cd "$tmp" && find state/dotfiles config/dotfiles -type f -print0 | sort -z | xargs -0 sha256sum)

run || fail 'first install'
grep -q 'Plugins: built and loaded' "$tmp/log" || fail 'plugins were not built and loaded'
new=$XDG_STATE_HOME/quarto-workbench/quickshell
cmp "$old/workbench/state.json" "$new/workbench/state.json" || fail 'state not copied'
cmp "$old/workbench/recovery/sub/index copy.qmd" "$new/workbench/recovery/sub/index copy.qmd" || fail 'recovery not copied'
cmp "$old/files.json" "$new/files.json" && cmp "$old/ai-provider" "$new/ai-provider" &&
    cmp "$XDG_CONFIG_HOME/dotfiles/ai/settings.json" "$XDG_CONFIG_HOME/quarto-workbench/ai/settings.json" ||
    fail 'preferences not copied'
[[ $(cd "$tmp" && find state/dotfiles config/dotfiles -type f -print0 | sort -z | xargs -0 sha256sum) == "$before" ]] ||
    fail 'the original data changed'
app=$XDG_DATA_HOME/quarto-workbench
[[ $(readlink "$HOME/.local/bin/quarto-workbench") == "$app/current/bin/quarto-workbench" ]] || fail 'launcher link'
[[ -e $XDG_DATA_HOME/applications/quarto-workbench.desktop ]] || fail 'desktop entry'
"$app/current/install" --check || fail 'check after install'
[[ -z $(find "$app/current/" -lname "$repo/*") ]] || fail 'installed copy links into the sources'

# A second run changes nothing, and never overwrites data that has moved on.
printf '{"course":"/newer"}' > "$new/workbench/state.json"
snapshot() { cd "$tmp" && find home config state data -printf '%p %y %l %T@ %s\n' | sort; }
first=$(snapshot)
run || fail 'second install'
grep -q 'Plugins: up to date' "$tmp/log" || fail 'plugins rebuilt'
[[ $(snapshot) == "$first" ]] || { diff <(printf '%s\n' "$first") <(snapshot) >&2 || :; fail 'second run changed files'; }

# A recovery copy written later by the old Workbench is picked up.
printf 'later' > "$old/workbench/recovery/later.qmd"
run && cmp "$old/workbench/recovery/later.qmd" "$new/workbench/recovery/later.qmd" || fail 'later recovery copy'

# Independent of the sources: installed from a copy that is then removed; repaired from the installed version.
work=$tmp/repo
cp -a -- "$repo" "$work"
printf '\n# relocated\n' >> "$work/share/quarto-workbench.desktop"
"$work/install" > "$tmp/log" 2>&1 || fail 'install from another directory'
rm -rf -- "${work:?}"
"$app/current/install" --check || fail 'check without the sources'
"$app/current/install" > "$tmp/log" 2>&1 || fail 'reinstall from the installed version'

# A build that fails leaves the installed version in use.
cp -a -- "$repo" "$work"
good=$(readlink "$app/current")
plugins=$(ls "$app/plugins")
printf '\n#error broken\n' >> "$work/plugins/workbench/qmdhighlighter.cpp"
if "$work/install" > "$tmp/log" 2>&1; then fail 'a broken plugin installed'; fi
[[ $(readlink "$app/current") == "$good" && $(ls "$app/plugins") == "$plugins" ]] || fail 'failed build changed the installation'
"$app/current/install" --check || fail 'previous version no longer complete'

# A foreign file in the way is left alone.
rm -- "$HOME/.local/bin/quarto-workbench"
printf 'mine' > "$HOME/.local/bin/quarto-workbench"
if run; then fail 'overwrote a foreign file'; fi
[[ $(< "$HOME/.local/bin/quarto-workbench") == mine ]] || fail 'foreign file changed'
rm -- "$HOME/.local/bin/quarto-workbench"

# Missing packages: the command is printed, nothing is elevated or installed.
mkdir "$tmp/stub"
printf '#!/bin/sh\nshift\nprintf "%%s\\n" "$@"\nexit 127\n' > "$tmp/stub/pacman"
printf '#!/bin/sh\ntouch "%s/elevated"\n' "$tmp" > "$tmp/stub/sudo"
chmod +x "$tmp/stub/"*
if PATH=$tmp/stub:$PATH run; then fail 'installed without its packages'; fi
grep -q 'sudo pacman -S --needed quickshell' "$tmp/log" || fail 'no command printed'
[[ ! -e $tmp/elevated && ! -e $HOME/.local/bin/quarto-workbench ]] || fail 'acted without its packages'
printf 'install: ok\n'
