#!/usr/bin/env bash
# Builds the browser version (build/web) or the APK (build/android). Usage: tools/build.sh web|android
# Software rendering is irrelevant here (headless export). Android signing reads ~/.config/twentynine/keystore.env
# (KEY_ALIAS, STORE_PASS) and twentynine-release.keystore; nothing from them is printed or copied.
set -euo pipefail
cd "$(dirname "$0")/.."
target="${1:-}"
GODOT="${GODOT:-godot}"
case "$target" in
web)
  python3 tools/gen_presets.py >/dev/null
  rm -rf build/web && mkdir -p build/web/packs
  "$GODOT" --headless --path . --import >/dev/null 2>&1 || true
  "$GODOT" --headless --path . --export-release "Web" build/web/index.html 2>&1 | grep -v "^$" | tail -5
  for id in $(python3 - <<'PY'
import json,glob,os
t=sorted((json.load(open(p)).get("order",99),os.path.basename(os.path.dirname(p))) for p in glob.glob("themes/*/theme.json"))
print(" ".join(i for _,i in t))
PY
  ); do
    first=${first:-$id}
    if [ "$id" != "$first" ]; then "$GODOT" --headless --path . --export-pack "Pack $id" "build/web/packs/$id.pck" >/dev/null 2>&1; fi
    "$GODOT" --headless --path . --export-pack "Music $id" "build/web/packs/music-$id.pck" >/dev/null 2>&1
  done
  ls -l build/web build/web/packs | awk '{print $5, $9}'
  ;;
android)
  python3 tools/gen_presets.py >/dev/null
  mkdir -p build/android
  "$GODOT" --headless --path . --import >/dev/null 2>&1 || true
  env_file="$HOME/.config/twentynine/keystore.env"
  (
    set -a; . "$env_file"; set +a
    export GODOT_ANDROID_KEYSTORE_RELEASE_PATH="$HOME/.config/twentynine/twentynine-release.keystore"
    export GODOT_ANDROID_KEYSTORE_RELEASE_USER="$KEY_ALIAS"
    export GODOT_ANDROID_KEYSTORE_RELEASE_PASSWORD="$STORE_PASS"
    "$GODOT" --headless --path . --export-release "Android" build/android/twentynine.apk 2>&1 | grep -v "^$" | tail -8
  )
  ls -l build/android | awk '{print $5, $9}'
  ;;
*)
  echo "usage: tools/build.sh web|android" >&2; exit 2 ;;
esac
