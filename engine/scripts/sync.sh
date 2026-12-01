#!/bin/sh
# Copies engine/ to the build host, links it into the Chromium checkout as
# src/engine_core and makes every file the patches touch equal HEAD with all of
# engine/patches applied in order. Files whose content already matches keep
# their mtime, so a repeated run rebuilds nothing. Safe to run repeatedly.
set -eu
HOST="${ENGINE_HOST:?set ENGINE_HOST to your build Mac, e.g. user@host}"
ENGINE_DIR="$(cd "$(dirname "$0")/.." && pwd)"

rsync -a --delete --exclude out "$ENGINE_DIR/" "$HOST:engine/"
ssh -o BatchMode=yes "$HOST" 'zsh -l -s' <<'EOF'
set -eu
cd ~/chromium/src
test "$(git describe --tags)" = "$(cat ~/engine/CHROMIUM_VERSION)"
rsync -a --delete ~/engine/src/ engine_core/
grep -qx engine_core .git/info/exclude || echo engine_core >> .git/info/exclude
patched=( $(sed -n 's|^diff --git a/[^ ]* b/||p' ~/engine/patches/*.patch | sort -u) )
expected="$(mktemp -d)"
git archive HEAD -- $patched | tar -x -C "$expected"
for p in ~/engine/patches/*.patch; do
  git -C "$expected" apply "$p"
done
for f in $patched; do
  cmp -s "$expected/$f" "$f" || { cp "$expected/$f" "$f"; echo "patched: $f"; }
done
for f in $(git diff --name-only HEAD); do
  (( ${patched[(Ie)$f]} )) || { git checkout HEAD -- "$f"; echo "restored: $f"; }
done
rm -rf "$expected"
echo "tree is HEAD plus $(ls ~/engine/patches/*.patch | wc -l | tr -d ' ') patches"
EOF
