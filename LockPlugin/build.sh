#!/bin/bash
# Builds build/ShanShuiLockPlugin.app: a small app with the lock screen plug-in (a system wallpaper extension) in it.
# It needs a "Developer ID Application" certificate: the App Group, shared with the main app, starts with the team ID.
# Usage: LockPlugin/build.sh           the plug-in
#        LockPlugin/build.sh --app     also signs build/ShanShui.app for the same App Group (run ./build.sh first)
#        LockPlugin/build.sh --release the file for GitHub Releases: signed, notarized by Apple, build/ShanShuiLockScreen.zip
#                                      Asks for the Apple ID and an app-specific password once. They stay in the Keychain.
set -euo pipefail
cd "$(dirname "$0")/.."
id="Developer ID Application"
team=$(security find-certificate -c "$id" -p | openssl x509 -noout -subject -nameopt multiline | awk '/organizationalUnitName/{print $3}')
[ -n "$team" ] || { echo "no $id certificate"; exit 1; }
out=build/ShanShuiLockPlugin.app
[ "${1:-}" = --release ] && out="build/release/Shan Shui Lock Screen.app"  # the name that people see in Applications
ext=$out/Contents/Extensions/ShanShuiLock.appex
rm -rf "$out"; mkdir -p "$out/Contents/"{MacOS,Resources} "$ext/Contents/"{MacOS,Resources}

ent() { # $1 = file, $2 = extra keys
  printf '<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict><key>com.apple.security.app-sandbox</key><true/><key>com.apple.security.application-groups</key><array><string>%s.shanshui</string></array>%s</dict></plist>' "$team" "$2" > "$1"
}
info() { # $1 = file, $2 = id, $3 = executable, $4 = name, $5 = type, $6 = extra keys
  printf '<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>%s</string><key>CFBundleExecutable</key><string>%s</string><key>CFBundleName</key><string>%s</string><key>CFBundleDisplayName</key><string>%s</string><key>CFBundlePackageType</key><string>%s</string><key>CFBundleShortVersionString</key><string>1.0</string><key>CFBundleVersion</key><string>%s</string><key>LSMinimumSystemVersion</key><string>26.0</string>%s</dict></plist>' "$2" "$3" "$4" "$4" "$5" "$(date +%s)" "$6" > "$1"
}
sw="swiftc -swift-version 5 -O -target arm64-apple-macos26.0"  # Apple silicon only
$sw -parse-as-library -application-extension -Xlinker -e -Xlinker _NSExtensionMain -module-name ShanShuiLock -import-objc-header LockPlugin/Bridging-Header.h \
  LockPlugin/{Extension,Choices,Scene}.swift Sources/{Render,Compose,Paper,Util,LockLink}.swift -o "$ext/Contents/MacOS/ShanShuiLock"
$sw -parse-as-library LockPlugin/app.swift -o "$out/Contents/MacOS/ShanShuiLockPlugin"
cp LockPlugin/landscape.jpg Resources/background-4k.jpg Resources/LICENSE-phosphene "$ext/Contents/Resources/"
cp Resources/ShanShui.icns Resources/LICENSE-* "$out/Contents/Resources/"
info "$ext/Contents/Info.plist" com.samuapps.shanshui.lockplugin.wallpaper ShanShuiLock "Shan Shui Lock Screen" 'XPC!' '<key>EXAppExtensionAttributes</key><dict><key>EXExtensionPointIdentifier</key><string>com.apple.wallpaper</string></dict>'
info "$out/Contents/Info.plist" com.samuapps.shanshui.lockplugin ShanShuiLockPlugin "Shan Shui Lock Screen" APPL '<key>CFBundleIconFile</key><string>ShanShui</string>'
ent build/plugin.entitlements ''
codesign -s "$id" -f -o runtime --entitlements build/plugin.entitlements "$ext"
codesign -s "$id" -f -o runtime --entitlements build/plugin.entitlements "$out"
if [ "${1:-}" = --app ]; then
  ent build/app.entitlements '<key>com.apple.security.files.user-selected.read-write</key><true/>'
  codesign -s "$id" -f -o runtime --entitlements build/app.entitlements build/ShanShui.app
fi
if [ "${1:-}" = --release ]; then
  zip=build/ShanShuiLockScreen.zip; profile=shanshui
  rm -f "$zip"
  codesign --verify --deep --strict "$out"
  if ! xcrun notarytool history --keychain-profile "$profile" >/dev/null 2>&1; then
    read -rp "Apple ID (email): " apple_id
    xcrun notarytool store-credentials "$profile" --apple-id "$apple_id" --team-id "$team"  # asks for the password
  fi
  upload=build/release/upload.zip
  ditto -c -k --keepParent "$out" "$upload"
  xcrun notarytool submit "$upload" --keychain-profile "$profile" --wait
  xcrun stapler staple "$out"  # fails if Apple did not accept it: then there is no zip
  spctl -a -vv -t exec "$out"
  ditto -c -k --keepParent "$out" "$zip"
  rm -rf build/release  # no second copy of the plug-in for macOS to find
  out=$zip
fi
echo "Built $out"
