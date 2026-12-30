#!/bin/bash
# Builds Telegram's TinyASR (Apache 2.0) at a pinned commit with SigmaFlow's patch, for every surface that shares it:
#
#   Vendor/TinyASR/TinyASR.xcframework   C static library, module CTinyASR: macOS arm64, iOS arm64, iOS simulator arm64
#   Vendor/TinyASR/wasm/*.wasm           the browser builds, as upstream's web/build.sh makes them (one thread and
#                                        threads, each plain SIMD and relaxed SIMD)
#
#   Tools/build-tinyasr.sh [--source DIR] [--work DIR] [--out DIR] [--no-wasm]
#
# --source  an existing tinyasr git checkout; only the pinned commit's tree is read from it (`git archive`), so local
#           edits there never reach the build. Without it the pinned commit is fetched from GitHub (models left out).
# --work    where the source copy and cargo's target folders go. Default: the build cache, never this synced tree.
# --out     default: Vendor/TinyASR in this repo. The patches are always read from there: tdt-blank-peek.patch (file
#           mode's blank-skip fallback), then c-api-context-phrases.patch (phrase biasing in the C API).
#
# Needs Rust from rustup (~/.cargo/bin is used when cargo is not on PATH) with the targets aarch64-apple-darwin,
# aarch64-apple-ios, aarch64-apple-ios-sim and wasm32-unknown-unknown, plus the pinned nightly with rust-src for the
# threaded wasm (upstream builds it with -Z build-std). Xcode for xcodebuild. The script installs nothing; it says
# what is missing. The crate has no dependencies, so cargo runs --offline, except for the threaded wasm: -Z build-std
# fetches std's own dependencies from crates.io.
set -euo pipefail

PIN=c2e03f26442ab2e4b9e14c3919a85eede2f86d84          # github.com/dkaraush/tinyasr, 29 Dec 2026, library version 10
UPSTREAM=https://github.com/dkaraush/tinyasr.git
NIGHTLY=${TINYASR_NIGHTLY:-nightly-2026-12-30}       # rustc 1.103.0-nightly (86e1353db 2026-12-29)
APPLE_MIN=26.0                                       # SigmaFlow for Mac and the iPhone app both start at 26

REPO=$(cd "$(dirname "$0")/.." && pwd)
OUT=$REPO/Vendor/TinyASR
WORK=$HOME/Library/Caches/SigmaFlowBuild/tinyasr
SOURCE=""
WASM=1
while [ $# -gt 0 ]; do
  case $1 in
    --source) SOURCE=$2; shift 2;;
    --work) WORK=$2; shift 2;;
    --out) OUT=$2; shift 2;;
    --no-wasm) WASM=0; shift;;
    *) echo "build-tinyasr.sh: unknown argument $1" >&2; exit 2;;
  esac
done
PATCHES=("$REPO/Vendor/TinyASR/tdt-blank-peek.patch" "$REPO/Vendor/TinyASR/c-api-context-phrases.patch")
for p in "${PATCHES[@]}"; do [ -f "$p" ] || { echo "build-tinyasr.sh: no patch at $p" >&2; exit 1; }; done

command -v cargo >/dev/null || export PATH="$HOME/.cargo/bin:$PATH"
command -v cargo >/dev/null || { echo "build-tinyasr.sh: no cargo (install Rust with rustup)" >&2; exit 1; }
for t in aarch64-apple-darwin aarch64-apple-ios aarch64-apple-ios-sim; do
  rustup target list --installed | grep -qx "$t" || { echo "build-tinyasr.sh: rustup target add $t" >&2; exit 1; }
done
if [ $WASM = 1 ]; then
  rustup target list --installed | grep -qx wasm32-unknown-unknown \
    || { echo "build-tinyasr.sh: rustup target add wasm32-unknown-unknown" >&2; exit 1; }
  rustup run "$NIGHTLY" rustc -V >/dev/null 2>&1 \
    || { echo "build-tinyasr.sh: rustup toolchain install $NIGHTLY --profile minimal --component rust-src" >&2; exit 1; }
