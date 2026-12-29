# PrivSong (私音) — Android

Music client for fnOS Music (飞牛音乐) and Emby on Android phones and tablets, ported from the iOS app in `../ios/PrivSong` (Kotlin, Jetpack Compose, Media3).
It's built for the Tmall Genie CC (Android 8.1 / API 27, 32-bit ARM, 1024×600 @160dpi landscape) and runs on any
Android 8.1+ tablet or phone.

## Layout

```text
app/             Kotlin sources, Compose UI, resources, unit tests, end-to-end test
e2e.sh           runs the end-to-end test on a connected emulator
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

The Android job of the [combined release](../.github/workflows/release.yml) runs unit tests and
`assembleRelease`, including `lintVitalRelease`. The APK is included in the combined Actions archive
and published alongside iOS and Windows on main.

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

`versionName` and `versionCode` live in `app/build.gradle.kts`; currently `1.0` and `21`.

Both are kept in step with the iOS `MARKETING_VERSION` / `CURRENT_PROJECT_VERSION`, so `1.0 (21)` identifies one
build on either platform. `versionCode` has to go up for every install — the ROM refuses a same-version
replace — and the release tag is `v<versionName>-<versionCode>`.

## What's in this version

- fnOS Music or Emby sign-in (token kept encrypted with the Android Keystore), library cached on disk per account.
  `MusicSource` stands between the app and the server; `FnosClient` holds all of the fnOS protocol
- Phones get a bottom tab bar and a player page with the cover, lyrics or queue filling the space
- Phones move the way the iPhone app does (`ui/Motion.kt`, `ui/PlayerSheet.kt`, `ui/GlidingLyrics.kt`): the player page
  grows out of the bar and follows the finger back into it, the lyrics glide line by line, songs, pages and lists slide
  and fade. Tablets, and phones with little memory, keep the plain screens made for the Tmall Genie
- Settings → 清理缓存 shows total disk usage and clears covers and the library snapshot together
- Home: 每日推荐, 最近添加, 最近播放, 我的歌单, 有声书; the gear opens 设置
- Library: 歌曲 / 专辑 / 艺人 / 歌单 / 有声书, 我喜欢的; detail pages are two-pane on landscape tablets
- Folders: browse the libraries as they are filed on the server
- Sleep timer: 15 to 90 minutes, or once the current song ends
- Audiobooks: resume the book or a chapter, see completed chapters and the last position,
  and use Emby's playback state alongside per-account checkpoints saved on the device. fnOS keeps no positions,
  so there it is this device's
- Playlists: create, rename and delete playlists, order the playlist list on this device, and
  edit the tracks in a playlist (fnOS has no track order to set). Add tracks from the library, a folder, or a
  song row's menu.
- Search across the library, falling back to server search. Search keeps per-account history and
  shows prefix suggestions and a best match.
- Background playback with a media notification and media keys (Media3 MediaSessionService)
- Now playing: swipe down on the cover side to close. Drag an upcoming track by
  its handle, or tap the handle to move it one place. 清空待播 keeps the current track and earlier tracks.
- Stream failover (transcode → original → download), as in the iOS app. Formats Android 8.1 can't decode
  (ALAC, APE, DSD, WMA) go to the server's HLS transcode: AAC from Emby, FLAC or Opus from fnOS
- Play reporting to the server; the queue is restored after a restart
- Quality setting (lossless or 320/256/192/128 kbps transcode), a separate one for mobile data, dark/light theme
- 云音乐 (NetEase Cloud Music): QR login, 每日推荐 / 私人雷达 / 我喜欢的, hearts synced to NetEase,
  VIP/试听 tags, and 「VIP 歌曲用资料库音源」. Streams are requested only when a song starts (their URLs expire),
  at 极高 with a 标准 retry when that gives only a preview clip. Same weapi/eapi requests as the iOS app
  (app/src/main/java/com/privsong/app/netease)
- Lyrics in the now-playing panel, synced and tap-to-seek: NetEase serves LRC; Emby songs are read from the
  file's own tags over HTTP range requests (ID3 USLT/TXXX, FLAC Vorbis comments, MP4 ©lyr)

Unit tests (`./gradlew testReleaseUnitTest`) check the NetEase crypto against the iOS reference vectors, plus the
LRC parser, the tag reader, and the fnOS client against a local web server.

The [end-to-end tests](../.github/workflows/e2e.yml) install the debug build on an Android 8.1 tablet emulator the
size of the Tmall Genie CC and on an Android 15 phone, and sign in, play and edit against `../tests/media-server`.

On Android 8.1 the VIP matcher can't fold Traditional to Simplified Chinese (android.icu's Transliterator is
Android 10+), so 說好的幸福呢 only matches a library title written the same way there.

Not ported yet: the local-address
switching of the iOS app, and CarPlay (no Android counterpart planned).
