# PrivSong (私音)

Emby music client. The iOS app is the original: SwiftUI and AVPlayer, iOS 26.1+. The Android tablet port in
`androidpad/` reimplements it in Kotlin with Jetpack Compose and Media3.

## Layout

Each platform has its own top-level folder, side by side:

```text
ios/         Xcode project (SwiftUI app + PrivSongTests)
androidpad/  Android tablet port (Kotlin, Jetpack Compose, Media3)
```

## Run

iOS: open `ios/PrivSong.xcodeproj` in Xcode 26 or later, choose an iOS 26.1+ iPhone simulator or device, then run the `PrivSong` scheme. On GitHub Actions, the `Build IPA` workflow builds the unsigned IPA with Xcode 27, and the separate `Regression tests` workflow runs the regression suite on iOS 26 and iOS 27 simulators.

Android: see `androidpad/README.md` for the JDK/SDK setup, `./gradlew assembleRelease`, and installing on the Tmall Genie CC.

The sign-in screen accepts Emby server addresses such as:

```text
https://music.example.com
```

## Current Features

- Apple Music style SwiftUI tabs: Listen Now, Library, Search, Settings
- Emby username/password authentication
- Local session restore with Keychain credentials and account-scoped library, queue, and history
- Music library fetch through Emby audio item APIs
- Album artwork loading from Emby image endpoints
- Streaming playback through Emby audio stream URLs
- Mini player and full now playing screen
- Search against the Emby music library

## Notes

Server addresses default to HTTPS. For Emby servers on a trusted local network that only support HTTP, enter the full `http://` address and allow Local Network access when iOS prompts. HTTP sends login credentials in plaintext.
