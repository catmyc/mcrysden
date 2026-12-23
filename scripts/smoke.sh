#!/bin/zsh
# Builds the release version and draws one picture without a window.
set -e
cd "${0:A:h}/.."
if ! log=$(swift build -c release 2>&1); then
  print -r -- "$log"
  echo "smoke: the release build failed"
  exit 1
fi
picture=/tmp/mcrysden_smoke.png
rm -f "$picture"
.build/release/mcrysden Sources/MolVisAppTests/Fixtures/si110.xsf --export "$picture"
test -s "$picture"
echo "OK: smoke.png produced ($(wc -c < "$picture") bytes)"
