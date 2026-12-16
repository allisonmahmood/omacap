#!/bin/bash
# Register a disposable, self-signed app only on a fresh GitHub-hosted desktop.
set -euo pipefail
if [[ ${RUNNER_ENVIRONMENT:-} != github-hosted || ${GITHUB_ACTIONS:-} != true ]]; then
  echo "Login item tests require a disposable GitHub-hosted Mac." >&2
  exit 1
fi
cd "$(dirname "$0")/.."
mkdir -p "$HOME/Applications"
work=$(mktemp -d "$HOME/Applications/turin-login.XXXXXX")
keychain=$work/test.keychain-db
cleanup() {
  security delete-keychain "$keychain" || true
  rm -rf -- "$work"
}
trap cleanup EXIT

# Like a release, use a certificate with no Apple Team ID. No production keys.
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj '/CN=Turin Login Test' \
  -addext 'extendedKeyUsage=codeSigning' -addext 'keyUsage=digitalSignature' \
  -keyout "$work/key" -out "$work/cert" 2>/dev/null
openssl pkcs12 -export -in "$work/cert" -inkey "$work/key" -out "$work/test.p12" \
  -passout pass:test -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg sha1
security create-keychain -p test "$keychain"
security unlock-keychain -p test "$keychain"
security import "$work/test.p12" -k "$keychain" -P test -T /usr/bin/codesign
security set-key-partition-list -S apple-tool:,apple: -s -k test "$keychain" >/dev/null

app=$work/Turin.app
exe=$app/Contents/MacOS/Turin
mkdir -p "$app/Contents/MacOS"
cp dist/Turin.app/Contents/Info.plist "$app/Contents/"
id=dev.omacap.TurinLoginTest
plutil -replace CFBundleIdentifier -string "$id" "$app/Contents/Info.plist"
xcrun clang++ -std=c++23 -fobjc-arc -framework AppKit -framework ServiceManagement \
  -Imacos/ui macos/ui/login-item.mm macos/tests/login-item.mm -o "$exe"
identity=$(openssl x509 -in "$work/cert" -outform DER | shasum -a 1 | cut -d' ' -f1)
codesign --force --timestamp=none --keychain "$keychain" --sign "$identity" "$app"
codesign --verify --strict "$app"
"$exe" decline
"$exe" relaunch
defaults delete "$id"
"$exe" accept
"$exe" relaunch
echo "Open at Login passed both choices, the menu toggle and relaunch after opting out."
