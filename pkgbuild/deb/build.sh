#!/bin/sh
# Builds auspex and a .deb for the Ubuntu (or Debian) release this runs on.
# bin/deb runs it inside a clean ubuntu:<release> container; it also works
# directly on an Ubuntu machine with the build packages below installed.
set -eu

ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)"
OUT="${1:-$ROOT/dist}"
APPVER="$(sed -n 's/^pkgver=//p' "$ROOT/pkgbuild/PKGBUILD")"
. /etc/os-release
ARCH="$(dpkg --print-architecture)"

"$ROOT/bin/build" > /dev/null

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
install -Dm755 "$ROOT/build/auspex" "$STAGE/usr/bin/auspex"
install -Dm644 "$ROOT/LICENSE" "$STAGE/usr/share/doc/auspex/copyright"
install -Dm644 "$ROOT/pkgbuild/auspex.svg" "$STAGE/usr/share/icons/hicolor/scalable/apps/auspex.svg"
install -Dm644 "$ROOT/pkgbuild/auspex.desktop" "$STAGE/usr/share/applications/auspex.desktop"
install -Dm644 "$ROOT/pkgbuild/auspex-record.service" "$STAGE/usr/lib/systemd/user/auspex-record.service"

# The shared libraries the binary links, named the way this release names
# them (24.04 renamed most of Qt's to *t64), plus the QML modules and the
# SQLite driver it loads at run time, which no linker can see.
WORK="$(mktemp -d)"
mkdir -p "$WORK/debian"
printf 'Source: auspex\n\nPackage: auspex\nArchitecture: any\n' > "$WORK/debian/control"
LIBS="$(cd "$WORK" && dpkg-shlibdeps -O "$STAGE/usr/bin/auspex" 2>/dev/null | sed -n 's/^shlibs:Depends=//p')"
rm -rf "$WORK"
# Qt's X11 and offscreen display plugins: part of libqt6gui6 on 24.04 and
# later, a package of their own (qt6-qpa-plugins) on 22.04.
PLATFORM="$(dpkg -S '*/platforms/libqxcb.so' 2>/dev/null | cut -d: -f1 | head -1)"
[ -n "$PLATFORM" ] && LIBS="$LIBS, $PLATFORM"
RUNTIME="libqt6sql6-sqlite, qml6-module-qtquick, qml6-module-qtquick-controls, qml6-module-qtquick-layouts, qml6-module-qtquick-window, qml6-module-qtquick-templates, qml6-module-qtqml-workerscript, openssh-client"

mkdir -p "$STAGE/DEBIAN"
cat > "$STAGE/DEBIAN/control" <<CONTROL
Package: auspex
Version: $APPVER-1~${ID}${VERSION_ID}
Architecture: $ARCH
Maintainer: auspex <noreply@localhost>
Depends: $LIBS, $RUNTIME
Recommends: qt6-wayland, python3
Section: admin
Priority: optional
Description: Watch CPU, GPU, NPU and unified memory on another machine over SSH
 auspex pipes a small Python agent to a host over SSH and shows its CPU,
 GPU, NPU, memory, disk and network live, with a year of GPU history.
 Nothing is installed on the watched host.
CONTROL

mkdir -p "$OUT"
DEB="$OUT/auspex_${APPVER}-1~${ID}${VERSION_ID}_${ARCH}.deb"
dpkg-deb --root-owner-group --build "$STAGE" "$DEB" >/dev/null
echo "$DEB"
