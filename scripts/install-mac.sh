#!/bin/bash
# Builds Ghostty+ and installs it to /Applications/Ghostty+.app.
# Needs Xcode (with the Metal toolchain) and Zig 0.17 on PATH (or set ZIG=/path/to/zig).
set -euo pipefail
cd "$(dirname "$0")/.."

[ -d macos/GhosttyKit.xcframework ] && [ -z "${REBUILD_CORE:-}" ] ||
  "${ZIG:-zig}" build -Demit-macos-app=false -Doptimize=ReleaseFast -Dxcframework-target=native

xcodebuild -project macos/Ghostty.xcodeproj -scheme Ghostty -configuration ReleaseLocal \
  SYMROOT="$PWD/macos/build" -derivedDataPath "$PWD/macos/build/dd" ONLY_ACTIVE_ARCH=YES -quiet build
app=macos/build/ReleaseLocal/Ghostty.app

# macOS remembers folder permissions per signature. An ad-hoc signature changes with every build,
# so you would be asked again each time. A self-signed certificate of your own keeps the answers.
# Apple certificates are not picked automatically: a revoked one makes macOS delete the app.
identity="${CODESIGN_IDENTITY:-Ghostty+ Local Signing}"
if [ "$identity" != - ] && ! security find-identity -p codesigning | grep -qF "\"$identity\""; then
  echo "Creating the local signing certificate \"$identity\" in your login keychain (once)."
  tmp=$(mktemp -d)
  trap 'rm -rf "$tmp"' EXIT
  /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj "/CN=$identity" \
    -addext "keyUsage=critical,digitalSignature" -addext "extendedKeyUsage=critical,codeSigning" \
    -addext "basicConstraints=critical,CA:false" -keyout "$tmp/key.pem" -out "$tmp/cert.pem" 2>/dev/null
  pass=$(uuidgen)
  /usr/bin/openssl pkcs12 -export -inkey "$tmp/key.pem" -in "$tmp/cert.pem" -name "$identity" \
    -out "$tmp/id.p12" -passout "pass:$pass"
  security import "$tmp/id.p12" -P "$pass" -T /usr/bin/codesign
fi
codesign --force --deep --sign "$identity" --preserve-metadata=entitlements,flags "$app" || {
  echo "Signing failed. Run this script from Terminal.app (not ssh or tmux) and click \"Always Allow\"," >&2
  echo "or use CODESIGN_IDENTITY=- for an ad-hoc signature (macOS asks for folder access again after updates)." >&2
  exit 1
}

# Move the old app aside instead of deleting it, so a running copy keeps working.
[ ! -e "/Applications/Ghostty+.app" ] || mv "/Applications/Ghostty+.app" "$(mktemp -d)/Ghostty+.app"
ditto "$app" "/Applications/Ghostty+.app"
codesign --verify --deep "/Applications/Ghostty+.app"
echo "Installed /Applications/Ghostty+.app. Quit and reopen it if it was running."
