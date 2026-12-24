# PrivSong (私音) — Android

Emby music client for Android tablets, ported from the iOS app in `../ios/PrivSong` (Kotlin, Jetpack Compose, Media3).
It's built for the Tmall Genie CC (Android 8.1 / API 27, 32-bit ARM, 1024×600 @160dpi landscape) and runs on any
Android 8.1+ tablet or phone.

## Layout

```text
app/             Kotlin sources, Compose UI, resources, unit tests
gradle/          wrapper, so ./gradlew needs no Gradle install
dist/            a built APK kept outside the build directory (git-ignored)
```

## Build

Needs JDK 17 and the Android SDK (platform 36, build-tools 36). On the machine this was developed on both
live under `D:\android-toolchain`; if yours aren't already on `PATH`, point the two variables at them the
same way:

```powershell
$env:JAVA_HOME = "D:\android-toolchain\jdk17"; $env:ANDROID_HOME = "D:\android-toolchain\sdk"
.\gradlew.bat assembleRelease
```

The APK is `app/build/outputs/apk/release/app-release.apk`, signed with the machine's debug key for now.
A copy is also kept outside the build directory at `dist/PrivSong-android-pad-release.apk`, so it survives
a `clean`.

## Continuous integration

`.github/workflows/android-build.yml` runs on every push that touches `androidpad/**`: unit tests, then
`assembleRelease`, which also runs `lintVitalRelease`. On `main` it then publishes the APK to the Releases
page under the tag `android-v<versionName>-<versionCode>`; re-running the same version replaces the asset
instead of creating a second tag.

Because the release build is signed with the debug key of whichever machine built it, a CI build and a local
build carry **different signatures** and cannot replace each other — uninstall before switching between them.

## Install on the Tmall Genie CC

`adb` doesn't work on that ROM. Use the vendor's debug bridge instead: `bridge_client.py` ships with the
调试桥使用说明 notes, and it is **not** part of this repository, so a clone won't contain it.

```powershell
# Run from the debug-bridge folder; the second argument is the APK built above.
python bridge_client.py install <path-to-app-release.apk> com.privsong.app
```

Raise `versionCode` in `app/build.gradle.kts` before each reinstall. The ROM refuses a replace at the same
versionCode.

## Version

`versionName` and `versionCode` live in `app/build.gradle.kts`; currently `1.0` and `20`.

Both are kept in step with the iOS `MARKETING_VERSION` / `CURRENT_PROJECT_VERSION`, so `1.0 (20)` identifies one
build on either platform. `versionCode` has to go up for every install — the ROM refuses a same-version
replace — and the release tag is `android-v<versionName>-<versionCode>`.

## What's in this version

- Emby sign-in (token kept encrypted with the Android Keystore), library cached on disk per account
- Settings → 缓存管理 shows and clears shared disk artwork and the current account’s library snapshot separately
- Home: 每日推荐, 最近添加, 最近播放, 我的歌单, 有声书
- Library: 歌曲 / 专辑 / 艺人 / 歌单 / 有声书, 我喜欢的; detail pages are two-pane on landscape tablets
- Audiobooks: resume the book or a chapter, see completed chapters and the last position,
  and use Emby's playback state alongside per-account checkpoints saved on the device
- Emby playlists: create, rename and delete playlists, order the playlist list on this device, and
  edit the tracks in a playlist. Add tracks from the library, an Emby folder, or a song row's menu.
- Search across the library, falling back to server search. Search keeps per-account history and
  shows prefix suggestions and a best match.
- Background playback with a media notification and media keys (Media3 MediaSessionService)
- Now playing: swipe down on the cover side to close. Drag an upcoming track by
  its handle, or tap the handle to move it one place. 清空待播 keeps the current track and earlier tracks.
- Stream failover (transcode → original → download), as in the iOS app. Formats Android 8.1 can't decode
  (ALAC, APE, DSD, WMA) go to Emby's AAC HLS transcode
- Play reporting to Emby (start / progress / stop); the queue is restored after a restart
- Quality setting (lossless or 320/256/192/128 kbps transcode), dark/light theme
- 云音乐 (NetEase Cloud Music): QR login, 每日推荐 / 私人雷达 / 我喜欢的, hearts synced to NetEase,
  VIP/试听 tags, and 「VIP 歌曲用 Emby 音源」. Streams are requested only when a song starts (their URLs expire),
  at 极高 with a 标准 retry when that gives only a preview clip. Same weapi/eapi requests as the iOS app
  (app/src/main/java/com/privsong/app/netease)
- Lyrics in the now-playing panel, synced and tap-to-seek: NetEase serves LRC; Emby songs are read from the
  file's own tags over HTTP range requests (ID3 USLT/TXXX, FLAC Vorbis comments, MP4 ©lyr)

Unit tests (`./gradlew testReleaseUnitTest`) check the NetEase crypto against the iOS reference vectors, plus the
LRC parser and tag reader.

On Android 8.1 the VIP matcher can't fold Traditional to Simplified Chinese (android.icu's Transliterator is
Android 10+), so 說好的幸福呢 only matches a library title written the same way there.

Not ported yet: the local-address
switching of the iOS app, and CarPlay (no Android counterpart planned).
