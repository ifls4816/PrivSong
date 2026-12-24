# PrivSong (私音)

Emby music client for three platforms, kept as one repository:

- `ios/` — the original app, SwiftUI and AVPlayer, iOS 26.1+. See [ios/README.md](ios/README.md).
- `androidpad/` — the Android tablet port, Kotlin with Jetpack Compose and Media3.
  See [androidpad/README.md](androidpad/README.md).
- `windows/` — the Windows client, native Rust with GPUI, Windows 10 1809+. See
  [windows/README.md](windows/README.md).

Each platform README carries its own build steps, CI workflows, version fields and feature list. This file
only covers what they have in common.

## Layout

```text
ios/            Xcode project (SwiftUI app + PrivSongTests)
androidpad/     Android tablet port (Kotlin, Jetpack Compose, Media3)
windows/        Windows client (Rust, GPUI)
.github/        CI for the combined release and separate iOS simulator tests
```

The three folders are siblings with nothing shared between them: no script, no generated file and no build
output crosses over, so any of them can be moved or copied on its own without breaking the others.

## Cross-platform checks

See the [feature matrix](docs/功能对齐表.md), [playback queue cases](docs/播放队列行为规范.md)
and [account and cache behavior](docs/数据同步规范.md). Run `pwsh -File scripts/check-parity.ps1`
to check version alignment and the shared cloud login cases. The individual apps still build independently.

## Version

All platforms carry the same pair of numbers — **1.0 (21)** — so a version means the same thing on each of
them.

| | Marketing version | Build number |
|---|---|---|
| iOS | `MARKETING_VERSION` in `ios/PrivSong.xcodeproj/project.pbxproj` | `CURRENT_PROJECT_VERSION` |
| Android | `versionName` in `androidpad/app/build.gradle.kts` | `versionCode` |
| Windows | first two numbers of `version` in `windows/Cargo.toml` | the last number: `1.0.21` is 1.0 (21) |

The pairs move together: bump the marketing version for a feature release, and bump the build number for
every build you actually install. The build number is shared rather than tracked per platform because it only
ever goes up anyway — the Tmall Genie CC refuses to replace an install at the same `versionCode` — and a
shared number keeps `1.0 (21)` identifying one build instead of three.

One tag identifies all platforms, for example `v1.0-21`.

## Run

- **iOS** — open `ios/PrivSong.xcodeproj` in Xcode 26 or later, then run the `PrivSong` scheme on an iOS
  26.1+ simulator or device.
- **Android** — `cd androidpad && ./gradlew assembleRelease`, then install the APK from
  `app/build/outputs/apk/release/`. JDK 17 and the Android SDK are required; the Android README has the
  environment variables.
- **Windows** — `cd windows`, then `cargo run`, or `.\package.ps1` for the installer. Rust and the Visual Studio
  Build Tools are required.

## Combined release

[PrivSong · 三端打包](.github/workflows/release.yml) checks version alignment, then builds Android, iOS
and Windows in parallel from the same commit. Changes to any app, the shared checks or this workflow
trigger the build. You can also choose **Run workflow** in Actions.

Download the combined `PrivSong-<version>-<build>` archive from Actions (14 days), or pick individual files
from the same GitHub Release.

| File | Installation |
|---|---|
| `PrivSong-android-1.0-21.apk` | Android tablet, debug signature |
| `PrivSong-ios-1.0-21-unsigned.ipa` | Sign before installing |
| `PrivSong-windows-1.0-21-setup.exe` | Windows x64 installer |
| `PrivSong.exe` | Portable Windows x64 app |

Only main publishes. A missing package blocks publication. Rerunning the same commit can replace its
assets. A different commit needs a new build number to publish. Pull requests and other branches only
produce Actions artifacts. iOS simulator regression tests run independently of packaging.

## Server addresses

The apps accept the same Emby server addresses, and all default to HTTPS:

```text
https://music.example.com
```
