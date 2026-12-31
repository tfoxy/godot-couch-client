#!/usr/bin/env bash
# Assemble a type-2 AppImage directly, without harvesting libraries from the build host.
set -euo pipefail
repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
out="$repo/build/linux"
assets="$repo/packaging/linux"
id=io.github.tfoxy.godotcouch
app="$out/AppDir"
image="$out/godot-couch-x86_64.AppImage"
runtime="$repo/.local/cache/runtime-x86_64-20251108"
digest=2fca8b443c92510f1483a883f60061ad09b46b978b2631c807cd873a47ec260d
verify() {
  printf '%s  %s\n' "$digest" "$1" | sha256sum -c --quiet -
}
if ! verify "$runtime" 2>/dev/null; then
  mkdir -p "$(dirname "$runtime")"
  temp="$(mktemp "$runtime.XXXXXX")"
  trap 'rm -f "$temp"' EXIT
  curl -fsSL --retry 3 -o "$temp" \
    https://github.com/AppImage/type2-runtime/releases/download/20251108/runtime-x86_64
  verify "$temp"
  mv "$temp" "$runtime"
fi

desktop-file-validate "$assets/$id.desktop"
if command -v appstreamcli >/dev/null; then
  appstreamcli validate --no-net "$assets/$id.metainfo.xml"
fi
rm -rf "$app"
install -Dm755 "$assets/AppRun" "$app/AppRun"
install -Dm644 "$assets/$id.desktop" "$app/usr/share/applications/$id.desktop"
install -Dm644 "$assets/$id.svg" "$app/usr/share/icons/hicolor/scalable/apps/$id.svg"
install -Dm644 "$assets/$id.metainfo.xml" "$app/usr/share/metainfo/$id.metainfo.xml"
ln -s "usr/share/applications/$id.desktop" "$app/$id.desktop"
ln -s "usr/share/icons/hicolor/scalable/apps/$id.svg" "$app/$id.svg"
ln -s "$id.svg" "$app/.DirIcon"
install -Dm755 "$out/export/godot-couch" "$app/usr/bin/godot-couch"
install -m644 "$out/export/"{godot-couch.pck,libcouch_core_ext.so,librs_core_ext.so} "$app/usr/bin/"
cp -R "$out/export/legal" "$app/usr/bin/"
find "$app" -type d -exec chmod 755 {} +
find "$app/usr/bin/legal" -type f -exec chmod 644 {} +
python3 "$repo/scripts/check-linux-elf.py" "$runtime" "$app/usr/bin/godot-couch" "$app/usr/bin/"*.so

# SquashFS orders directory entries by name. Also fix data block order, timestamps,
# owners, and modes so the image is independent of umask and staging history.
(
  cd "$app"
  export LC_ALL=C
  unset SOURCE_DATE_EPOCH
  find . -type f -printf '%P\n' | sort | awk '{print $0, 32768-NR}' > "$out/squashfs.sort"
  mksquashfs . "$out/shell.squashfs" -noappend -all-root -no-xattrs -no-progress \
    -reproducible -mkfs-time 0 -all-time 0 -sort "$out/squashfs.sort" -comp zstd -processors 2
)
cat "$runtime" "$out/shell.squashfs" > "$image"
chmod 755 "$image"
sha256sum "$image"
