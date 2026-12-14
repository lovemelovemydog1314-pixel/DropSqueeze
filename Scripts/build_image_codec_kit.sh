#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
NATIVE_DIR="$ROOT_DIR/Native/ImageCodecKit"
MANIFEST_PATH="$NATIVE_DIR/Cargo.toml"
INCLUDE_DIR="$NATIVE_DIR/include"
OUT_DIR="$ROOT_DIR/Frameworks"
XCFRAMEWORK_PATH="$OUT_DIR/ImageCodecKit.xcframework"
UNIVERSAL_DIR="$NATIVE_DIR/target/universal-macos-release"

export PATH="/opt/homebrew/opt/rustup/bin:/opt/homebrew/bin:$HOME/.cargo/bin:$PATH"
export MACOSX_DEPLOYMENT_TARGET=13.0
export IPHONEOS_DEPLOYMENT_TARGET=""
export CMAKE_OSX_DEPLOYMENT_TARGET=13.0

echo "==> Checking toolchain..."
command -v cargo >/dev/null 2>&1 || { echo "Error: cargo not found"; exit 1; }
command -v cmake >/dev/null 2>&1 || { echo "Error: cmake not found"; exit 1; }
command -v nasm >/dev/null 2>&1 || { echo "Error: nasm not found"; exit 1; }
echo "    rustc: $(rustc --version)"
echo "    cargo: $(cargo --version)"
echo "    cmake: $(cmake --version | head -n 1)"
echo "    nasm:  $(nasm --version | head -n 1) ($(command -v nasm))"

echo "==> Generating lockfile & running transitive license audit..."
cargo generate-lockfile --manifest-path "$MANIFEST_PATH"

cargo metadata --manifest-path "$MANIFEST_PATH" --format-version 1 | python3 -c '
import json, re, sys

meta = json.load(sys.stdin)
forbidden_re = re.compile(r"\b(A?GPL|LGPL|MPL|CC-BY-SA|EUPL)\b", re.IGNORECASE)

bad = []
packages = meta.get("packages", [])
for pkg in packages:
    name = pkg["name"]
    version = pkg["version"]
    lic = (pkg.get("license") or "").strip()
    if not lic:
        lic_file = pkg.get("license_file") or ""
        if not lic_file:
            bad.append((name, version, "<MISSING LICENSE>"))
        continue
    # Split disjunctive licenses ("OR" / "/"); require at least one permissive branch with no copyleft
    branches = [b.strip() for b in re.split(r"\s+OR\s+|\s*/\s*", lic) if b.strip()]
    if not any(not forbidden_re.search(branch) for branch in branches):
        bad.append((name, version, lic))

if bad:
    print("ERROR: Copyleft or missing license detected in dependency tree:", file=sys.stderr)
    for name, version, lic in bad:
        print(f"  - {name} {version}: {lic}", file=sys.stderr)
    sys.exit(1)

print(f"License audit PASSED (0 copyleft crates across {len(packages)} packages)")
'

echo "==> Building aarch64-apple-darwin..."
cargo build --manifest-path "$MANIFEST_PATH" --release --target aarch64-apple-darwin

echo "==> Building x86_64-apple-darwin..."
cargo build --manifest-path "$MANIFEST_PATH" --release --target x86_64-apple-darwin

ARM_LIB="$NATIVE_DIR/target/aarch64-apple-darwin/release/libimage_codec_kit.a"
X64_LIB="$NATIVE_DIR/target/x86_64-apple-darwin/release/libimage_codec_kit.a"

mkdir -p "$UNIVERSAL_DIR" "$OUT_DIR"
UNIVERSAL_LIB="$UNIVERSAL_DIR/libImageCodecKit.a"

echo "==> Creating universal static library with lipo..."
lipo -create "$ARM_LIB" "$X64_LIB" -output "$UNIVERSAL_LIB"
lipo -info "$UNIVERSAL_LIB"

echo "==> Creating XCFramework..."
rm -rf "$XCFRAMEWORK_PATH"
xcodebuild -create-xcframework \
    -library "$UNIVERSAL_LIB" \
    -headers "$INCLUDE_DIR" \
    -output "$XCFRAMEWORK_PATH"

echo "==> Verifying XCFramework slice architectures..."
lipo -info "$XCFRAMEWORK_PATH/macos-arm64_x86_64/libImageCodecKit.a"
echo "==> Done: $XCFRAMEWORK_PATH"
