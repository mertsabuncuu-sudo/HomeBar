#!/bin/zsh
# Builds HomeBar.app, installs it to ~/Applications and (re)launches it.
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release
APP=build/HomeBar.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/HomeBar "$APP/Contents/MacOS/HomeBar"
cp Info.plist "$APP/Contents/Info.plist"
[[ -f Resources/AppIcon.icns ]] && cp Resources/AppIcon.icns "$APP/Contents/Resources/"
codesign --force --sign - "$APP"

if [[ "${1:-}" == "--install" ]]; then
  pkill -x HomeBar 2>/dev/null || true
  mkdir -p ~/Applications
  rm -rf ~/Applications/HomeBar.app
  cp -R "$APP" ~/Applications/
  open ~/Applications/HomeBar.app
fi
