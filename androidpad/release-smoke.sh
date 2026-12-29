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
# On a slow emulator the keyboard still comes up while the first letters arrive, and they change places.
for _ in $(seq 20); do
  if adb shell dumpsys input_method | grep 'mInputShown=true' > /dev/null; then break; fi
  sleep 1
done
address=http://10.0.2.2:5666
for try in 1 2 3; do
  sleep 1
  adb shell input text "$address"
  adb shell uiautomator dump /sdcard/page.xml > /dev/null || true
  if adb shell cat /sdcard/page.xml | grep -F "\"$address\"" > /dev/null || [ $try = 3 ]; then break; fi
  echo "release: the address came out wrong, once more"
  adb shell input keyevent 123 $(printf '67 %.0s' $(seq 40))
done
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

# A film of how it moves, to be looked at: the tests themselves run with the system's animations off.
for scale in animator_duration_scale transition_animation_scale window_animation_scale; do adb shell settings put global $scale 1; done
# A quarter of the pixels, which the emulator's software renderer can move more often.
adb shell wm size 540x1170; adb shell wm density 210; sleep 3
tap() { adb shell input tap $(($1 / 2)) $(($2 / 2)); sleep "$3"; }
adb shell screenrecord --bit-rate 8000000 --time-limit 60 /sdcard/motion.mp4 &
film=$!
sleep 1.5
tap 400 1983 2.5   # the bar opens the page
shot player
tap 745 1972 3     # 下一首
tap 335 1972 3     # 上一首
tap 272 2156 9     # 歌词, long enough for a line or two to pass
shot lyrics
tap 808 2156 2     # 播放队列
shot queue
tap 808 2156 1.5   # and back to the cover
tap 540 1972 1.5   # pause
tap 540 1972 2     # play
adb shell input swipe 270 350 270 575 700; sleep 1.5   # let go too soon: it opens again
adb shell input swipe 270 350 270 950 500; sleep 1.5   # pulled down into the bar
tap 405 2222 1.5   # 资料库
tap 330 290 1.5    # 专辑
tap 300 600 2      # the first album
shot album
adb shell input keyevent 4; sleep 1.5
kill -INT $film 2>/dev/null || true
adb shell pkill -INT screenrecord || true
wait $film || true
sleep 1
adb pull /sdcard/motion.mp4 build/e2e-screens/motion.mp4
expect "every request was still signed" '.badSignatures == []'
