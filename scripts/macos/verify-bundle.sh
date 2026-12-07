#!/usr/bin/env bash
# Proves an OmaCap.app stands alone, so it runs on a Mac that has never seen a build:
#   1. every library and rpath in every Mach-O resolves inside the bundle or to the system
#   2. every Mach-O is arm64 only, for macOS 15.0 or earlier
#   3. the signature verifies (--deep --strict)
#   4. the bundle renders a screenshot offscreen (--self-check) and dyld loads nothing from
#      outside the bundle, /System or /usr/lib while it does
#   5. Info.plist names dev.omacap.OmaCap as a menu bar app (LSUIElement)
# Runs every check, then exits 1 if any failed.
# Usage: scripts/macos/verify-bundle.sh path/to/OmaCap.app
set -euo pipefail

if [[ $# -ne 1 || ! -x $1/Contents/MacOS/OmaCap ]]; then
  echo 'Usage: verify-bundle.sh path/to/OmaCap.app' >&2
  exit 2
fi
# Physical path: dyld reports the files it loads by their real paths.
app=$(cd -- "$1" && pwd -P)
exe=$app/Contents/MacOS/OmaCap
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
failed=0

# Prints check $1's result: ok, or FAIL followed by $3, the problems one per line.
report() {
  if [[ -z $3 ]]; then
    printf 'ok    %s. %s\n' "$1" "$2"
  else
    printf 'FAIL  %s. %s\n' "$1" "$2"
    printf '%s' "$3" | sed 's/^/        /'
    failed=$((failed + 1))
  fi
}

# Prints what dyld reads from Mach-O $1: "load NAME" per library, "rpath PATH" per rpath.
load_commands() {
  otool -l "$1" | awk '
    $1 == "cmd" { cmd = $2 }
    $1 == "name" && cmd ~ /^LC_(LOAD|LOAD_WEAK|REEXPORT|LAZY_LOAD|LOAD_UPWARD)_DYLIB$/ { print "load", $2 }
    $1 == "path" && cmd == "LC_RPATH" { print "rpath", $2 }'
}

# Prints the file dyld would load for install name $2 in Mach-O $1, given the rpaths in $3,
# or nothing when the name points outside the bundle and the system.
resolve() {
  local image=$1 name=$2 rpath dir
  case $name in
    /System/* | /usr/lib/*) printf '%s\n' "$name" ;;
    @executable_path/*) printf '%s\n' "$app/Contents/MacOS/${name#@executable_path/}" ;;
    @loader_path/*) printf '%s\n' "$(dirname "$image")/${name#@loader_path/}" ;;
    @rpath/*)
      while IFS= read -r rpath; do
        case $rpath in
          @executable_path/*) dir=$app/Contents/MacOS/${rpath#@executable_path/} ;;
          @loader_path/*) dir=$(dirname "$image")/${rpath#@loader_path/} ;;
          *) continue ;;
        esac
        if [[ -e $dir/${name#@rpath/} ]]; then
          printf '%s\n' "$dir/${name#@rpath/}"
          return
        fi
      done <<< "$3"
      ;;
  esac
}

machos=()
while IFS= read -r -d '' file; do
  if [[ $(file -b "$file") == Mach-O* ]]; then
    machos+=("$file")
  fi
done < <(find "$app" -type f -print0)
if ((${#machos[@]} == 0)); then
  echo "FAIL  $app holds no Mach-O file" >&2
  exit 1
fi
echo "Verifying $app (${#machos[@]} Mach-O files)"

# 1. Load paths. A library dyld finds only on this Mac (Homebrew, /usr/local, a build or Qt
# directory) is a crash on every other Mac. @rpath resolves along the image's own rpaths,
# then the executable's, as dyld searches for a plugin Qt opens.
problems=
exe_rpaths=$(load_commands "$exe" | sed -n 's/^rpath //p')
for image in "${machos[@]}"; do
  rel=${image#"$app"/}
  commands=$(load_commands "$image")
  rpaths=$(sed -n 's/^rpath //p' <<< "$commands")
  while read -r kind path; do
    case $kind in
      rpath)
        case $path in
          @executable_path/* | @loader_path/*) ;;
          *) problems+="$rel: rpath $path is outside the bundle"$'\n' ;;
        esac
        ;;
      load)
        target=$(resolve "$image" "$path" "$rpaths"$'\n'"$exe_rpaths")
        case $target in
          /System/* | /usr/lib/*) ;;
          '') problems+="$rel: loads $path, which is neither in the bundle nor the system's"$'\n' ;;
          *)
            real=$(realpath "$target" 2> /dev/null || true)
            if [[ $real != "$app"/* ]]; then
              problems+="$rel: loads $path, which is not a file in the bundle"$'\n'
            fi
            ;;
        esac
        ;;
    esac
  done <<< "$commands"
done
report 1 'Every library and rpath resolves inside the bundle or to /System, /usr/lib' "$problems"

# 2. Architecture and deployment target.
problems=
for image in "${machos[@]}"; do
  rel=${image#"$app"/}
  archs=$(lipo -archs "$image")
  if [[ $archs != arm64 ]]; then
    problems+="$rel: $archs, not arm64 alone"$'\n'
  fi
  minos=$(vtool -show-build "$image" | awk '$1 == "minos" { print $2 }' || true)
  if [[ -z $minos ]]; then
    problems+="$rel: no LC_BUILD_VERSION minos"$'\n'
  fi
  for version in $minos; do
    if ! awk -v v="$version" 'BEGIN { split(v, p, "."); exit !(p[1] * 10000 + p[2] * 100 + p[3] <= 150000) }'; then
      problems+="$rel: needs macOS $version"$'\n'
    fi
  done
done
report 2 'Every Mach-O is arm64 only, for macOS 15.0 or earlier' "$problems"

# 3. Signature.
problems=
if ! codesign --verify --deep --strict --verbose=2 "$app" > "$tmp/codesign" 2>&1; then
  problems=$(grep -v -e '^--prepared:' -e '^--validated:' "$tmp/codesign" || true)$'\n'
fi
signer=$(codesign -dvv "$app" 2>&1 | awk -F= '
  $1 == "Authority" && !found { print "signed by " $2; found = 1 }
  $1 == "Signature" && $2 == "adhoc" { print "ad-hoc signature"; found = 1 }' || true)
report 3 "codesign --verify --deep --strict passes (${signer:-unsigned})" "$problems"
# What TCC keys a permission on: ad hoc, the cdhash, which every build changes; signed, the
# certificate, which every build shares.
codesign -d -r- "$app" 2>&1 | sed -nE 's/^(# )?designated => /        designated requirement: /p' || true

# 4. A real render through the bundle, in a clean environment and private state directories.
# DYLD_PRINT_LIBRARIES lists every file dyld maps; a hardened runtime would silence it, so
# the bundled offscreen plugin must appear in the list for the check to count.
problems=
png=$tmp/self-check.png
mkdir -m 700 "$tmp/state" "$tmp/run"
status=0
env -i HOME="$HOME" PATH=/usr/bin:/bin TMPDIR="${TMPDIR:-/tmp}" \
  OMACAP_STATE_DIR="$tmp/state" OMACAP_RUNTIME_DIR="$tmp/run" \
  QT_QPA_PLATFORM=offscreen DYLD_PRINT_LIBRARIES=1 \
  "$exe" --self-check "$png" > "$tmp/stdout" 2> "$tmp/stderr" || status=$?
if ((status != 0)); then
  problems+="--self-check exited $status"$'\n'
fi
if [[ ! -s $png || $(od -An -tx1 -N8 "$png" | tr -d ' \n') != 89504e470d0a1a0a ]]; then
  problems+="--self-check wrote no PNG"$'\n'
fi
sed -nE 's/^dyld\[[0-9]+\]: <[0-9A-Fa-f-]+> //p' "$tmp/stderr" | sort -u > "$tmp/loaded"
outside=$(awk -v app="$app/" '
  index($0, app) != 1 && $0 !~ /^\/(System|usr\/lib)\// { print "loaded from outside:", $0 }' "$tmp/loaded")
if [[ -n $outside ]]; then
  problems+=$outside$'\n'
fi
if ! grep -qxF "$app/Contents/PlugIns/platforms/libqoffscreen.dylib" "$tmp/loaded"; then
  problems+="dyld never listed the bundled offscreen plugin"$'\n'
fi
if [[ -n $problems ]]; then
  problems+=$(grep -v '^dyld\[' "$tmp/stderr" | tail -n 20 || true)$'\n'
fi
listed=$(wc -l < "$tmp/loaded" | tr -d ' ')
bundled=$(grep -cF "$app/" "$tmp/loaded" || true)
report 4 "--self-check renders offscreen, loading only the bundle's libraries and the system's ($listed listed, $bundled from the bundle)" "$problems"
if [[ -s $png ]]; then
  echo "        $(file -b "$png")"
fi

# 5. Bundle metadata.
problems=
plist=$app/Contents/Info.plist
identifier=$(plutil -extract CFBundleIdentifier raw -o - "$plist" 2> /dev/null || true)
menu_bar=$(plutil -extract LSUIElement raw -o - "$plist" 2> /dev/null || true)
version=$(plutil -extract CFBundleShortVersionString raw -o - "$plist" 2> /dev/null || true)
if [[ $identifier != dev.omacap.OmaCap ]]; then
  problems+="CFBundleIdentifier is '$identifier', not dev.omacap.OmaCap"$'\n'
fi
if [[ $menu_bar != true ]]; then
  problems+="LSUIElement is '$menu_bar', not true"$'\n'
fi
report 5 "Info.plist names dev.omacap.OmaCap, LSUIElement true (version $version)" "$problems"

if ((failed)); then
  echo "$failed of 5 checks failed for $app" >&2
  exit 1
fi
echo "All 5 checks passed for $app"
