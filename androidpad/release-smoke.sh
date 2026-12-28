#!/usr/bin/env bash
# The release APK is minified, which the end-to-end tests' debug build isn't. This signs in and
# plays with keys and taps, then asks the mock server what it saw. For the phone emulator of
# .github/workflows/e2e.yml: 1080x2340 at 420 dpi.
set -euo pipefail
cd "$(dirname "$0")"

node ../tests/media-server/server.mjs --port 5666 > build-smoke-server.log 2>&1 &
server=$!
trap 'kill $server 2>/dev/null || true' EXIT
mkdir -p build/e2e-screens
shot() { adb exec-out screencap -p > "build/e2e-screens/release-$1.png"; }
state() { curl -s http://127.0.0.1:5666/__mock__/state; }
# Waits up to 40 s for a jq condition on what the server saw.
expect() {
  for _ in $(seq 40); do
    if state | jq -e "$2" > /dev/null; then echo "release: $1"; return; fi
    sleep 1
  done
  shot failed
  adb logcat -d -t 400 '*:E'
  echo "release: failed waiting for: $1"
  state
  exit 1
}

adb uninstall com.privsong.app.test > /dev/null || true
adb uninstall com.privsong.app > /dev/null || true
adb install -g app/build/outputs/apk/release/app-release.apk
adb shell am start -W -n com.privsong.app/.MainActivity
sleep 5
# Tab goes past the two kinds of server to the address.
adb shell input keyevent 61 61 61
adb shell input text "http://10.0.2.2:5666"
adb shell input keyevent 61
adb shell input text "demo"
adb shell input keyevent 61
adb shell input text "demo-pass"
shot sign-in
adb shell input keyevent 66
expect "signed in" '.logins == 1'
sleep 6
shot home
# The first card of 每日推荐.
adb shell input tap 244 900
expect "a song was played and reported" '(.streams | length) > 0 and (.plays | length) > 0'
sleep 2
shot playing
expect "every request was signed" '.badSignatures == []'
