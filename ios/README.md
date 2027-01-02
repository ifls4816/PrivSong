# PrivSong (私音) — iOS and Apple TV

The original app: a native client for fnOS Music (飞牛音乐) and Emby on iOS 26.1+, built with SwiftUI and AVPlayer,
and its Apple TV sibling for tvOS 26+. The Android port in `../androidpad` reimplements the same screens and behaviour in Kotlin.

## Layout

```text
PrivSong/            SwiftUI sources, Info.plist, Assets.xcassets
PrivSongTests/       regression and unit tests
PrivSongTV/          the Apple TV app's own screens, Info.plist and layered icon
PrivSongTopShelf/    the extension that fills the Apple TV's Top Shelf
PrivSongTVUITests/   the Apple TV app driven with the remote
PrivSong.xcodeproj   project with the "PrivSong" and "PrivSongTV" schemes
```

The Apple TV app compiles `Networking`, `Models`, `Store` and `Playback` from `PrivSong/` as they are, with
`AppTheme`, `ArtworkView` and `DiskCacheMaintenance` from its views. `MusicSource` stands between them and the
server: `EmbyClient` is one, `FnosClient` the other and the only file that knows the fnOS protocol.

## Run

Open `PrivSong.xcodeproj` in Xcode 26 or later, pick an iOS 26.1+ iPhone simulator or device, then run the
`PrivSong` scheme. `PrivSongTV` runs on a tvOS 26+ Apple TV.

## Continuous integration

Two workflows live at the repository root.

- The iOS job of the [combined release](../.github/workflows/release.yml) — `xcodebuild build` for `iphoneos` on the `macos-26` runner. CI has no signing certificate, so
  the IPA is **unsigned** and must be re-signed (Sideloadly / AltStore / SideStore) before installing.
  The Apple TV job does the same for `appletvos`, and leaves the entitlements in the package for whoever signs it.
- `Regression tests` — runs the test suite on iOS 26 and iOS 27 simulators, and the Apple TV tests on tvOS 26 and 27.
  Both start `../tests/media-server` and really play from it.

The IPA is a download of its own in Actions, and published with the other platforms' packages.
The build log and each simulator’s `test-ios-<major>` bundle remain separate diagnostics.

## Version

`MARKETING_VERSION` (`1.1`) and `CURRENT_PROJECT_VERSION` (`22`) live in `PrivSong.xcodeproj/project.pbxproj`;
`Info.plist` reads them as `CFBundleShortVersionString` / `CFBundleVersion`.

Both fields are kept in step with the Android `versionName` / `versionCode`, so `1.1 (23)` identifies one build
on either platform. Releases are tagged `v<version>-<build>`, e.g. `v1.1-23`.

## What's in this version

- Apple Music style SwiftUI tabs: Listen Now, Library, Search, Settings
- fnOS Music or Emby, chosen at sign-in, with user name and password
- Local session restore with Keychain credentials and account-scoped library, queue, and history
- Streaming of the original file, or of the server's HLS transcode for a lower quality or a format AVPlayer
  doesn't read
- Mini player and full now playing screen
- Search across the library
- 云音乐 QR sign-in, daily recommendations, personal radar, likes, and login recovery
- Playlist editing, 加入歌单 from a song's menu or the player, audiobook resume, synced lyrics, sleep timer and
  network-specific quality
- Settings → 清理缓存 shows total disk usage and clears covers and the library snapshot together

On Apple TV there are five tabs. 正在播放 is a full-screen player with synced lyrics, the queue and a progress bar that
seeks with the clickpad. 首页 leads to search, songs, albums, artists, playlists, audiobooks, favorites and folders
through its tiles, with 最近播放 below them. 发现 has the picks of the day, 最近添加 and 最常播放. 云音乐 signs in with a code to
scan and holds the account's three lists. 设置 is the fifth. Hold the clickpad on a song for 下一首播放 and 喜欢. With the
app in the top row of the home screen, the Top Shelf shows the first six of 每日推荐; a card plays its song. Playlist
editing, the sleep timer and CarPlay stay on the iPhone. An Apple TV is taken to be at home with the server: it plays
from the address signed in with, at one quality. tvOS may empty the only folder it lets an app write to, so the library
cache and the saved queue can be gone after a while; audiobook positions are kept in the settings as well.

## Notes

Emby addresses default to HTTPS. For servers on a trusted local network that only support HTTP, enter
the full `http://` address and allow Local Network access when iOS prompts. fnOS Music addresses at home may be
typed bare and mean HTTP on port 5666. HTTP sends login credentials in
plaintext.

The Top Shelf's songs reach the home screen through an App Group shared with the extension, so the tool that signs the
Apple TV package has to keep the extension and grant both an App Group. Without either the home screen shows the static
image and everything else works as before; 设置 says which one is missing.

The extension's target is a plain `app-extension`. One of the older kind, `tv-app-extension`, is gone as soon as tvOS 26
starts it, and the home screen shows the static image without a word.
