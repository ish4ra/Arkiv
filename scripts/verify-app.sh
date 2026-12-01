#!/bin/bash
# Verify the exact bundle we distribute, including every Mach-O slice.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ $(uname -s) == Darwin ]] || { echo 'App verification requires macOS.' >&2; exit 1; }
app=${1:?Usage: verify-app.sh /path/to/Arkiv.app arm64|x86_64|universal}
architecture=${2:-arm64}
fail() { echo "::error title=Arkiv app verification::$1" >&2; exit 1; }
source scripts/verification-helpers.sh
[[ -d "$app" && ! -L "$app" ]] || fail 'App bundle is missing or is a symlink.'
binary="$app/Contents/MacOS/Arkiv"
[[ -x "$binary" ]] || fail 'App executable is missing or not executable.'
[[ -s "$app/Contents/Resources/Arkiv.icns" ]] || fail 'Original app icon is missing.'
[[ -s "$app/Contents/Resources/LICENSE.txt" ]] || fail 'Arkiv GPL-3.0-or-later licence is missing.'
cmp -s LICENSE "$app/Contents/Resources/LICENSE.txt" || fail 'Packaged Arkiv licence differs from LICENSE.'
[[ -s "$app/Contents/Resources/THIRD-PARTY-NOTICES.txt" ]] || fail 'Third-party notices are missing.'
cmp -s THIRD-PARTY-NOTICES.md "$app/Contents/Resources/THIRD-PARTY-NOTICES.txt" || fail 'Packaged third-party notices differ from THIRD-PARTY-NOTICES.md.'
for notice in bzip2-LICENSE xz-0BSD.txt Inter-OFL.txt; do
  [[ -s "$app/Contents/Resources/licenses/$notice" ]] || fail "Third-party licence $notice is missing."
done
[[ -s "$app/Contents/Resources/licenses/zstd-LICENSE.txt" ]] || fail 'Zstandard BSD license is missing.'
[[ -s "$app/Contents/Resources/licenses/libarchive-COPYING.txt" ]] || fail 'Libarchive license is missing.'
python3 scripts/render-completion-sound.py --verify "$app/Contents/Resources/Arkiv-Extraction-Complete.wav"
swift scripts/verify-completion-sound.swift "$app/Contents/Resources/Arkiv-Extraction-Complete.wav"
plutil -lint "$app/Contents/Info.plist"
python3 scripts/verify-document-icons.py "$app"
python3 scripts/verify-finder-services.py "$app/Contents/Info.plist"
python3 scripts/update-metadata.py verify "$app/Contents/Info.plist"
actual=$(lipo -archs "$binary")
case "$architecture" in
  arm64|x86_64) [[ "$actual" == "$architecture" ]] || fail 'Unexpected executable architecture.' ;;
  universal)
    # -verify_arch consumes all remaining arguments; input must come first.
    lipo "$binary" -verify_arch arm64 x86_64
    [[ "$actual" == 'arm64 x86_64' || "$actual" == 'x86_64 arm64' ]] || fail 'Universal executable must contain exactly arm64 and x86_64.'
    ;;
  *) fail 'Unsupported architecture; use arm64, x86_64, or universal.' ;;
esac
# Check each slice, not just the host architecture: a native test can pass while
# a Universal slice accidentally links a runner-local compression library.
# Output is captured first and matched without a pipeline (see
# verification-helpers.sh); a failing otool still stops the script via set -e.
for arch in $actual; do
  libraries=$(otool -arch "$arch" -L "$binary")
  verify_slice_libraries "$arch" "$libraries"
done
seven="$app/Contents/Frameworks/libArkivSeven.dylib"
[[ -s "$seven" && ! -L "$seven" ]] || fail 'Bundled 7z engine is missing.'
[[ -s "$app/Contents/Resources/licenses/7zip-License.txt" && -s "$app/Contents/Resources/licenses/7zip-LGPL.txt" ]] || fail '7-Zip licenses are missing.'
case "$architecture" in
  universal) lipo "$seven" -verify_arch arm64 x86_64 ;;
  *) lipo "$seven" -verify_arch "$architecture" ;;
esac
codesign --verify --strict --all-architectures "$seven"
links=$(otool -L "$binary")
text_contains F "$links" '@rpath/libArkivSeven.dylib' || fail 'App does not link its bundled 7z engine.'
framework="$app/Contents/Frameworks/Sparkle.framework"
[[ -L "$framework/Versions/Current" && -s "$framework/Sparkle" ]] || fail "Sparkle framework or symlinks missing."
[[ -s "$app/Contents/Resources/Sparkle-LICENSE.txt" ]] || fail "Sparkle license missing."
lipo "$framework/Sparkle" -verify_arch arm64 x86_64
for executable in "$framework/Versions/B/Autoupdate" "$framework/Versions/B/Updater.app/Contents/MacOS/Updater" "$framework"/Versions/B/XPCServices/*.xpc/Contents/MacOS/*; do
  lipo "$executable" -verify_arch arm64 x86_64
done
for component in "$framework"/Versions/B/XPCServices/*.xpc "$framework/Versions/B/Updater.app" "$framework/Versions/B/Autoupdate" "$framework"; do
  codesign --verify --strict --all-architectures "$component"
done
scripts/verify-finder-extension.sh "$app" "$architecture"
codesign --verify --deep --strict --all-architectures "$app"
"$binary" --verify-updater-bundle
echo "Verified Arkiv.app ($actual)."
