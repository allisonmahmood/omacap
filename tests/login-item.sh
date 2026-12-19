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
trap 'rm -rf -- "$work"' EXIT

# The hosted Mac's codesign can't use our untrusted test identity. Sign from
# files and let Apple's codesign verify each build, without changing trust.
archive=apple-codesign-0.29.0-aarch64-apple-darwin.tar.gz
sha256=d1a532150adaf90048260d76359261aa716abafc45c53c5dc18845029184334a
curl -fsSL --retry 3 -o "$work/$archive" \
  "https://github.com/indygreg/apple-platform-rs/releases/download/apple-codesign/0.29.0/$archive"
echo "$sha256  $work/$archive" | shasum -a 256 -c -
tar -xzf "$work/$archive" -C "$work" --strip-components=1
# Define the same extensions as the release certificate once. Some runner
# configurations add their own critical CA constraints to `req -x509`.
cat > "$work/signing.cnf" <<'CERT'
[req]
prompt = no
distinguished_name = subject
x509_extensions = signing
[subject]
CN = Turin Login Test
[signing]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
subjectKeyIdentifier = hash
CERT
openssl req -config "$work/signing.cnf" -x509 -newkey rsa:2048 -nodes -days 1 \
  -keyout "$work/key" -out "$work/cert"

app=$work/Turin.app
exe=$app/Contents/MacOS/Turin
mkdir -p "$app/Contents/MacOS"
cp dist/Turin.app/Contents/Info.plist "$app/Contents/"
id=dev.omacap.TurinLoginTest
plutil -replace CFBundleIdentifier -string "$id" "$app/Contents/Info.plist"
xcrun clang++ -std=c++23 -fobjc-arc -framework AppKit -framework ServiceManagement \
  -Imacos/ui macos/ui/login-item.mm macos/tests/login-item.mm -o "$exe"
# Match a release's designated requirement, with a disposable bundle ID and certificate.
identity=$(openssl x509 -in "$work/cert" -outform DER | shasum -a 1 | awk '{print $1}')
requirement="=identifier \"$id\" and certificate leaf = H\"$identity\""
csreq -r "$requirement" -b "$work/requirement"
sign_app() {
  "$work/rcodesign" sign --timestamp-url none --pem-file "$work/cert" --pem-file "$work/key" \
    --code-requirements-file "$work/requirement" "$app"
  codesign --verify --verbose --strict -R "$requirement" "$app"
}
sign_app
"$exe" decline
"$exe" relaunch
defaults delete "$id"
"$exe" accept
# The next version has a different code signature but the same designated requirement.
plutil -replace CFBundleVersion -string 9.9.9 "$app/Contents/Info.plist"
sign_app
"$exe" updated
"$exe" relaunch
echo "Open at Login passed both choices, a re-signed build, the menu toggle and opt-out."
