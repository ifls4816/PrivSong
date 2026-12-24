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
.github/        CI: ios/** is built and tested, androidpad/** and windows/** are built and published
```

The three folders are siblings with nothing shared between them: no script, no generated file and no build
output crosses over, so any of them can be moved or copied on its own without breaking the others.

## Cross-platform checks

See the [feature matrix](docs/功能对齐表.md), [playback queue cases](docs/播放队列行为规范.md)
and [account and cache behavior](docs/数据同步规范.md). Run `pwsh -File scripts/check-parity.ps1`
to check version alignment and the shared cloud login cases. The individual apps still build independently.

## Version

All platforms carry the same pair of numbers — **1.0 (20)** — so a version means the same thing on each of
them.

| | Marketing version | Build number |
|---|---|---|
| iOS | `MARKETING_VERSION` in `ios/PrivSong.xcodeproj/project.pbxproj` | `CURRENT_PROJECT_VERSION` |
| Android | `versionName` in `androidpad/app/build.gradle.kts` | `versionCode` |
| Windows | first two numbers of `version` in `windows/Cargo.toml` | the last number: `1.0.20` is 1.0 (20) |

The pairs move together: bump the marketing version for a feature release, and bump the build number for
every build you actually install. The build number is shared rather than tracked per platform because it only
ever goes up anyway — the Tmall Genie CC refuses to replace an install at the same `versionCode` — and a
shared number keeps `1.0 (20)` identifying one build instead of three.

Releases are tagged `<platform>-v<version>-<build>`, for example `android-v1.0-20`,
`ios-v1.0-20` or `windows-v1.0-20`.

## Run

- **iOS** — open `ios/PrivSong.xcodeproj` in Xcode 26 or later, then run the `PrivSong` scheme on an iOS
  26.1+ simulator or device.
- **Android** — `cd androidpad && ./gradlew assembleRelease`, then install the APK from
  `app/build/outputs/apk/release/`. JDK 17 and the Android SDK are required; the Android README has the
  environment variables.
- **Windows** — `cd windows`, then `cargo run`, or `.\package.ps1` for the installer. Rust and the Visual Studio
  Build Tools are required.

Android APKs and the Windows installer are published to the Releases page automatically on every build of
`androidpad/**` or `windows/**` on `main`.
The iOS IPA is attached by hand.

## Server addresses

The apps accept the same Emby server addresses, and all default to HTTPS:

```text
https://music.example.com
```
