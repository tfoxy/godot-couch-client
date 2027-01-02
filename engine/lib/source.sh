# Shared by the engine builds; sourced after CACHE and ENGINE are set.
# shellcheck shell=bash

# prepare_engine_tree NAME [PATCH...]: bring $CACHE/NAME to the official Godot 4.8 source with the patches and the build's
# two binary dependencies. Objects of an earlier build stay, so a changed patch recompiles only what it touches.
# A tree that already holds exactly this source is left as it is. Work on a copy: an edit in the tree itself goes unnoticed.
engine_fetch() { # name url sha256
  local file="$CACHE/downloads/$1"
  if ! printf '%s  %s\n' "$3" "$file" | sha256sum -c --quiet - 2> /dev/null; then
    curl -fsSL --retry 3 -o "$file.part" "$2"
    printf '%s  %s\n' "$3" "$file.part" | sha256sum -c --quiet -
    mv "$file.part" "$file"
  fi
}
prepare_engine_tree() {
  local tree="$CACHE/$1" stamp="$CACHE/$1/.couch-source" key fresh github p
  shift
  key="$(cat "$ENGINE/lib/source.sh" "$@" | sha256sum)"
  if [[ -f "$stamp" && "$(< "$stamp")" == "$key" ]]; then
    echo "Engine source in $tree is unchanged." >&2
    return
  fi
  mkdir -p "$CACHE/downloads"
  github=https://github.com/godotengine
  engine_fetch godot-4.8-stable.tar.xz "$github/godot-builds/releases/download/4.8-stable/godot-4.8-stable.tar.xz" \
    c2686fa37cee39830d25424722d9d17a2c942e062efab5792cc0faeae43303d4
  # The versions that misc/scripts/install_swappy_android.py and install_accesskit.py name.
  engine_fetch godot-swappy.zip "$github/godot-swappy/releases/download/from-source-2025-01-31/godot-swappy.zip" \
    2dd05484de29a3040106658d6f95915778fd71abc3261130eada6090ed1c153d
  engine_fetch accesskit-c-0.23.1.zip "$github/godot-accesskit-c-static/releases/download/0.23.1/accesskit-c-0.23.1.zip" \
    b9b42ccf2443c880afdb69057347c0d359e10865e29c35bff92ef7a4981ec3f7

  # The unpacked source (400 MB) is only compared with the tree, so it goes to memory where there is room.
  fresh="$tree.source"
  if [[ -w /dev/shm && "$(df --output=avail -k /dev/shm | tail -1)" -gt 2000000 ]]; then
    fresh="$(mktemp -d /dev/shm/couch-engine-source.XXXXXX)"
  fi
  trap "rm -rf '$fresh'" EXIT
  rm -rf "$fresh"; mkdir -p "$fresh" "$tree"
  tar -xJf "$CACHE/downloads/godot-4.8-stable.tar.xz" -C "$fresh" --strip-components=1
  for p in "$@"; do patch -d "$fresh" -p1 --forward --batch --fuzz=0 --silent < "$p"; done
  # Godot looks for the library of every architecture before it links the one it builds.
  unzip -q "$CACHE/downloads/godot-swappy.zip" '*/libswappy_static.a' -d "$fresh/thirdparty/swappy-frame-pacing"
  mkdir -p "$fresh/bin/build_deps"
  unzip -q "$CACHE/downloads/accesskit-c-0.23.1.zip" 'accesskit-c-0.23.1/include/*' \
    'accesskit-c-0.23.1/lib/android/arm64-v8a/static/*' -d "$fresh/bin/build_deps"
  mv "$fresh/bin/build_deps/accesskit-c-0.23.1" "$fresh/bin/build_deps/accesskit"
  printf 0.23.1 > "$fresh/bin/build_deps/accesskit/version"
  rm -f "$stamp"
  # SCons decides by content, so copied times do not matter; its own objects and database stay.
  rsync -a --checksum --delete --exclude='*.o' --exclude='*.a' --exclude='.scons*' --exclude='*.gen.*' --exclude='__pycache__' \
    --exclude='/platform/android/java/lib/libs/' --exclude='/bin/*.so' --exclude='/bin/godot.*' "$fresh/" "$tree/"
  mkdir -p "$tree/thirdparty/swappy-frame-pacing" "$tree/bin/build_deps"
  rsync -a --checksum "$fresh/thirdparty/swappy-frame-pacing/" "$tree/thirdparty/swappy-frame-pacing/"
  rsync -a --checksum "$fresh/bin/build_deps/" "$tree/bin/build_deps/"
  rm -rf "$fresh"
  trap - EXIT
  printf '%s\n' "$key" > "$stamp"
}

# Set SCONS to the build command.
prepare_scons() {
  # Godot's build needs the zstandard module; its own Python environment keeps this machine's packages out of it.
  SCONS=("$CACHE/python-1/bin/scons")
  if [[ ! -x "${SCONS[0]}" ]]; then
    rm -rf "$CACHE/python-1"
    python3 -m venv "$CACHE/python-1"
    "$CACHE/python-1/bin/pip" install --quiet --disable-pip-version-check scons==4.10.1 zstandard==0.25.0 >&2
  fi
  if command -v ccache > /dev/null 2>&1; then SCONS+=(c_compiler_launcher=ccache cpp_compiler_launcher=ccache); fi
}
