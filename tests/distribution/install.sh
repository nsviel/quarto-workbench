#!/usr/bin/env bash
# Isolated install, idempotence, migration, rollback and launch.
# QWB_TEST_ARCHIVE can supply a release tarball for the fresh installation.
# QWB_TEST_LEGACY can supply an extracted older release for the upgrade.
# Needs the system packages and network (qmltermwidget sources), or for offline runs:
#   QWB_TEST_DOWNLOADS=<dir with qmltermwidget-*.tar.gz>
set -euo pipefail
q2=$(command -v q2)
export LC_ALL=C.UTF-8 QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software
repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)
tmp=$(mktemp -d /tmp/qwb-install.XXXXXX)
trap 'rm -rf -- "$tmp"' EXIT
unset DISPLAY WAYLAND_DISPLAY HYPRLAND_INSTANCE_SIGNATURE QML_IMPORT_PATH QML2_IMPORT_PATH
export HOME=$tmp/home XDG_RUNTIME_DIR=$tmp/run XDG_CONFIG_HOME=$tmp/config
export XDG_STATE_HOME=$tmp/state XDG_DATA_HOME=$tmp/data XDG_CACHE_HOME=$tmp/cache
mkdir -m 700 -- "$HOME" "$XDG_RUNTIME_DIR"
fail() {
    printf 'FAIL: %s\n' "$1" >&2
    [[ ! -f $tmp/log ]] || cat "$tmp/log" >&2
    if [[ -f $XDG_CACHE_HOME/quarto-workbench/install.log ]]; then
        tail -n 20 "$XDG_CACHE_HOME/quarto-workbench/install.log" >&2
    fi
    exit 1
}
if [[ ${QWB_TEST_ARCHIVE:-} ]]; then
    tar -C "$tmp" -xzf "$QWB_TEST_ARCHIVE"
    repo=$tmp/quarto-workbench
fi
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
grep -q 'Native plugins built and validated' "$tmp/log" || fail 'plugins were not built and loaded'
if grep -Eq '^  [x✗] ' "$tmp/log"; then fail 'successful install reported an error'; fi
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
entry=$XDG_DATA_HOME/applications/quarto-workbench.desktop
desktop=$app/current/distribution/desktop/quarto-workbench.desktop
compatibility=$app/current/share/quarto-workbench.desktop
[[ $(readlink "$entry") == "$compatibility" && $entry -ef $desktop ]] || fail 'desktop entry'
[[ -L $compatibility && ! -e $repo/share && ! -e $app/current/distribution/scripts/release.sh ]] ||
    fail 'installed distribution layout'
"$app/current/install" --check || fail 'check after install'
[[ -z $(find "$app/current/" -lname "$repo/*") ]] || fail 'installed copy links into the sources'
desktop_link=$(readlink "$compatibility")
rm -- "$compatibility"
if "$repo/install" --check > "$tmp/log" 2>&1; then fail 'missing desktop link passed verification'; fi
ln -s -- "$desktop_link" "$compatibility"

# A second run changes nothing, and never overwrites data that has moved on.
printf '{"course":"/newer"}' > "$new/workbench/state.json"
snapshot() { cd "$tmp" && find home config state data -printf '%p %y %l %T@ %s\n' | sort; }
first=$(snapshot)
"$repo/install" --check || fail 'check from distribution sources'
[[ $(snapshot) == "$first" ]] || fail 'verification changed installed files or user data'
run || fail 'second install'
grep -q 'Native plugins already validated' "$tmp/log" || fail 'plugins rebuilt'
[[ $(snapshot) == "$first" ]] || { diff <(printf '%s\n' "$first") <(snapshot) >&2 || :; fail 'second run changed files'; }

# A recovery copy written later by the old Workbench is picked up.
printf 'later' > "$old/workbench/recovery/later.qmd"
run && cmp "$old/workbench/recovery/later.qmd" "$new/workbench/recovery/later.qmd" || fail 'later recovery copy'

# Independent of the sources: installed from a copy that is then removed; repaired from the installed version.
work=$tmp/repo
cp -a -- "$repo" "$work"
printf '\n# relocated\n' >> "$work/distribution/desktop/quarto-workbench.desktop"
"$work/install" > "$tmp/log" 2>&1 || fail 'install from another directory'
rm -rf -- "${work:?}"
"$app/current/install" --check || fail 'check without the sources'
"$app/current/install" > "$tmp/log" 2>&1 || fail 'reinstall from the installed version'

# Start the actual installed window on an empty synthetic course. Quickshell's
# completion marker and process environment verify startup with both import roots.
mkdir -p "$tmp/course" "$HOME/.local/bin"
ln -s -- "$q2" "$HOME/.local/bin/q2"
python3 - "$HOME/.local/bin/quarto-workbench" "$tmp/course" "$tmp/launch.log" <<'PYTHON'
import os
from pathlib import Path
import subprocess
import sys
import time

