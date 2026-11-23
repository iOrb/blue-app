#!/bin/bash
source "$(dirname "$0")/env.sh"
BLUE_MAC_BUILD="DerivedData/BlueMacPreview"
xcodebuild -project Blue.xcodeproj -scheme Blue -configuration Debug \
    -destination 'platform=macOS,variant=Mac Catalyst,arch=arm64' \
    -derivedDataPath "$BLUE_MAC_BUILD" CODE_SIGNING_ALLOWED=NO PRODUCT_BUNDLE_IDENTIFIER=app.iorb.blue.preview PRODUCT_NAME=BluePreview build > artifacts/build-mac-Debug.log 2>&1 || {
    tail -n 80 artifacts/build-mac-Debug.log
    exit 1
}
BLUE_MAC_APP="$BLUE_MAC_BUILD/Build/Products/Debug-maccatalyst/BluePreview.app"
codesign --force --sign - "$BLUE_MAC_APP"
open -n "$BLUE_MAC_APP" --args "$@"
