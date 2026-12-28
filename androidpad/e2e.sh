#!/usr/bin/env bash
# Installs the debug build on the connected emulator and runs the end-to-end tests against
# tests/media-server, which it starts itself. Screenshots end up in build/e2e-screens.
set -euo pipefail
cd "$(dirname "$0")"

node ../tests/media-server/server.mjs --port 5666 > build-e2e-server.log 2>&1 &
server=$!
trap 'kill $server 2>/dev/null || true' EXIT

adb install -r -g app/build/outputs/apk/debug/app-debug.apk
adb install -r -g app/build/outputs/apk/androidTest/debug/app-debug-androidTest.apk
adb logcat -c || true
# A slow emulator's own launcher tends to stop responding, with a dialog over everything.
adb shell settings put global hide_error_dialogs 1
adb shell am instrument -w com.privsong.app.test/androidx.test.runner.AndroidJUnitRunner | tee e2e.log
mkdir -p build/e2e-screens
adb pull /sdcard/Android/data/com.privsong.app/files/screens build/e2e-screens || true
adb logcat -d > e2e-logcat.log || true
# am instrument exits with 0 whatever the tests did.
grep -q "^OK (" e2e.log
