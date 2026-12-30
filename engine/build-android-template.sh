#!/usr/bin/env bash
# Build the app's own Android export template: the official Godot 4.8 release template with its arm64 engine library
# replaced by one built from the official source plus engine/patches/*.patch. Prints the template's path.
#
#   usage: engine/build-android-template.sh [--unpatched] [--print-key]
#
# --print-key prints the key that names the finished template under the cache, and builds nothing.
#
# Environment (all optional):
#   COUCHCLIENT_ENGINE_CACHE   Downloads, source trees and finished templates (default ~/.cache/godot-couch-client/engine).
#   COUCHCLIENT_ENGINE_JOBS    Compile jobs (default 6).
#   COUCHCLIENT_ENGINE_CACHED_ONLY
#                              1 fails when there is no finished template, instead of building one.
#   ANDROID_HOME               Android SDK that holds the NDK below (default ~/.local/android-sdk).
set -euo pipefail
ulimit -c 0
ENGINE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO="$(dirname "$ENGINE")"
CACHE="${COUCHCLIENT_ENGINE_CACHE:-$HOME/.cache/godot-couch-client/engine}"
JOBS="${COUCHCLIENT_ENGINE_JOBS:-6}"
export ANDROID_HOME="${ANDROID_HOME:-$HOME/.local/android-sdk}"
# Godot 4.8 pins this NDK in platform/android/detect.py. The official template carries its libc++_shared.so.
NDK_VERSION=29.0.14206865
patched=1 print_key=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --unpatched) patched=0 ;;
    --print-key) print_key=1 ;;
    *) echo "usage: $0 [--unpatched] [--print-key]" >&2; exit 2 ;;
  esac
  shift
done

patches=()
if [[ "$patched" = 1 ]]; then
  mapfile -t patches < <(find "$ENGINE/patches" -maxdepth 1 -name '*.patch' | LC_ALL=C sort)
  [[ ${#patches[@]} -gt 0 ]] || { echo "no patches in $ENGINE/patches" >&2; exit 1; }
fi
sums=''
for file in "${BASH_SOURCE[0]}" "$ENGINE/lib/source.sh" "$REPO/scripts/fetch-android-template.sh" "${patches[@]}"; do
  sum="$(sha256sum < "$file")"
  sums+="$sum"$'\n'
done
key="$(printf '%s' "$sums" | sha256sum | cut -c1-16)"
if [[ "$print_key" = 1 ]]; then echo "$key"; exit 0; fi
template="$CACHE/templates/$key/android_release.apk"
if [[ -f "$template" ]] && (cd "${template%/*}" && sha256sum -c --quiet SHA256SUMS); then
  echo "$template"
  exit 0
fi
[[ "${COUCHCLIENT_ENGINE_CACHED_ONLY:-}" != 1 ]] || { echo "no finished template at $template" >&2; exit 1; }
[[ -x "$ANDROID_HOME/ndk/$NDK_VERSION/toolchains/llvm/prebuilt/linux-x86_64/bin/clang++" ]] ||
  { echo "Android NDK $NDK_VERSION missing under $ANDROID_HOME. Install it with sdkmanager \"ndk;$NDK_VERSION\"." >&2; exit 1; }

# CI runners have no machine-wide admission queue.
if [[ "${COUCHCLIENT_ENGINE_WRAPPED:-}" != 1 && "${CI:-}" != true ]]; then
  arguments=(); [[ "$patched" = 1 ]] || arguments=(--unpatched)
  COUCHCLIENT_ENGINE_WRAPPED=1 exec "$REPO/scripts/heavy.sh" engine-template --cpu "$JOBS" --mem 6G -- \
    "${BASH_SOURCE[0]}" "${arguments[@]}"
fi

source "$ENGINE/lib/source.sh"
# One tree for the patched and one for the unpatched engine.
name="tree-$([[ "$patched" = 1 ]] && echo patched || echo official)"
tree="$CACHE/$name"
mkdir -p "$CACHE"
# Checkouts with different patches share the tree: one build at a time, until its template is written.
exec 9> "$CACHE/$name.lock"
flock 9
prepare_engine_tree "$name" "${patches[@]}"
prepare_scons

# The options of the official release builds, for the one architecture that the app ships.
library="$tree/platform/android/java/lib/libs/release/arm64-v8a/libgodot_android.so"
rm -f "$library"
(cd "$tree" && BUILD_NAME="$([[ "$patched" = 1 ]] && echo couch || echo rebuilt)" \
  "${SCONS[@]}" platform=android target=template_release arch=arm64 production=yes swappy=yes warnings=no progress=no -j"$JOBS") >&2
[[ -f "$library" ]] || { echo "the build left no $library" >&2; exit 1; }

# Everything but the engine library comes from the official template: Java code, resources, other architectures.
official="${GRC_ANDROID_TEMPLATES:-$HOME/.local/share/godot/export_templates/4.8.stable}/android_release.apk"
"$REPO/scripts/fetch-android-template.sh" >&2
mkdir -p "${template%/*}"
python3 -I - "$official" "$library" "$template" <<'PY' >&2
import os, sys, zipfile
official, library, template = sys.argv[1:]
name = 'lib/arm64-v8a/libgodot_android.so'
with zipfile.ZipFile(official) as old, zipfile.ZipFile(template + '.part', 'w') as new:
    if name not in old.namelist():
        raise SystemExit(f'{name} is not in the official template')
    for info in old.infolist():
        data = open(library, 'rb').read() if info.filename == name else old.read(info)
        new.writestr(info, data, compress_type=info.compress_type)
os.replace(template + '.part', template)
PY
(cd "${template%/*}" && sha256sum android_release.apk > SHA256SUMS)
echo "$template"
