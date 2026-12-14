#!/bin/bash
# Sign exactly one final DMG. An optional temporary key file and URL are for CI.
set -euo pipefail
repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
tools=${BUILD_DIR:-$repo/build-macos}/sparkle/bin
version=$(cat "$repo/VERSION")
name=Turin-$version-arm64.dmg
url=${2:-https://github.com/allisonmahmood/turin/releases/download/v$version/}
signer=(--account turin)
if [[ -n ${1:-} ]]; then signer=(--ed-key-file "$1"); fi
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
cp "$repo/dist/$name" "$work/"
"$tools/generate_appcast" "${signer[@]}" --download-url-prefix "$url" "$work"
"$tools/sign_update" "${signer[@]}" --verify "$work/appcast.xml"
signature=$(xmllint --xpath 'string(/rss/channel/item/enclosure/@*[local-name()="edSignature"])' "$work/appcast.xml")
test -n "$signature"
"$tools/sign_update" "${signer[@]}" --verify "$work/$name" "$signature"
mv "$work/appcast.xml" "$repo/dist/"
