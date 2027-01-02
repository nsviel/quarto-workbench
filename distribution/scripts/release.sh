#!/bin/sh
# Publishes a stable release from the pushed head of main: the version machines install.
# Usage: distribution/scripts/release.sh vX.Y.Z [gh release create options, e.g. --notes "..."]   (default: --generate-notes)
set -eu
cd -- "$(dirname -- "$0")/../.."
name=quarto-workbench
die() { printf 'release: %s\n' "$*" >&2; exit 1; }
tag=${1-}
printf '%s\n' "$tag" | grep -Eqx 'v[0-9]+\.[0-9]+\.[0-9]+' || die 'Usage: distribution/scripts/release.sh vX.Y.Z [gh options]'
shift
[ "$#" -gt 0 ] || set -- --generate-notes
[ "$(git branch --show-current)" = main ] || die 'Releases are made from main.'
changes=$(git status --porcelain) || die 'the checkout cannot be read.'
[ -z "$changes" ] || die 'Commit or stash the changes first.'
git fetch --quiet origin main
head=$(git rev-parse HEAD)
[ "$head" = "$(git rev-parse origin/main)" ] || die 'main differs from origin/main: push or pull first.'
# Not piped: a failed query must stop here, not read as "no such tag".
refs=$(git ls-remote origin "refs/tags/$tag" "refs/tags/$tag^{}") || die 'the tags of origin cannot be read.'
tagged=$(printf '%s\n' "$refs" | tail -n 1 | cut -f1)
[ -z "$tagged" ] || [ "$tagged" = "$head" ] || die "$tag already designates another commit: choose a new version."
bash tests/distribution/install.sh
mkdir -p dist
git archive --format=tar.gz --prefix="$name/" -o "dist/$name.tar.gz" "$head"
gh release create "$tag" "dist/$name.tar.gz" --target "$head" --title "$name $tag" --latest "$@"
