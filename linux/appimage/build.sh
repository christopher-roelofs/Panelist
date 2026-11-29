#!/bin/sh
# Builds build/appimage/Panelist-x86_64.AppImage from a release build.
#
# The AppImage brings its own libarchive (and the libraries it needs) but
# uses the system's glibc, GTK 3 and fonts: it runs on systems with a glibc
# at least as new as the one it was built on, so build on an old distro
# (e.g. Ubuntu 22.04) for a release.
#
# SKIP_BUILD=1 packages the existing release bundle without rebuilding.
set -eu
root="$(cd "$(dirname "$0")/../.." && pwd)"
out="$root/build/appimage"
appdir="$out/Panelist.AppDir"
tool="$out/tools/appimagetool"

cd "$root"
[ "${SKIP_BUILD:-}" = 1 ] || flutter build linux --release

rm -rf "$appdir"
mkdir -p "$appdir/app"
cp -a build/linux/x64/release/bundle/. "$appdir/app/"

# libarchive and what it links to, except glibc's own libraries.
lib="$(ldconfig -p | awk '/libarchive\.so\.13 .*x86-64/ {print $NF; exit}')"
[ -n "$lib" ] || { echo "libarchive.so.13 not found (install libarchive13)"; exit 1; }
cp -L "$lib" "$appdir/app/lib/"
ldd "$lib" | awk '$3 ~ /^\// {print $3}' | while read -r dep; do
  case "$(basename "$dep")" in
    libc.so*|libm.so*|libdl.so*|libpthread.so*|librt.so*|ld-linux*) ;;
    *) cp -L "$dep" "$appdir/app/lib/" ;;
  esac
done

cp linux/appimage/AppRun "$appdir/AppRun"
chmod +x "$appdir/AppRun"
cp linux/appimage/dev.panelist.panelist.desktop "$appdir/"
cp android/app/src/main/res/mipmap-xxxhdpi/ic_launcher.png \
  "$appdir/dev.panelist.panelist.png"

if command -v appimagetool >/dev/null 2>&1; then
  tool="$(command -v appimagetool)"
elif [ ! -x "$tool" ]; then
  mkdir -p "$(dirname "$tool")"
  curl -fsSL -o "$tool" \
    https://github.com/AppImage/appimagetool/releases/download/1.9.0/appimagetool-x86_64.AppImage
  chmod +x "$tool"
fi
ARCH=x86_64 APPIMAGE_EXTRACT_AND_RUN=1 "$tool" --no-appstream "$appdir" \
  "$out/Panelist-x86_64.AppImage"
echo "Built $out/Panelist-x86_64.AppImage"
