#!/usr/bin/env bash
# Builds, tests and packages OmaCap.app into dist/: a standalone arm64 bundle with Qt deployed,
# signed inside-out, proven by verify-bundle.sh, then a drag-to-Applications disk image,
# dist/OmaCap-VERSION-arm64.dmg.
# Usage: scripts/macos/package.sh [--no-build] [--no-test]
#   --no-build  package the app already in $BUILD_DIR (default build-macos/)
#   --no-test   build without running omacap-mac-tests
# Signing: $OMACAP_CODESIGN_IDENTITY, else "OmaCap Local Signing" if a keychain has it, else ad
# hoc. $OMACAP_SIGN_KEYCHAIN names a keychain outside the search list to find the identity in.
set -euo pipefail
here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
repo=$(cd -- "$here/../.." && pwd)
build=${BUILD_DIR:-$repo/build-macos}
dist=$repo/dist

build_step=1
tests=1
for arg in "$@"; do
  case $arg in
    --no-build) build_step=0 ;;
    --no-test) tests=0 ;;
    *)
      echo 'Usage: package.sh [--no-build] [--no-test]' >&2
      exit 2
      ;;
  esac
done

version=$(cat "$repo/VERSION")
if [[ ! $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo 'VERSION must contain a version such as 0.1.0.' >&2
  exit 1
fi
if ((build_step)); then
  if ((tests)); then "$here/build.sh"; else "$here/build.sh" --no-test; fi
fi

built=$build/macos/OmaCap.app
built_version=$(plutil -extract CFBundleShortVersionString raw -o - "$built/Contents/Info.plist")
if [[ $built_version != "$version" ]]; then
  echo "$built is $built_version, VERSION is $version: rebuild without --no-build." >&2
  exit 1
fi
# Deploy from the Qt the app was built against.
qt=$(cd -- "$(sed -n 's/^Qt6_DIR:PATH=//p' "$build/CMakeCache.txt")/../../.." && pwd)

app=$dist/OmaCap.app
dmg=$dist/OmaCap-$version-arm64.dmg
mkdir -p "$dist"
rm -rf -- "$app" "$dmg" "$dmg.sha256"
ditto "$built" "$app"

# Qt's frameworks and plugins. The offscreen platform plugin goes in first, as an extra
# executable, so macdeployqt points it at the bundled frameworks the way it does libqcocoa:
# it is what --self-check and verify-bundle.sh render with.
echo '==> Deploying Qt'
mkdir -p "$app/Contents/PlugIns/platforms"
cp "$qt/plugins/platforms/libqoffscreen.dylib" "$app/Contents/PlugIns/platforms/"
"$qt/bin/macdeployqt" "$app" -no-codesign \
  -executable="$app/Contents/PlugIns/platforms/libqoffscreen.dylib"
# QtNetwork brings TLS and network-information plugins, but OmaCap opens no connections. No SQL.
rm -rf -- "$app/Contents/PlugIns/"{tls,networkinformation,sqldrivers}
echo "    plugins: $(cd "$app/Contents/PlugIns" && find . -name '*.dylib' | sed 's|^\./||' | sort | tr '\n' ' ')"

# Official Qt is universal; the app is arm64 only, so its copy of Qt need not carry x86_64.
echo '==> Thinning to arm64'
while IFS= read -r -d '' file; do
  if [[ $(file -b "$file") == Mach-O* && $(lipo -archs "$file") != arm64 ]]; then
    lipo -thin arm64 "$file" -output "$file.arm64"
    mv -- "$file.arm64" "$file"
  fi
done < <(find "$app" -type f -print0)

identity=${OMACAP_CODESIGN_IDENTITY:-}
keychain=${OMACAP_SIGN_KEYCHAIN:-}
if [[ -z $identity ]]; then
  # Self-signed, so `find-identity -v`, which lists trusted identities only, never shows it.
  identity=$(security find-identity -p codesigning ${keychain:+"$keychain"} 2> /dev/null |
    awk '/"OmaCap Local Signing"/ && !found { print $2; found = 1 }' || true)
fi
if [[ -z $identity ]]; then
  identity=-
  cat >&2 << 'EOF'

WARNING: no "OmaCap Local Signing" identity found, so OmaCap.app is signed ad hoc.
macOS ties Screen Recording permission to the signature: an ad-hoc app loses it on every
rebuild. Set OMACAP_CODESIGN_IDENTITY (and OMACAP_SIGN_KEYCHAIN for a keychain outside the
search list) to keep it. See docs/verifying.md.

EOF
fi
# No hardened runtime: that is for notarized Developer ID builds, and a self-signed one keeps a
# stable designated requirement without it.
sign=(codesign --force --timestamp=none --sign "$identity")
if [[ -n $keychain && $identity != - ]]; then
  sign+=(--keychain "$keychain")
fi
echo "==> Signing inside-out as $identity"
while IFS= read -r -d '' library; do
  "${sign[@]}" "$library"
done < <(find "$app/Contents/PlugIns" "$app/Contents/Frameworks" -type f \( -name '*.dylib' -o -name '*.so' \) -print0)
for framework in "$app"/Contents/Frameworks/*.framework; do
  "${sign[@]}" "$framework"
done
"${sign[@]}" "$app"

echo '==> Verifying the bundle'
"$here/verify-bundle.sh" "$app"

echo '==> Making the disk image'
root=$(mktemp -d)
mount=$(mktemp -d)
cleanup() {
  hdiutil detach -quiet "$mount" 2> /dev/null || true
  rm -rf -- "$root" "$mount"
}
trap cleanup EXIT
ditto "$app" "$root/OmaCap.app"
ln -s /Applications "$root/Applications"
hdiutil create -quiet -volname OmaCap -srcfolder "$root" -ov -format UDZO "$dmg"
# What ships is the image: its copy must keep the signature and the Applications link.
hdiutil attach -quiet -readonly -nobrowse -noautoopen -mountpoint "$mount" "$dmg"
codesign --verify --deep --strict "$mount/OmaCap.app"
if [[ ! -L $mount/Applications ]]; then
  echo "$dmg has no Applications link." >&2
  exit 1
fi
hdiutil detach -quiet "$mount"
(cd "$dist" && shasum -a 256 "$(basename "$dmg")" > "$(basename "$dmg").sha256")

app_bytes=$(find "$app" -type f -exec stat -f %z {} + | awk '{ total += $1 } END { print total }')
dmg_bytes=$(stat -f %z "$dmg")
echo
printf '%s  %s (%s bytes)\n' "$(du -sh "$app" | cut -f1)" "$app" "$app_bytes"
printf '%s  %s (%s bytes)\n' "$(du -sh "$dmg" | cut -f1)" "$dmg" "$dmg_bytes"
echo "SHA-256 $(cut -d' ' -f1 "$dmg.sha256")"
