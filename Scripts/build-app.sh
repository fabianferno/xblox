#!/bin/zsh
set -euo pipefail

swift build -c release

APP_PATH=".build/XBlox.app"
mkdir -p "$APP_PATH/Contents/MacOS"
cp App/Info.plist "$APP_PATH/Contents/Info.plist"
cp .build/release/xblox "$APP_PATH/Contents/MacOS/xblox"
codesign --force --sign - "$APP_PATH"
echo "$APP_PATH"
