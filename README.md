# PrivSong (私音)

Music client for fnOS Music (飞牛音乐) and Emby, native on each platform and kept as one repository:

- `ios/` — the original app, SwiftUI and AVPlayer, iOS 26.1+, and the Apple TV app that shares its core,
  tvOS 26+. See [ios/README.md](ios/README.md).
- `androidpad/` — the Android app for phones and tablets, Kotlin with Jetpack Compose and Media3.
  See [androidpad/README.md](androidpad/README.md).
- `windows/` — the Windows client, native Rust with GPUI, Windows 10 1809+. See
  [windows/README.md](windows/README.md).
- `web/` — the web client, React with a small gateway of its own. See [web/README.md](web/README.md).

Each platform README carries its own build steps, CI workflows, version fields and feature list. This file
only covers what they have in common.

## Layout

```text
ios/            Xcode project (iPhone app, Apple TV app and their tests)
androidpad/     Android phones and tablets (Kotlin, Jetpack Compose, Media3)
windows/        Windows client (Rust, GPUI)
web/            web client and gateway (TypeScript, React)
tests/          shared test cases, and a mock of fnOS Music and Emby for end-to-end tests
.github/        CI: the combined release, simulator tests, end-to-end tests
```

The four app folders are siblings with nothing shared between them: no script, no generated file and no build
output crosses over, so any of them can be moved or copied on its own without breaking the others.

## Cross-platform checks

See the [feature matrix](docs/功能对齐表.md), [playback queue cases](docs/播放队列行为规范.md),
[account and cache behavior](docs/数据同步规范.md) and [the fnOS Music protocol](docs/飞牛音乐接入规范.md). Run `pwsh -File scripts/check-parity.ps1`
to check version alignment and the shared cloud login and fnOS protocol cases. The individual apps still build independently.

## Version

All platforms carry the same pair of numbers — **1.1 (23)** — so a version means the same thing on each of
them.

| | Marketing version | Build number |
|---|---|---|
| iOS | `MARKETING_VERSION` in `ios/PrivSong.xcodeproj/project.pbxproj` | `CURRENT_PROJECT_VERSION` |
| Android | `versionName` in `androidpad/app/build.gradle.kts` | `versionCode` |
| Windows | first two numbers of `version` in `windows/Cargo.toml` | the last number: `1.1.23` is 1.1 (23) |
| Web | first two numbers of `version` in `web/package.json` | the last number |

The pairs move together: bump the marketing version for a feature release, and bump the build number for
every build you actually install. The build number is shared rather than tracked per platform because it only
ever goes up anyway — the Tmall Genie CC refuses to replace an install at the same `versionCode` — and a
shared number keeps `1.1 (23)` identifying one build instead of one per platform. The Apple TV app takes both fields from the
same Xcode project.

One tag identifies all platforms, for example `v1.1-23`.

## Run

- **iOS** — open `ios/PrivSong.xcodeproj` in Xcode 26 or later, then run the `PrivSong` scheme on an iOS
  26.1+ simulator or device.
- **Apple TV** — the `PrivSongTV` scheme of the same project, on a tvOS 26+ simulator or device.
- **Android** — `cd androidpad && ./gradlew assembleRelease`, then install the APK from
  `app/build/outputs/apk/release/`. JDK 17 and the Android SDK are required; the Android README has the
  environment variables.
- **Windows** — `cd windows`, then `cargo run`, or `.\package.ps1` for the installer. Rust and the Visual Studio
  Build Tools are required.
- **Web** — `cd web && npm ci && npm run build && npm start`, or the Docker image. Node 22 is required.

## Release

[PrivSong · 全端打包](.github/workflows/release.yml) checks version alignment, then builds every app
in parallel from the same commit. Changes to any app, the shared checks or this workflow
trigger the build. You can also choose **Run workflow** in Actions.

Each platform's package is a download of its own, on the run's page in Actions (14 days) and in the GitHub
Release. None is wrapped in another archive.

| File | Installation |
|---|---|
| `PrivSong-android-1.1-23.apk` | Android phones and tablets, debug signature |
| `PrivSong-ios-1.1-23-unsigned.ipa` | iPhone and iPad, sign before installing |
| `PrivSong-appletv-1.1-23-unsigned.ipa` | Apple TV, sign before installing |
| `PrivSong-web-1.1-23.tar.gz` | Web client, unpack and run with Node 22 or build the Docker image |
| `PrivSong-windows-1.1-23-setup.exe` | Windows x64 installer |
| `PrivSong-windows-1.1-23-portable.exe` | Portable Windows x64 app |

A push to main publishes. Another branch does when **Run workflow** is given `publish`. What a release says
is written in [.github/release-notes.md](.github/release-notes.md), whose first line names the version it is for.
A missing package blocks publication. Rerunning the same commit can replace its assets. A different commit needs a
new build number to publish. Pull requests and other branches only produce Actions artifacts. iOS simulator
regression tests run independently of packaging.

## Server addresses

Sign-in asks for the kind of server first. Emby addresses default to HTTPS:

```text
https://music.example.com
```

fnOS Music takes the address of the NAS, with or without `/music`. A bare address on the home network means
HTTP on port 5666, and the account is one of 飞牛音乐, not of fnOS itself:

```text
192.168.1.5
https://nas.example.com
```
