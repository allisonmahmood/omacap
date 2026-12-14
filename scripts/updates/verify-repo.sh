#!/usr/bin/env bash
# Check the repository without changing the verifier's pacman keyring or config.
set -euo pipefail
here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
cd "${1:?Pass the asset directory}"
version=${2:?Pass the version}
key=${TURIN_SIGNING_KEY:?Set the Turin GPG fingerprint}
[[ $key =~ ^[0-9A-F]{40}$ ]]
package=turin-$version-1-x86_64.pkg.tar.zst
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
actual=$(gpg --homedir "$work" --batch --with-colons --show-keys turin.gpg |
  awk -F: '$1=="pub"{primary=1} primary && $1=="fpr"{print $10; primary=0}')
[[ $actual == "$key" ]] || { echo "Unexpected signing key" >&2; exit 1; }
for file in "$package" turin.db turin.files; do
  gpgv --keyring "$PWD/turin.gpg" "$file.sig" "$file"
done
sed "s/@FINGERPRINT@/$key/" "$here/install.sh.in" | cmp - install.sh
# Check what pacman will request, including the embedded package signature.
for db in turin.db turin.files; do
  bsdtar -xOf "$db" "turin-$version-1/desc" > "$work/desc"
  grep -Fxq "$package" "$work/desc"
  grep -Fxq "$(sha256sum "$package" | cut -d' ' -f1)" "$work/desc"
  grep -Fxq "$(base64 -w0 "$package.sig")" "$work/desc"
done
