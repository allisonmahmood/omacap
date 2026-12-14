#!/usr/bin/env bash
# Run on the verifying desktop. Write real files, including the .db links
# repo-add creates, because both release assets and Pages need regular files.
set -euo pipefail
package=$(realpath -e "${1:?Pass the package to sign}")
out=${2:?Pass an output directory}
key=${TURIN_SIGNING_KEY:?Set TURIN_SIGNING_KEY to the full GPG fingerprint}
[[ $key =~ ^[0-9A-F]{40}$ ]]
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
mkdir -p "$out"
gpg --export-options export-minimal --export "$key" > "$out/turin.gpg"
test -s "$out/turin.gpg"
cp "$package" "$work/"
package=$work/${package##*/}
gpg --local-user "$key" --output "$package.sig" --detach-sign "$package"
repo-add --include-sigs --sign --key "$key" "$work/turin.db.tar.gz" "$package"
cp -L "$package.sig" "$work"/turin.{db,files}{,.sig} "$out/"
sed "s/@FINGERPRINT@/$key/" "$(dirname "$0")/install.sh.in" > "$out/install.sh"
