#!/usr/bin/env bash
# Run only in a disposable Arch container. Use the actual public OmaCap
# and this build's package, with a signing key that dies with the test.
set -euo pipefail
[[ -f /.dockerenv || -f /run/.containerenv ]] || exit 1
version=$(cat VERSION)
package=turin-$version-1-x86_64.pkg.tar.zst
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
chmod 755 "$work"
mkdir -m700 "$work/keys"
mkdir "$work/site"
site=$work/site
cp "dist/$package" "$site/"
export GNUPGHOME=$work/keys
gpg --batch --passphrase '' --quick-generate-key 'Turin CI' ed25519 sign 1d
export TURIN_SIGNING_KEY
TURIN_SIGNING_KEY=$(gpg --list-keys --with-colons | awk -F: '$1=="fpr"{print $10}')
scripts/updates/sign-repo.sh "$site/$package" "$site"
scripts/updates/verify-repo.sh "$site" "$version"
unset GNUPGHOME

previous=omacap-0.2.2-1-x86_64.pkg.tar.zst
curl -fsSL --retry 3 "https://github.com/allisonmahmood/turin/releases/download/v0.2.2/$previous" -o "$work/$previous"
echo "c4d6739bacd19581d1468633c39e484561e1efff5c3b35c9e3fcbe3047ce314c  $work/$previous" | sha256sum -c -

sed -i "s|^server=.*|server='file://$site'|" "$site/install.sh"
pacman-key --init
bash "$site/install.sh" --enable
# Omarchy rewrites this file before running the hook.
sed -i '/^Include = .*turin.conf$/d' /etc/pacman.conf
for _ in 1 2; do bash "$HOME/.config/omarchy/hooks/pre-refresh-pacman.d/turin"; done
test "$(pacman-conf --repo-list | grep -cx turin)" = 1
# Prove a new machine can resolve the signed package with just its declared
# dependencies before testing the transition from the old package name.
pacman -Syu --noconfirm turin
pacman -R --noconfirm turin
pacman -U --noconfirm "$work/$previous"
pacman -Syu --noconfirm
test "$(pacman -Q turin)" = "turin $version-1"
if pacman -Qq | grep -Fx omacap; then exit 1; fi
test /usr/bin/omacap -ef /usr/bin/turin
# An invalid database must be rejected. Recovery cannot need a working feed.
printf x >> "$site/turin.db"
if pacman -Syy; then echo 'Accepted corrupt database!' >&2; exit 1; fi
bash "$site/install.sh" --disable
pacman -Syy
