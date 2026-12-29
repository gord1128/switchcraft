#!/bin/zsh
# Downloads the openly licensed recordings used by Scripts/build-sound-packs.swift and
# Scripts/build-strength-packs.swift.
#   Scripts/fetch-sound-sources.sh build/sources
set -euo pipefail
DEST="${1:-build/sources}"
mkdir -p "$DEST/freesound"

fetch_repo() { # repo, sparse path, target
  rm -rf "$DEST/.tmp" && git clone -q --depth 1 --filter=blob:none --sparse "https://github.com/$1.git" "$DEST/.tmp"
  git -C "$DEST/.tmp" sparse-checkout set --no-cone "/$2/" >/dev/null
  rm -rf "$DEST/$3" && mv "$DEST/.tmp/$2" "$DEST/$3" && rm -rf "$DEST/.tmp"
}
fetch_repo tplai/kbsim src/assets/audio kbsim                 # MIT © Thomas Lai
fetch_repo hainguyents13/mechvibes src/audio mechvibes        # MIT © 2021 Hai Nguyen

# Freesound previews, all CC0 1.0.
curl -fsSL -o "$DEST/freesound/mx-clear.mp3"  https://cdn.freesound.org/previews/412/412926_6895079-hq.mp3   # humi74
curl -fsSL -o "$DEST/freesound/mx-silent.mp3" https://cdn.freesound.org/previews/572/572978_12523644-hq.mp3  # bonesawmgraw
curl -fsSL -o "$DEST/freesound/rainy-75.mp3"  https://cdn.freesound.org/previews/815/815614_15899953-hq.mp3  # Techrul
curl -fsSL -o "$DEST/freesound/hhkb.mp3"      https://cdn.freesound.org/previews/546/546033_12206738-hq.mp3  # grcekh
echo "Sources in $DEST"
