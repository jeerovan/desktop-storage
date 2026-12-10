#!/usr/bin/env bash
# Build on the oldest Linux distribution you intend to support. See README.md.
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
cd "$root"
fail() { printf '%s\n' "$*" >&2; exit 1; }
[[ $(uname -s) == Linux && $(uname -m) == x86_64 ]] || fail "Run this script on x86_64 Linux."
for tool in flutter curl sha256sum patchelf desktop-file-validate dpkg-architecture pkg-config; do
  command -v "$tool" >/dev/null || fail "Missing $tool. See the AppImage prerequisites in README.md."
done
pkg-config --exists gtk+-3.0 libsecret-1 || fail "Install the GTK 3 and libsecret development packages."

id=one.jeero.storage
version=$(awk '$1 == "version:" {print $2; exit}' pubspec.yaml)
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+([.+-][[:alnum:].-]+)*$ ]] || fail "Invalid or missing version in pubspec.yaml."
out="$root/build/distribution"
mkdir -p "$out"
work=$(mktemp -d "$out/.appimage.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
cache="${XDG_CACHE_HOME:-$HOME/.cache}/desktop-storage/appimage-tools"
mkdir -p "$cache"
cache=$(cd "$cache" && pwd -P)

# Verify cached tools on every build and only publish completed downloads.
fetch() {
  local name=$1 url=$2 digest=$3
  if ! (cd "$cache" && printf '%s  %s\n' "$digest" "$name" | sha256sum --check --status) 2>/dev/null; then
    curl --fail --location --show-error --silent --retry 3 --connect-timeout 15 "$url" -o "$work/$name"
    (cd "$work" && printf '%s  %s\n' "$digest" "$name" | sha256sum --check --status) || fail "Checksum mismatch for $name"
    chmod +x "$work/$name"
    mv -f -- "$work/$name" "$cache/$name"
  fi
}

flutter pub get --enforce-lockfile
flutter build linux --release --no-pub
bundle="$root/build/linux/x64/release/bundle"
[[ -x "$bundle/desktop_storage" && -x "$bundle/lib/storage_fs" && -s "$bundle/lib/libapp.so" && -s "$bundle/data/icudtl.dat" ]] || fail "Incomplete Flutter release bundle."

fetch linuxdeploy-20251107-x86_64.AppImage \
  https://github.com/linuxdeploy/linuxdeploy/releases/download/1-alpha-20251107-1/linuxdeploy-x86_64.AppImage \
  c20cd71e3a4e3b80c3483cef793cda3f4e990aca14014d23c544ca3ce1270b4d
fetch linuxdeploy-plugin-gtk-7a3fbc3.sh \
  https://raw.githubusercontent.com/linuxdeploy/linuxdeploy-plugin-gtk/7a3fbc31a9e5075073ff8790f26effbac5f84453/linuxdeploy-plugin-gtk.sh \
  b0f4cbc684a0103a9651f0955b635eaea0096b3a66c0f5a2c2aa337960375171
fetch runtime-20251108-x86_64 \
  https://github.com/AppImage/type2-runtime/releases/download/20251108/runtime-x86_64 \
  2fca8b443c92510f1483a883f60061ad09b46b978b2631c807cd873a47ec260d

appdir="$work/AppDir"
mkdir -p "$appdir/usr/bin"
cp -a "$bundle/." "$appdir/usr/bin/"
# linuxdeploy collects shared libraries in usr/lib. Flutter and the Dart helper
# lookup both expect lib/ beside the runner, including the executable storage_fs.
mv "$appdir/usr/bin/lib" "$appdir/usr/lib"
ln -s ../lib "$appdir/usr/bin/lib"
install -Dm644 LICENSE "$appdir/usr/share/doc/$id/LICENSE"
install -m644 macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_256.png "$work/$id.png"
cat > "$work/$id.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=Desktop Storage
Comment=Explore disk usage and identify folders to clean up
Exec=desktop_storage
Icon=$id
StartupWMClass=$id
Categories=Utility;FileTools;
Terminal=false
EOF
desktop-file-validate "$work/$id.desktop"

# Extract the build tool so packaging also works in builders without FUSE.
cd "$work"
"$cache/linuxdeploy-20251107-x86_64.AppImage" --appimage-extract >/dev/null
ln -s "$cache/linuxdeploy-plugin-gtk-7a3fbc3.sh" "$work/linuxdeploy-plugin-gtk.sh"
export PATH="$work:$PATH"
export DEPLOY_GTK_VERSION=3 NO_STRIP=1 ARCH=x86_64
export LDAI_RUNTIME_FILE="$cache/runtime-20251108-x86_64"
filename="Desktop-Storage-${version}-x86_64.AppImage"
export LDAI_OUTPUT="$work/$filename"
"$work/squashfs-root/AppRun" --appdir "$appdir" \
  --deploy-deps-only "$appdir/usr/lib/storage_fs" \
  --desktop-file "$work/$id.desktop" --icon-file "$work/$id.png" \
  --plugin gtk --output appimage
test -x "$work/$filename"
# Inspect the generated image, independently of the staging tree.
mkdir verify
(cd verify && "$work/$filename" --appimage-extract >/dev/null)
image="$work/verify/squashfs-root"
test -x "$image/AppRun"
test -x "$image/usr/bin/desktop_storage"
test -s "$image/usr/bin/lib/libapp.so"
test -s "$image/usr/bin/data/icudtl.dat"
test -s "$image/$id.png"
desktop-file-validate "$image/$id.desktop"
LD_LIBRARY_PATH="$image/usr/lib" "$image/usr/bin/lib/storage_fs" volumes > "$work/volumes"
test -s "$work/volumes"
mv -f -- "$work/$filename" "$out/$filename"
printf 'Built %s\n' "$out/$filename"