fi

# 1. The pinned tree, without the models (1.3 GB in upstream's history; they are downloaded at runtime, see
#    models.json) and without upstream's prebuilt wasm, then the patches, in order.
SRC=$WORK/src
rm -rf "$SRC"; mkdir -p "$SRC"
if [ -n "$SOURCE" ]; then
  git -C "$SOURCE" cat-file -e "$PIN^{commit}" || { echo "build-tinyasr.sh: $SOURCE has no commit $PIN" >&2; exit 1; }
  git -C "$SOURCE" archive "$PIN" -- . ':!models' ':!web/*.wasm' | tar -x -C "$SRC"
else
  # A blobless clone with a sparse checkout fetches about 1 MB. (`git archive` there would fetch every blob of the
  # tree, models included, before applying its pathspec.)
  UP=$WORK/upstream
  [ -d "$UP/.git" ] || git clone --quiet --filter=blob:none --no-checkout "$UPSTREAM" "$UP"
  git -C "$UP" cat-file -e "$PIN^{commit}" 2>/dev/null || git -C "$UP" fetch --quiet origin
  git -C "$UP" sparse-checkout set --no-cone '/*' '!/models/' '!/web/*.wasm'
  git -C "$UP" -c advice.detachedHead=false checkout --quiet --force "$PIN"
  [ "$(git -C "$UP" rev-parse HEAD)" = "$PIN" ] || { echo "build-tinyasr.sh: checkout of $PIN failed" >&2; exit 1; }
  tar -C "$UP" --exclude ./.git -cf - . | tar -x -C "$SRC"
fi
for p in "${PATCHES[@]}"; do patch --quiet -p1 -d "$SRC" < "$p"; done

# Keep the build machine's paths out of the binaries (upstream's web/build.sh does the same).
export CARGO_PROFILE_RELEASE_TRIM_PATHS=all
export MACOSX_DEPLOYMENT_TARGET=$APPLE_MIN IPHONEOS_DEPLOYMENT_TARGET=$APPLE_MIN

# 2. The static library per Apple target, prelinked into one object whose only global symbols are the C API
#    (`_tinyasr_*`, `_tinylid_*`): every other symbol, Rust's std included, becomes local. Without it the library can't
#    link beside another Rust static library: SigmaFlow for Mac links FluidAudio's text processing, and both define
#    the unmangled `_rust_eh_personality`. Then debug info and local symbols stripped (23 MB to about 3 MB each: most
#    of it is Rust's std), and one xcframework with the headers and a module map.
STAGE=$WORK/stage
rm -rf "$STAGE"; mkdir -p "$STAGE/include"
printf '_tinyasr_*\n_tinylid_*\n' > "$STAGE/exports.txt"
cp "$SRC/include/tinyasr.h" "$SRC/include/tinylid.h" "$STAGE/include/"
cat > "$STAGE/include/module.modulemap" <<'EOF'
module CTinyASR {
  header "tinyasr.h"
  header "tinylid.h"
  export *
}
EOF
LIBS=()
for t in aarch64-apple-darwin aarch64-apple-ios aarch64-apple-ios-sim; do
  case $t in
    aarch64-apple-darwin) platform=macos;;
    aarch64-apple-ios) platform=ios;;
    aarch64-apple-ios-sim) platform=ios-simulator;;
  esac
  cargo build --quiet --offline --release --features c-api --target "$t" \
    --manifest-path "$SRC/Cargo.toml" --target-dir "$WORK/target"
  mkdir -p "$STAGE/$t"
  xcrun ld -r -arch arm64 -platform_version "$platform" "$APPLE_MIN" "$APPLE_MIN" \
    -exported_symbols_list "$STAGE/exports.txt" -all_load "$WORK/target/$t/release/libtinyasr.a" \
    -o "$STAGE/$t/tinyasr.o"
  ZERO_AR_DATE=1 libtool -static -no_warning_for_no_symbols -o "$STAGE/$t/libtinyasr.a" "$STAGE/$t/tinyasr.o"
  ZERO_AR_DATE=1 strip -S -x "$STAGE/$t/libtinyasr.a" 2>/dev/null   # ZERO_AR_DATE: the same bytes every build
  LIBS+=(-library "$STAGE/$t/libtinyasr.a" -headers "$STAGE/include")
