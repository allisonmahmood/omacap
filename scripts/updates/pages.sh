#!/usr/bin/env bash
# Build the entire Pages artifact before switching feeds. A cached pacman DB
# can still name an older package after a deployment, so keep two predecessors.
set -euo pipefail
tag=${1:?Pass the latest release tag}
[[ $tag =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]
version=${tag#v}
[[ $(gh release view --json tagName --jq .tagName) == "$tag" ]]
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
package=turin-$version-1-x86_64.pkg.tar.zst
files=(turin.gpg turin.{db,files}{,.sig} "$package" "$package.sig" appcast.xml install.sh)
dmg=Turin-$version-arm64.dmg
if [[ ${2:-} == --check ]]; then
  for file in "${files[@]}"; do
    curl -fsSL --retry 2 --max-time 60 "https://allisonmahmood.github.io/turin/$file" -o "$work/$file"
  done
  curl -fsSL --retry 2 --max-time 90 \
    "https://github.com/allisonmahmood/turin/releases/download/$tag/$dmg" -o "$work/$dmg"
else
  gh release download "$tag" --dir "$work"
  grep -q "^Turin $version " "$work/VERIFICATION.txt"
fi
scripts/updates/verify-repo.sh "$work" "$version"
scripts/updates/verify-appcast.py "$work" "$version"
if [[ ${2:-} == --check ]]; then exit 0; fi

mkdir site
for file in "${files[@]}"; do cp "$work/$file" site/; done
older=$(gh api 'repos/{owner}/{repo}/releases?per_page=30' --jq \
  '[.[] | select(.draft == false and .prerelease == false) |
  select(any(.assets[]; .name == "turin.db")) | .tag_name][]' |
  awk -v latest="$tag" '$0 != latest && ++count <= 2')
for old in $older; do
  [[ $old =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ && $old != "$tag" ]]
  previous=turin-${old#v}-1-x86_64.pkg.tar.zst
  gh release download "$old" --dir site --pattern "$previous" --pattern "$previous.sig"
  gpgv --keyring "$work/turin.gpg" "site/$previous.sig" "site/$previous"
done
[[ $(gh release view --json tagName --jq .tagName) == "$tag" ]]
