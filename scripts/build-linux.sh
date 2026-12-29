#!/bin/bash
# builds the linux cli (yuzu) and packs dist/yuzu-<version>-linux-<arch>.tar.gz and a .deb.
# usage: scripts/build-linux.sh [--skip-tests]
# needs a swift toolchain (swiftly or swift.org tarball). the mac app uses scripts/build.sh instead.
# release builds run in the swift:<version>-jammy image so the binary works on glibc 2.35 and newer.
set -euo pipefail
cd "$(dirname "$0")/.."
version=$(sed -n 's/.*MARKETING_VERSION: "\(.*\)"/\1/p' project.yml | head -1)
arch=$(uname -m)
debarch=$([ "$arch" = x86_64 ] && echo amd64 || echo arm64)

[ "${1:-}" = "--skip-tests" ] || swift test
# gold does not always search gcc's libdir; static Swift linking needs -lstdc++
if command -v g++ >/dev/null 2>&1; then
  gcc_lib=$(dirname "$(g++ -print-file-name=libstdc++.so)")
  export LIBRARY_PATH="${gcc_lib}${LIBRARY_PATH:+:$LIBRARY_PATH}"
fi
swift build -c release --static-swift-stdlib --product yuzu
bin=$(swift build -c release --show-bin-path)/yuzu
strip "$bin" 2>/dev/null || true

stage=build/linux/yuzu-$version-linux-$arch
rm -rf build/linux && mkdir -p "$stage/bin" "$stage/share/applications" "$stage/share/icons/hicolor/512x512/apps" "$stage/share/yuzu" dist
cp "$bin" "$stage/bin/yuzu"
cp linux/packaging/yuzu.desktop "$stage/share/applications/"
cp linux/packaging/yuzu.png "$stage/share/icons/hicolor/512x512/apps/yuzu.png"
cp linux/packaging/nautilus-script "$stage/share/yuzu/"
cp linux/packaging/install.sh LICENSE "$stage/"
cli_version=$("$stage/bin/yuzu" --version)
echo "$cli_version"
echo "$cli_version" | grep -q "$version" || { echo "cli version '$cli_version' does not match project.yml $version"; exit 1; }

tarball=dist/yuzu-$version-linux-$arch.tar.gz
tar -C build/linux -czf "$tarball" "yuzu-$version-linux-$arch"

if command -v dpkg-deb >/dev/null 2>&1; then
  # The binary only runs on a glibc at least as new as the build machine's, so say so in Depends.
  libc_dep=libc6
  if command -v objdump >/dev/null 2>&1; then
    glibc_min=$(objdump -T "$bin" | grep -o 'GLIBC_[0-9][0-9.]*' | sed 's/GLIBC_//' | sort -uV | tail -1)
    [ -n "$glibc_min" ] && libc_dep="libc6 (>= $glibc_min)"
  fi
  deb=build/linux/deb
  mkdir -p "$deb/DEBIAN" "$deb/usr/bin" "$deb/usr/share/applications" "$deb/usr/share/icons/hicolor/512x512/apps" "$deb/usr/share/yuzu"
  cp "$bin" "$deb/usr/bin/yuzu"
  cp linux/packaging/yuzu.desktop "$deb/usr/share/applications/"
  cp linux/packaging/yuzu.png "$deb/usr/share/icons/hicolor/512x512/apps/"
  cp linux/packaging/nautilus-script "$deb/usr/share/yuzu/"
  cat > "$deb/DEBIAN/control" <<CTL
Package: yuzu
Version: $version
Architecture: $debarch
Maintainer: Sreecharan Desu <noreply@github.com>
Depends: $libc_dep, libstdc++6
Recommends: ffmpeg, imagemagick, librsvg2-bin, libheif-plugin-libde265, libheif-plugin-aomenc, pandoc, poppler-utils, zip, unzip, zenity | kdialog, libnotify-bin
Suggests: libreoffice-writer, libreoffice-calc, libreoffice-impress, libreoffice-draw
Section: utils
Priority: optional
Homepage: https://github.com/sreecharan-desu/yuzu
Description: convert files and save the result next to the original
 command line and file manager front end for yuzu on linux.
CTL
  dpkg-deb --root-owner-group --build "$deb" "dist/yuzu_${version}_${debarch}.deb" >/dev/null
fi

(cd dist && sha256sum yuzu-*.tar.gz yuzu_*.deb 2>/dev/null > yuzu-linux.sha256 || true)
ls -l dist/