done
mkdir -p "$OUT"
rm -rf "$OUT/TinyASR.xcframework"
xcodebuild -create-xcframework "${LIBS[@]}" -output "$OUT/TinyASR.xcframework" >/dev/null
# xcodebuild lists the slices in a different order from run to run; sort them so a rebuild is byte for byte the same
/usr/bin/python3 -I -c 'import plistlib, sys
p = sys.argv[1]; d = plistlib.load(open(p, "rb"))
d["AvailableLibraries"].sort(key=lambda l: l["LibraryIdentifier"])
plistlib.dump(d, open(p, "wb"))' "$OUT/TinyASR.xcframework/Info.plist"

# 3. WebAssembly, with upstream's flags (web/build.sh): SIMD128, and relaxed SIMD for the int8 dot product; the
#    threaded builds import a shared memory of 64 MiB to 1 GiB from the page and export the thread-setup symbols.
if [ $WASM = 1 ]; then
  WM=$SRC/web/wasm/Cargo.toml
  WT=$WORK/target-wasm
  mkdir -p "$OUT/wasm"
  RUSTFLAGS="-C target-feature=+simd128" cargo build --quiet --offline --release \
    --target wasm32-unknown-unknown --manifest-path "$WM" --target-dir "$WT/st"
  cp "$WT/st/wasm32-unknown-unknown/release/tinyasr_web.wasm" "$OUT/wasm/tinyasr.wasm"
  RUSTFLAGS="-C target-feature=+simd128,+relaxed-simd" cargo build --quiet --offline --release \
    --target wasm32-unknown-unknown --manifest-path "$WM" --target-dir "$WT/st-relaxed"
  cp "$WT/st-relaxed/wasm32-unknown-unknown/release/tinyasr_web.wasm" "$OUT/wasm/tinyasr-relaxed.wasm"
  MT="-C target-feature=+simd128,+atomics,+bulk-memory,+mutable-globals -C link-arg=--shared-memory -C link-arg=--import-memory"
  MT="$MT -C link-arg=--initial-memory=67108864 -C link-arg=--max-memory=1073741824"
  for e in __wasm_init_tls __tls_size __tls_align __stack_pointer; do MT="$MT -C link-arg=--export=$e"; done
  RUSTFLAGS="$MT" cargo "+$NIGHTLY" build --quiet -Z build-std=std,panic_abort --release \
    --target wasm32-unknown-unknown --manifest-path "$WM" --target-dir "$WT/mt"
  cp "$WT/mt/wasm32-unknown-unknown/release/tinyasr_web.wasm" "$OUT/wasm/tinyasr-mt.wasm"
  RUSTFLAGS="${MT/+simd128/+simd128,+relaxed-simd}" cargo "+$NIGHTLY" build --quiet \
    -Z build-std=std,panic_abort --release --target wasm32-unknown-unknown --manifest-path "$WM" --target-dir "$WT/mt-relaxed"
  cp "$WT/mt-relaxed/wasm32-unknown-unknown/release/tinyasr_web.wasm" "$OUT/wasm/tinyasr-mt-relaxed.wasm"
fi

# 4. Upstream's licence beside the binaries, and checksums of everything built.
cp "$SRC/LICENSE" "$OUT/LICENSE"
(cd "$OUT" && find TinyASR.xcframework wasm -type f 2>/dev/null | LC_ALL=C sort | xargs shasum -a 256 > SHA256SUMS)
echo "build-tinyasr.sh: tinyasr $PIN + ${#PATCHES[@]} patches -> $OUT"
du -sh "$OUT/TinyASR.xcframework" "$OUT"/wasm/*.wasm 2>/dev/null
