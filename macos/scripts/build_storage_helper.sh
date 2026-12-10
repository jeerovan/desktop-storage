#!/bin/sh
set -eu
destination="$TARGET_BUILD_DIR/$CONTENTS_FOLDER_PATH/Helpers"
mkdir -p "$destination"
architectures=""
for arch in $ARCHS; do architectures="$architectures -arch $arch"; done
xcrun clang++ $architectures -isysroot "$SDKROOT" -mmacosx-version-min="$MACOSX_DEPLOYMENT_TARGET" -std=c++17 -O2 -fobjc-arc -x objective-c++ "$SRCROOT/../native/storage_fs.cpp" -framework Foundation -framework Security -o "$destination/storage_fs"
if [ -n "${EXPANDED_CODE_SIGN_IDENTITY:-}" ]; then
  codesign --force --sign "$EXPANDED_CODE_SIGN_IDENTITY" "$destination/storage_fs"
fi
