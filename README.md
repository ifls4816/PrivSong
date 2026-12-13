# PrivSong (私音)

Emby music client for two platforms, kept as one repository:

- `ios/` — the original app, SwiftUI and AVPlayer, iOS 26.1+. See [ios/README.md](ios/README.md).
- `androidpad/` — the Android tablet port, Kotlin with Jetpack Compose and Media3.
  See [androidpad/README.md](androidpad/README.md).

Each platform README carries its own build steps, CI workflows, version fields and feature list. This file
only covers what the two have in common.

## Layout

```text
ios/            Xcode project (SwiftUI app + PrivSongTests)
androidpad/     Android tablet port (Kotlin, Jetpack Compose, Media3)
.github/        CI: ios/** is built and tested, androidpad/** is built and published
```

The two folders are siblings with nothing shared between them: no script, no generated file and no build
output crosses over, so either can be moved or copied on its own without breaking the other.

## Version

Both platforms carry the same pair of numbers — **1.0 (19)** — so a version means the same thing on either
side.

| | Marketing version | Build number |
|---|---|---|
| iOS | `MARKETING_VERSION` in `ios/PrivSong.xcodeproj/project.pbxproj` | `CURRENT_PROJECT_VERSION` |
| Android | `versionName` in `androidpad/app/build.gradle.kts` | `versionCode` |

The two pairs move together: bump the marketing version for a feature release, and bump the build number for
every build you actually install. The build number is shared rather than tracked per platform because it only
ever goes up anyway — the Tmall Genie CC refuses to replace an install at the same `versionCode` — and a
shared number keeps `1.0 (19)` identifying one build instead of two.

Releases are tagged `<platform>-v<version>-<build>`, for example `android-v1.0-19` or `ios-v1.0-19`.

## Run

- **iOS** — open `ios/PrivSong.xcodeproj` in Xcode 26 or later, then run the `PrivSong` scheme on an iOS
  26.1+ simulator or device.
- **Android** — `cd androidpad && ./gradlew assembleRelease`, then install the APK from
  `app/build/outputs/apk/release/`. JDK 17 and the Android SDK are required; the Android README has the
  environment variables.

Android APKs are published to the Releases page automatically on every build of `androidpad/**` on `main`.
The iOS IPA is attached by hand.

## Server addresses

Both apps accept the same Emby server addresses, and both default to HTTPS:

```text
https://music.example.com
```
