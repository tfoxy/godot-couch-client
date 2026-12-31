#!/usr/bin/env bash
# Run every host test: the Rust tests, the Linux library file and the glibc it needs, a load,
# call and unload in each engine, the C# file against the same library, the dialog pack and
# supported UI engines, and a type check of the macOS
# code for each Apple target that rustc has; the last line names one it has not.
#   usage: host/scripts/test.sh
# The engines are HOST_ENGINES_DIR/<version>/godot (default: .local/engines of the main checkout).
# A missing engine is a failure. HOST_ENGINES=skip leaves the engines out, and the last line says
# so. Build and runs stay under <repo>/.local/host-test.
set -euo pipefail
host="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
repo="$(dirname "$host")"
if [[ "${COUCH_HOST_TEST:-}" != 1 ]]; then
  COUCH_HOST_TEST=1 exec "$repo/scripts/heavy.sh" host-test -- bash "$host/scripts/test.sh" "$@"
fi
main="$(dirname "$(git -C "$repo" rev-parse --path-format=absolute --git-common-dir)")"
# A build folder per checkout: cargo takes the same crate of two checkouts for one, and reuses the
# newer build of either.
export CARGO_TARGET_DIR="${CODEX_ORCH_CARGO_TARGET:-$repo/.local/cache/cargo-host}"
engines="${HOST_ENGINES_DIR:-$main/.local/engines}"
versions=(4.1.1 4.5.1 4.7.2)
work="$repo/.local/host-test"
library="$work/library/libcouch_host.so"
# The newest glibc symbol version that the Linux library may need.
glibc_limit=2.34
rm -rf "$work"
mkdir -p "$work/logs"

passed=0 failed=0
# check <name> <command...>: run it into its log, and show the log's end when it fails.
check() {
  local name="$1" log="$work/logs/$1.log" status=0
  shift
  # A subshell of its own, so that `set -e` holds inside the command.
  set +e
  (set -e; "$@") >"$log" 2>&1
  status=$?
  set -e
  if [[ $status == 0 ]]; then
    passed=$((passed + 1))
    printf 'ok    %s\n' "$name"
  else
    failed=$((failed + 1))
    printf 'FAIL  %s (%s)\n' "$name" "$log"
    tail -n 30 "$log"
  fi
}

rust() {
  cargo test --offline --locked --manifest-path "$host/Cargo.toml"
}

# A check does not link, so it needs no Apple SDK.
macos() {
  cargo check --offline --locked --manifest-path "$host/Cargo.toml" --target "$1" --workspace
}

linux_library() {
  bash "$host/scripts/build.sh" --target linux --out "$work/library"
  local crate
  for crate in getrandom libc qrcodegen serde_json; do
    grep -q "^Rust crate $crate " "$work/library/THIRD_PARTY_LICENSES.txt" ||
      { echo "no licence of $crate beside the library"; return 1; }
  done
  local newest
  newest="$(objdump -T "$library" | grep -o 'GLIBC_[0-9][0-9.]*' | sed 's/GLIBC_//' | sort -Vu | tail -n 1)"
  [[ -n $newest ]] || { echo "no glibc symbol found in $library"; return 1; }
  echo "newest glibc symbol: $newest"
  [[ "$(printf '%s\n%s\n' "$newest" "$glibc_limit" | sort -V | tail -n 1)" == "$glibc_limit" ]] ||
    { echo "$library needs glibc $newest, above $glibc_limit"; return 1; }
}

# engine <version>: a script of an empty project that loads, calls and unloads the library.
engine() {
  local godot="$engines/$1/godot" project="$work/project-$1" xdg="$work/xdg/$1" log="$work/logs/engine-$1.out"
  [[ -x $godot ]] || { echo "missing engine $godot (HOST_ENGINES=skip leaves the engines out)"; return 1; }
  mkdir -p "$project" "$xdg/data" "$xdg/config" "$xdg/cache"
  printf 'config_version=5\n' >"$project/project.godot"
  cp "$host/godot/tests/load.gd" "$project/"
  local status=0
  XDG_DATA_HOME="$xdg/data" XDG_CONFIG_HOME="$xdg/config" XDG_CACHE_HOME="$xdg/cache" \
    HOST_TEST_EXTENSION="$work/library/couch_host.gdextension" \
    timeout 60 "$godot" --headless --path "$project" -s res://load.gd >"$log" 2>&1 || status=$?
  cat "$log"
  [[ $status == 0 ]] || { echo "exit status $status"; return 1; }
  ! grep -qE 'ERROR|WARNING' "$log" || { echo 'errors or warnings'; return 1; }
  local point
  for point in load start call poll stop holders release unload; do
    grep -q "^CHECK $point ok" "$log" || { echo "no passed check: $point"; return 1; }
  done
}

csharp() {
  local out="$work/dotnet"
  mkdir -p "$out"
  # No package is fetched. The net9.0 reference assemblies come from the SDK or the package cache.
  DOTNET_CLI_HOME="$out/home" NUGET_PACKAGES="${NUGET_PACKAGES:-$HOME/.nuget/packages}" \
    DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1 DOTNET_CLI_USE_MSBUILD_SERVER=0 \
    MSBUILDDISABLENODEREUSE=1 HOST_TEST_LIBRARY="$library" \
    timeout 300 dotnet run --project "$host/csharp/test" --artifacts-path "$out/artifacts"
}

ui_pack() {
  local pack="$work/couch_host_ui.pck" duplicate="$work/couch_host_ui-second.pck"
  python3 "$host/scripts/build-ui.py" --out "$pack"
  python3 "$host/scripts/build-ui.py" --out "$pack" --check
  python3 "$host/scripts/build-ui.py" --out "$duplicate"
  cmp "$pack" "$duplicate"
}

ui_engines() {
  env -u HOST_UI_ENGINE HOST_UI_ENGINES="$engines" "$host/ui/tests/run.sh" "$@"
}

check rust rust
check linux-library linux_library
note="engines ${versions[*]}"
if [[ "${HOST_ENGINES:-}" == skip ]]; then
  note='ENGINES SKIPPED (HOST_ENGINES=skip)'
else
  for version in "${versions[@]}"; do check "engine-$version" engine "$version"; done
fi
check csharp csharp
check ui-pack ui_pack
missing_ui_engines=()
for version in "${versions[@]}"; do
  if [[ ! -x "$engines/$version/godot" ]]; then missing_ui_engines+=("$version"); fi
done
if [[ "${HOST_ENGINES:-}" == skip ]]; then
  note+='; HOST UI ENGINES SKIPPED (HOST_ENGINES=skip)'
elif (( ${#missing_ui_engines[@]} > 0 )); then
  note+="; HOST UI ENGINES SKIPPED (missing ${missing_ui_engines[*]})"
else
  check ui-loose ui_engines
  check ui-packed ui_engines --packed "$work/couch_host_ui.pck"
fi
for arch in aarch64 x86_64; do
  if compgen -G "$(rustc --print target-libdir --target "$arch-apple-darwin")/libstd-*.rlib" >/dev/null; then
    check "macos-$arch" macos "$arch-apple-darwin"
  else
    note+="; no macOS check for $arch: its target is not installed"
  fi
done

tests="$(awk '/^test result:/ { passed += $4; failed += $6 } END { printf "%d passed, %d failed", passed, failed }' "$work/logs/rust.log")"
printf 'Host tests: %s checks passed, %s failed; Rust tests: %s; %s\n' "$passed" "$failed" "$tests" "$note"
[[ $failed == 0 ]]
