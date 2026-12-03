#!/bin/sh
# Packs sota-actualizer as an opkg package without the podkop dependency of SOTA's own package, so
# it installs next to Forkop: ./package.sh [output directory]
set -eu
here=$(cd "$(dirname "$0")" && pwd)
out=$(mkdir -p "${1:-$here/dist}" && cd "${1:-$here/dist}" && pwd)
version=0.7.20-r1
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

mkdir -p "$work/data/usr/bin" "$work/control"
cp "$here/sota-actualizer" "$work/data/usr/bin/sota-actualizer"
chmod 755 "$work/data/usr/bin/sota-actualizer"
cat > "$work/control/control" <<EOF
Package: sota-actualizer
Version: $version
Depends: libc
Section: net
Architecture: all
Installed-Size: $(wc -c < "$here/sota-actualizer")
Maintainer: Cat Connect Oy
Description: Sota Connect API address actualization helper (aarch64 only), repacked for Forkop
EOF
echo 2.0 > "$work/debian-binary"
tar --owner=0 --group=0 --numeric-owner -C "$work/data" -czf "$work/data.tar.gz" .
tar --owner=0 --group=0 --numeric-owner -C "$work/control" -czf "$work/control.tar.gz" .
file="$out/sota-actualizer_${version}_aarch64.ipk"
tar --owner=0 --group=0 --numeric-owner -C "$work" -czf "$file" ./debian-binary ./control.tar.gz ./data.tar.gz
echo "$file"
