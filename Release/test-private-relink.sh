#!/usr/bin/env bash
# Engineering probe, not a distribution kit. Never upload object files or app output.
set -euo pipefail
dry_root="$(mktemp -d)"
trap 'rm -rf "$dry_root"' EXIT
ld_list="${1:?Pass the arm64 Release LinkFileList}"
patched_gme="${2:?Pass the pinned upstream checkout with the Studio SPC patch}"
stage="$dry_root/app-objects"
alternate="$dry_root/alternate-gme"
mkdir -p "$stage"

# Carry only previously built application object files into the clean work area.
# The second link never recompiles VGM Studio Swift sources.
python3 - "$ld_list" "$stage" <<'PY'
import pathlib, shutil, sys
src, out = map(pathlib.Path, sys.argv[1:])
objects = [pathlib.Path(line.strip()) for line in src.read_text().splitlines() if line.strip()]
assert objects, "No app link objects"
staged = []
for i, obj in enumerate(objects):
    assert obj.is_file() and obj.suffix == ".o", obj
    assert obj.name != "libgme.a"
    path = out / f"{i:03d}-{obj.name}"
    shutil.copy2(obj, path)
    staged.append(path)
(out / "Objects.list").write_text("".join(f"{p}\n" for p in staged))
print(f"RELINK: staged {len(staged)} existing app objects")
PY

cmake -S "$patched_gme" -B "$alternate" -DCMAKE_SYSTEM_NAME=iOS \
    -DCMAKE_OSX_SYSROOT=iphoneos -DCMAKE_OSX_ARCHITECTURES=arm64 \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=17.0 -DCMAKE_BUILD_TYPE=Release \
    -DGME_BUILD_SHARED=OFF -DGME_BUILD_STATIC=ON -DGME_BUILD_EXAMPLES=OFF \
    -DGME_BUILD_TESTING=OFF -DGME_ZLIB=ON -DGME_YM2612_EMU=Nuked
cmake --build "$alternate" --config Release --parallel 3
new_archive="$alternate/gme/libgme.a"
test -s "$new_archive"
ar -t "$new_archive" | grep 'StudioSpc' # Confirm this is our patched variant.

sdk="$(xcrun --sdk iphoneos --show-sdk-path)"
driver="$(xcrun --sdk iphoneos --find clang)"
swift_runtime="$(dirname "$driver")/../lib/swift/iphoneos"
"$driver" -target arm64-apple-ios17.0 -isysroot "$sdk" -Os \
    -filelist "$stage/Objects.list" -dead_strip -fobjc-link-runtime \
    -L"$swift_runtime" -L/usr/lib/swift \
    -Wl,-rpath,@executable_path/Frameworks -Wl,-map,"$dry_root/Link.map" \
    "$new_archive" -lc++ -lz -o "$dry_root/VGMStudio-relinked"
grep -F "$new_archive" "$dry_root/Link.map" >/dev/null
xcrun lipo "$dry_root/VGMStudio-relinked" -verify_arch arm64
printf '%s\n' 'RELINK PASS: unchanged app objects linked to the independently rebuilt, patched audio library.'
