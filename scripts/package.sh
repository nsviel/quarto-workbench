#!/bin/sh
# Builds the release asset dist/quarto-workbench.tar.gz from the committed HEAD. Publishing it stays a manual step.
set -eu
cd -- "$(dirname -- "$0")/.."
[ -z "$(git status --porcelain)" ] || { echo 'Commit or stash the changes first.' >&2; exit 1; }
mkdir -p dist
git archive --format=tar.gz --prefix=quarto-workbench/ -o dist/quarto-workbench.tar.gz HEAD
sha256sum dist/quarto-workbench.tar.gz
