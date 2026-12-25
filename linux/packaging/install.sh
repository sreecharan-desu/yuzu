#!/bin/sh
# installs yuzu for the current user into ~/.local (no sudo).
set -eu
here=$(cd "$(dirname "$0")" && pwd)
prefix=${PREFIX:-$HOME/.local}
install -Dm755 "$here/bin/yuzu" "$prefix/bin/yuzu"
install -Dm644 "$here/share/applications/yuzu.desktop" "$prefix/share/applications/yuzu.desktop"
install -Dm644 "$here/share/icons/hicolor/512x512/apps/yuzu.png" "$prefix/share/icons/hicolor/512x512/apps/yuzu.png"
# Open With must find the binary even when ~/.local/bin is not on the desktop PATH.
desktop="$prefix/share/applications/yuzu.desktop"
tmp=$(mktemp)
sed "s|^Exec=.*|Exec=\"$prefix/bin/yuzu\" pick %F|" "$desktop" > "$tmp"
mv "$tmp" "$desktop"
if [ -d "$HOME/.local/share/nautilus" ] || command -v nautilus >/dev/null 2>&1; then
  script="$HOME/.local/share/nautilus/scripts/Convert with Yuzu"
  mkdir -p "$(dirname "$script")"
  cat > "$script" <<EOF
#!/bin/sh
exec "$prefix/bin/yuzu" pick "\$@"
EOF
  chmod 755 "$script"
fi
command -v update-desktop-database >/dev/null 2>&1 && update-desktop-database "$prefix/share/applications" || true
echo "installed yuzu to $prefix/bin/yuzu"
case ":$PATH:" in *":$prefix/bin:"*) ;; *) echo "add $prefix/bin to PATH to run yuzu from a terminal";; esac
if ! "$prefix/bin/yuzu" doctor; then
  echo "some conversions need the packages named above. image and media tools are separate from libreoffice."
fi
