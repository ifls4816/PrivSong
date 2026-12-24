# PrivSong (私音) — iOS

The original app: a native Emby music client for iOS 26.1+, built with SwiftUI and AVPlayer. The Android
tablet port in `../androidpad` reimplements the same screens and behaviour in Kotlin.

## Layout

```text
PrivSong/            SwiftUI sources, Info.plist, Assets.xcassets
PrivSongTests/       regression and unit tests
PrivSong.xcodeproj   project and shared "PrivSong" scheme
```

## Run

Open `PrivSong.xcodeproj` in Xcode 26 or later, pick an iOS 26.1+ iPhone simulator or device, then run the
`PrivSong` scheme.

## Continuous integration

Two workflows live at the repository root.

- The iOS job of the [combined release](../.github/workflows/release.yml) — `xcodebuild build` for `iphoneos` on the `macos-26` runner. CI has no signing certificate, so
  the IPA is **unsigned** and must be re-signed (Sideloadly / AltStore / SideStore) before installing.
- `Regression tests` — runs the test suite on iOS 26 and iOS 27 simulators.

The IPA is included in the combined Actions archive and published alongside Android and Windows on main.
The build log and each simulator’s `test-ios-<major>` bundle remain separate diagnostics.

## Version

`MARKETING_VERSION` (`1.0`) and `CURRENT_PROJECT_VERSION` (`21`) live in `PrivSong.xcodeproj/project.pbxproj`;
`Info.plist` reads them as `CFBundleShortVersionString` / `CFBundleVersion`.

Both fields are kept in step with the Android `versionName` / `versionCode`, so `1.0 (21)` identifies one build
on either platform. Releases are tagged `v<version>-<build>`, e.g. `v1.0-21`.

## What's in this version

- Apple Music style SwiftUI tabs: Listen Now, Library, Search, Settings
- Emby username/password authentication
- Local session restore with Keychain credentials and account-scoped library, queue, and history
- Music library fetch through Emby audio item APIs
- Album artwork loading from Emby image endpoints
- Streaming playback through Emby audio stream URLs
- Mini player and full now playing screen
- Search against the Emby music library

- 云音乐 QR sign-in, daily recommendations, personal radar, likes, and login recovery
- Playlist editing, audiobook resume, synced lyrics, sleep timer and network-specific quality
- Settings → 清理缓存 shows total disk usage and clears covers and the library snapshot together

## Notes

Server addresses default to HTTPS. For Emby servers on a trusted local network that only support HTTP, enter
the full `http://` address and allow Local Network access when iOS prompts. HTTP sends login credentials in
plaintext.
