#!/bin/bash
# macOS CI only: Settings → Default App against real Launch Services.
#
# Compiles the app's own DefaultApps.swift into a small tool, then
#   1. makes the built Arkiv.app the default for all 11 formats and reads every
#      default back in a new process;
#   2. installs a stub archiver that owns a different type for .rar, checks that
#      .rar then has that type and opens in the stub, and makes Arkiv the default
#      again.
# It proves which app opens each format. It cannot prove when Finder redraws icons.
set -euo pipefail
[[ "${GITHUB_ACTIONS:-}" == true ]] || { echo 'This changes default apps and runs only on a CI runner.'; exit 2; }
app=$(cd "$1" && pwd)
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
# Launch Services marks each type record as trusted or not. An archiver somebody
# installed and opened is trusted, so the stub is signed (ad hoc), lives where apps
# live and is registered with the flags Xcode uses for the apps it builds.
other="$HOME/Applications/Arkiv CI Other Archiver $$.app"
rar_type=com.example.other-archiver.rar
tool="$work/default-apps"

swiftc -swift-version 5 -o "$tool" "$root/Sources/ArkivApp/DefaultApps.swift" "$root/Sources/ArkivApp/FinderArchiveIcon.swift" \
  "$root/scripts/diagnose-default-apps/main.swift"
"$lsregister" -f "$app"
"$tool" save "$app" "$work/previous.json"
cleanup() {
  "$lsregister" -u "$other" >/dev/null 2>&1 || true
  rm -rf "$other"
  "$tool" restore "$app" "$work/previous.json" || true
  rm -rf "$work"
}
trap cleanup EXIT

register() { "$lsregister" -f "$1"; }
register_trusted() { "$lsregister" -f -R -trusted "$1"; }
unregister_both() { "$lsregister" -u "$app" || true; "$lsregister" -u "$other" || true; }

rar_records() {
  echo '-- What Launch Services recorded for .rar'
  "$lsregister" -dump Type | python3 -c '
import re, sys
for block in re.split(r"\n-{20,}", sys.stdin.read()):
    lines = [line.strip() for line in block.splitlines()]
    if any(line.startswith("tags:") and re.search(r"\.rar\b", line) for line in lines):
        print("  " + " | ".join(re.sub(r"\s+", " ", line) for line in lines if line.startswith(("type id:", "bundle:", "flags:", "tags:"))))
'
}
# A new process asks each time; registration can take a moment to show.
stub_owns_rar() {
  local attempt
  for attempt in $(seq 1 30); do
    if "$tool" owner "$app" "$rar_type" "$other" >"$work/owner"; then cat "$work/owner"; return 0; fi
    sleep 1
  done
  cat "$work/owner"
  return 1
}

echo '== All formats'
"$tool" set "$app"
"$tool" verify "$app"

echo '== Another archiver owns a different type for .rar'
mkdir -p "$other/Contents/MacOS"
printf '#!/bin/sh\nexit 0\n' > "$other/Contents/MacOS/other"
chmod +x "$other/Contents/MacOS/other"
cat > "$other/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.example.other-archiver</string>
<key>CFBundleName</key><string>Other Archiver</string>
<key>CFBundleExecutable</key><string>other</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleDocumentTypes</key><array><dict>
<key>CFBundleTypeName</key><string>Other RAR</string><key>CFBundleTypeRole</key><string>Viewer</string>
<key>LSHandlerRank</key><string>Owner</string><key>LSItemContentTypes</key><array><string>$rar_type</string></array>
</dict></array>
<key>UTExportedTypeDeclarations</key><array><dict>
<key>UTTypeIdentifier</key><string>$rar_type</string><key>UTTypeDescription</key><string>Other RAR</string>
<key>UTTypeConformsTo</key><array><string>public.data</string><string>public.archive</string></array>
<key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>rar</string></array></dict>
</dict></array>
</dict></plist>
PLIST
plutil -lint "$other/Contents/Info.plist"
codesign --force --sign - "$other"
taken=false
for attempt in 1 2 3; do
  case $attempt in
    1) echo '-- Stub trusted, Arkiv as it is'
       register_trusted "$other" ;;
    2) echo '-- Both registered again as trusted, stub first'
       unregister_both; register_trusted "$other"; register_trusted "$app" ;;
    3) echo '-- Stub trusted, Arkiv only registered: a fresh Arkiv beside an archiver already in use'
       unregister_both; register_trusted "$other"; register "$app" ;;
  esac
  if stub_owns_rar; then taken=true; fi
  rar_records
  if $taken; then break; fi
done
if ! $taken; then
  echo 'The stub archiver did not take .rar over, so this case was not exercised.'; exit 1
fi
"$tool" set "$app"
"$tool" verify "$app" "$rar_type"
echo 'Verified: Arkiv becomes and stays the default for all 11 formats, including a competing .rar type.'