launcher, course, log_name = sys.argv[1:]
log = Path(log_name)
with log.open("wb") as stream:
    process = subprocess.Popen([launcher, course], stdout=stream, stderr=stream)
    try:
        deadline = time.monotonic() + 20
        while process.poll() is None and time.monotonic() < deadline:
            if "Configuration Loaded" in log.read_text(errors="replace"):
                break
            time.sleep(0.1)
        output = log.read_text(errors="replace")
        assert "Configuration Loaded" in output and process.poll() is None, output
        assert "Plugins are missing or outdated" not in output, output
        env = Path(f"/proc/{process.pid}/environ").read_bytes().split(b"\0")
        imports = next(item.split(b"=", 1)[1] for item in env if item.startswith(b"QML_IMPORT_PATH="))
        resources, modules = map(Path, os.fsdecode(imports).split(":"))
        assert (resources / "QMLTermWidget/color-schemes").is_dir()
        assert (modules / "QuartoWorkbench/libquarto-workbench-highlight.so").is_file()
        assert (modules / "QMLTermWidget/libqmltermwidget.so").is_file()
    finally:
        if process.poll() is None:
            process.terminate()
            process.wait(timeout=10)
PYTHON

# A build that fails leaves the installed version in use.
cp -a -- "$repo" "$work"
good=$(readlink "$app/current")
plugins=$(ls "$app/plugins")
printf '\n#error broken\n' >> "$work/plugins/workbench/qmdhighlighter.cpp"
if "$work/install" > "$tmp/log" 2>&1; then fail 'a broken plugin installed'; fi
[[ $(readlink "$app/current") == "$good" && $(ls "$app/plugins") == "$plugins" ]] || fail 'failed build changed the installation'
"$app/current/install" --check || fail 'previous version no longer complete'

# Inject a late failure after the missing launcher has been recreated. The new
# launcher is removed, and the previous release and desktop link still work.
rm -- "$HOME/.local/bin/quarto-workbench"
entry_before=$(readlink "$entry")
mkdir "$tmp/activation-stub"
cat > "$tmp/activation-stub/mv" <<'SH'
#!/usr/bin/env bash
[[ ${!#} != "$XDG_DATA_HOME/quarto-workbench/current" ]] || exit 42
exec /usr/bin/mv "$@"
SH
chmod +x "$tmp/activation-stub/mv"
if PATH=$tmp/activation-stub:$PATH run; then fail 'activated despite a failed rename'; fi
[[ $(readlink "$app/current") == "$good" && $(readlink "$entry") == "$entry_before" &&
   ! -L $HOME/.local/bin/quarto-workbench ]] || fail 'activation rollback did not restore the links'
"$app/current/install" > "$tmp/log" 2>&1 || fail 'launcher repair'
"$app/current/install" --check || fail 'previous version no longer complete after rollback'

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
if [[ ${QWB_TEST_LEGACY:-} ]]; then
    (
        export HOME=$tmp/upgrade/home XDG_RUNTIME_DIR=$tmp/upgrade/run XDG_CONFIG_HOME=$tmp/upgrade/config
        export XDG_STATE_HOME=$tmp/upgrade/state XDG_DATA_HOME=$tmp/upgrade/data XDG_CACHE_HOME=$tmp/upgrade/cache
        mkdir -p -m 700 -- "$HOME" "$XDG_RUNTIME_DIR" "$XDG_CACHE_HOME/quarto-workbench/downloads"
        if [[ ${QWB_TEST_DOWNLOADS:-} ]]; then
            cp -- "$QWB_TEST_DOWNLOADS"/qmltermwidget-*.tar.gz "$XDG_CACHE_HOME/quarto-workbench/downloads/"
        fi
        "$QWB_TEST_LEGACY/install" > "$tmp/log" 2>&1 || fail 'legacy install'
        app=$XDG_DATA_HOME/quarto-workbench
        entry=$XDG_DATA_HOME/applications/quarto-workbench.desktop
        entry_before=$(readlink "$entry")
        prior=$(readlink -f -- "$app/current")
        mkdir -p "$XDG_STATE_HOME/quarto-workbench/quickshell" "$XDG_CONFIG_HOME/quarto-workbench/ai"
        state=$XDG_STATE_HOME/quarto-workbench/quickshell/files.json
        settings=$XDG_CONFIG_HOME/quarto-workbench/ai/settings.json
        printf '{"favorites":["/synthetic"]}\n' > "$state"
        printf '{"sample":true}\n' > "$settings"
        before=$(sha256sum -- "$state" "$settings")
        run || fail 'upgrade from legacy'
        grep -q 'Native plugins already validated' "$tmp/log" || fail 'legacy plugins not reused'
        [[ $(readlink -f -- "$app/current") != "$prior" && -d $prior ]] || fail 'legacy release not retained'
        [[ $(readlink "$entry") == "$entry_before" &&
            $entry -ef $app/current/distribution/desktop/quarto-workbench.desktop ]] || fail 'upgraded desktop entry'
        [[ $(sha256sum -- "$state" "$settings") == "$before" ]] || fail 'legacy profile changed'
        "$prior/install" > "$tmp/log" 2>&1 || fail 'return to legacy release'
        [[ $(readlink -f -- "$app/current") == "$prior" ]] || fail 'legacy release not reactivated'
        [[ $(readlink "$entry") == "$entry_before" && $entry -ef $prior/share/quarto-workbench.desktop ]] ||
            fail 'desktop entry after rollback'
        run || fail 'repeat upgrade from legacy'
        "$app/current/install" --check || fail 'upgraded installation incomplete'
    )
fi
printf 'install: ok\n'
