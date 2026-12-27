#!/usr/bin/env bash
set -euo pipefail

# Builds a portable x86_64 Type 2 AppImage of rig using a static musl Zig binary.
# Works on any Linux distro with FUSE 2/3 (/dev/fuse) or via --appimage-extract-and-run.

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT_DIR="${1:-$ROOT_DIR/dist}"
APPDIR="$OUT_DIR/rig.AppDir"
OUT_APPIMAGE="$OUT_DIR/rig-x86_64.AppImage"
RUNTIME_URL="https://github.com/AppImage/type2-runtime/releases/download/20251108/runtime-x86_64"
RUNTIME_CACHE="$OUT_DIR/runtime-x86_64"

mkdir -p "$OUT_DIR"
rm -rf "$APPDIR"
mkdir -p "$APPDIR/usr/bin"

echo "==> Building static x86_64-linux-musl binary..."
(cd "$ROOT_DIR" && zig build -Dtarget=x86_64-linux-musl -Doptimize=ReleaseSafe)

cp "$ROOT_DIR/zig-out/bin/rig" "$APPDIR/usr/bin/rig"
cp "$ROOT_DIR/packaging/rig.desktop" "$APPDIR/rig.desktop"
cp "$ROOT_DIR/packaging/rig.svg" "$APPDIR/rig.svg"
ln -sf rig.svg "$APPDIR/.DirIcon"

cat > "$APPDIR/AppRun" <<'EOF'
#!/bin/sh
HERE="$(dirname "$(readlink -f "$0")")"
exec "$HERE/usr/bin/rig" "$@"
EOF
chmod +x "$APPDIR/AppRun" "$APPDIR/usr/bin/rig"

if command -v appimagetool >/dev/null 2>&1; then
    echo "==> Packaging with appimagetool..."
    ARCH=x86_64 appimagetool "$APPDIR" "$OUT_APPIMAGE"
else
    if ! command -v mksquashfs >/dev/null 2>&1; then
        echo "error: neither 'appimagetool' nor 'mksquashfs' found in PATH" >&2
        exit 1
    fi
    if [ ! -f "$RUNTIME_CACHE" ]; then
        echo "==> Downloading official AppImage Type 2 static runtime..."
        curl -fL "$RUNTIME_URL" -o "$RUNTIME_CACHE"
    fi
    echo "==> Building squashfs payload and assembling AppImage..."
    SQUASH="$OUT_DIR/rig.squashfs"
    rm -f "$SQUASH" "$OUT_APPIMAGE"
    mksquashfs "$APPDIR" "$SQUASH" -root-owned -noappend -comp gzip -quiet
    cat "$RUNTIME_CACHE" "$SQUASH" > "$OUT_APPIMAGE"
    chmod +x "$OUT_APPIMAGE"
    rm -f "$SQUASH"
fi

echo "==> Created $OUT_APPIMAGE"
