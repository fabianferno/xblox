#!/bin/zsh
# Compiles the XbloxGamepad DriverKit extension.
#
# Compiling needs nothing special. *Loading* it needs a lot: see Driver/README.md.
set -euo pipefail

cd "$(dirname "$0")"

SDK_NAME="${DRIVERKIT_SDK:-driverkit}"
SDK_PATH="$(xcrun --sdk "$SDK_NAME" --show-sdk-path)"
SDK_VERSION="$(xcrun --sdk "$SDK_NAME" --show-sdk-version)"
IIG="$(xcrun --sdk "$SDK_NAME" --find iig)"
CLANG="$(xcrun --sdk "$SDK_NAME" --find clang++)"

SRC="XbloxGamepad"
BUILD="build"
BUNDLE="$BUILD/XbloxGamepad.dext"

rm -rf "$BUILD"
mkdir -p "$BUILD/generated/XbloxGamepad" "$BUNDLE"

echo "==> iig (DriverKit $SDK_VERSION)"
"$IIG" \
  --def "$SRC/XbloxGamepad.iig" \
  --header "$BUILD/generated/XbloxGamepad/XbloxGamepad.h" \
  --impl "$BUILD/generated/XbloxGamepad.iig.cpp" \
  --framework-name XbloxGamepad \
  -- -x c++ -std=gnu++17 -D__IIG=1 -isysroot "$SDK_PATH" \
     -I"$SDK_PATH/System/DriverKit/usr/include" \
     -F"$SDK_PATH/System/DriverKit/System/Library/Frameworks"

echo "==> compile"
"$CLANG" \
  -target arm64-apple-driverkit"$SDK_VERSION" \
  -isysroot "$SDK_PATH" \
  -I"$BUILD/generated" \
  -I"$BUILD/generated/XbloxGamepad" \
  -I"$SRC" \
  -I"$SDK_PATH/System/DriverKit/usr/include" \
  -F"$SDK_PATH/System/DriverKit/System/Library/Frameworks" \
  -std=gnu++17 -fno-exceptions -fno-rtti -fno-builtin -fno-common \
  -framework DriverKit -framework USBDriverKit -framework HIDDriverKit \
  -o "$BUNDLE/XbloxGamepad" \
  "$SRC/XbloxGamepad.cpp" "$BUILD/generated/XbloxGamepad.iig.cpp"

cp "$SRC/Info.plist" "$BUNDLE/Info.plist"
echo "==> built $BUNDLE"
echo "Signing and installing require the DriverKit entitlements — see Driver/README.md"

# ---- installer app -------------------------------------------------------
# A dext can only be submitted to the system by an app that embeds it.
APP="$BUILD/XbloxDriverInstaller.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Library/SystemExtensions"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>XbloxDriverInstaller</string>
  <key>CFBundleIdentifier</key><string>com.fabianferno.xblox.installer</string>
  <key>CFBundleName</key><string>XbloxDriverInstaller</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>OSBundleUsageDescription</key><string>Installs the controller rumble driver.</string>
</dict>
</plist>
PLIST

cat > "$BUILD/installer.entitlements" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>com.apple.developer.system-extension.install</key><true/>
</dict>
</plist>
PLIST

echo "==> installer app"
xcrun swiftc -O -target arm64-apple-macos13.0 \
  -framework SystemExtensions \
  -o "$APP/Contents/MacOS/XbloxDriverInstaller" \
  Installer/main.swift

cp -R "$BUNDLE" "$APP/Contents/Library/SystemExtensions/"

# Ad-hoc signing lets us build and inspect. The system will reject these
# entitlements until they come from an Apple-issued provisioning profile.
codesign --force --sign - --entitlements "$SRC/XbloxGamepad.entitlements" \
  "$APP/Contents/Library/SystemExtensions/XbloxGamepad.dext" 2>/dev/null
codesign --force --sign - --entitlements "$BUILD/installer.entitlements" "$APP" 2>/dev/null

echo "==> built $APP"
