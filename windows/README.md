# PrivSong (私音) — Windows

Emby music client for Windows, the counterpart of the iOS app in `../ios/PrivSong` and the Android app in
`../androidpad`. Written in Rust with [GPUI](https://www.gpui.rs) (through `gpui-kit`): one native executable,
drawn on the GPU, with no browser engine and no runtime to install. It runs on 64-bit Windows 10 1809 and later;
the Mica background needs Windows 11.

## Layout

```text
src/data/        Emby client, models, settings and caches on disk, search, audiobook progress
src/netease/     NetEase Cloud Music: weapi/eapi requests, QR login, matching VIP songs to Emby
src/lyrics/      LRC parser, and lyrics read from a file's own tags over HTTP ranges
src/platform/    Win32: single instance, DPAPI, Mica, taskbar buttons, tray, Chinese collation
src/player/      the queue, the engine around Windows' MediaPlayer, and the song download that feeds it
src/state/       what the UI observes: library, player, lyrics, artwork, NetEase account
src/ui/          the window, its pages and controls
assets/          the app icon and the few drawings the component library asks for
installer/       Inno Setup script, with the Simplified Chinese messages Inno doesn't ship
package.ps1      builds the release program and the installer
```

## Build

Needs Rust (the `x86_64-pc-windows-msvc` toolchain) and the Visual Studio Build Tools with the Windows SDK.

```powershell
cargo run              # a debug build
cargo test             # unit tests
.\package.ps1          # release build, packed into dist\
```

`package.ps1` leaves two files in `dist\`: `PrivSong.exe`, the whole app in one file, and, when
[Inno Setup 6](https://jrsoftware.org/isinfo.php) is installed (`winget install JRSoftware.InnoSetup`),
`PrivSong-windows-1.0-20-setup.exe`. The setup puts the same program in a folder of your choice, by default
`C:\Program Files\PrivSong`, and asks for administrator rights to do so.

Neither file is code-signed, so SmartScreen asks once on a new PC: choose 更多信息, then 仍要运行.

## Continuous integration

`.github/workflows/windows-build.yml` runs on every push that touches `windows/**`: clippy, unit tests, then
`package.ps1`. On `main` it publishes the program and the setup to the Releases page under the tag
`windows-v<version>-<build>`; re-running the same version replaces the files instead of creating a second tag.

## Version

`version` in `Cargo.toml` carries both numbers: `1.0.20` is `1.0 (20)`. The last number is the build number
shared with iOS and Android, so raise it for every build that gets installed.

## Keyboard

| Keys | |
|---|---|
| Space, Ctrl+P | play / pause |
| Ctrl+→, Ctrl+← | next / previous song |
| Ctrl+Shift+→, Ctrl+Shift+← | skip ahead / back |
| Ctrl+↑, Ctrl+↓, Ctrl+M | volume, mute |
| Ctrl+H, Ctrl+T | shuffle, repeat |
| Ctrl+L | open or close the player page |
| Ctrl+F, Ctrl+E | search |
| F5, Ctrl+R | refresh the library |
| Alt+←, the mouse's back button | back |
| F11, Ctrl+, | full screen, settings |
| In a song list: ↑ ↓ Home End PgUp PgDn, with Shift, Ctrl+A | select |
| Enter, Delete | play the selection, take it out of the playlist being edited |

Media keys, headset buttons and the volume flyout work whether or not the window is in front.

## Where things are kept

Everything is in `PrivSong-data`, beside `PrivSong.exe`: settings, the cached library, covers, the queue and the
log (`privsong.log`). For an installed copy that's `C:\Program Files\PrivSong\PrivSong-data`. Nothing goes into the
user's profile; songs are streamed through memory, since Windows' own streaming would leave copies in `INetCache`.

In there each Windows user has a folder of their own, named after their account's SID, that no other user of the PC
can open. What an earlier version kept in `PrivSong-data` itself moves into the folder of the user it belongs to.

`PrivSong.exe` also runs without being installed, and replacing just that file updates it. Copying it together with
`PrivSong-data` moves the app on the same PC; on another PC, or for another user, it starts afresh. In a folder it
can't write to, the app says so and doesn't start.

The Emby session, the server's address included, and the NetEase cookie are encrypted with DPAPI, which ties them to
the Windows user and the PC. A file that can't be made sense of is kept as `.broken` before a new one replaces it.
Uninstalling leaves `PrivSong-data` in place.

`PRIVSONG_DATA_DIR` points the app at another folder, for tests. Copies with different data folders run beside each
other.

## What's in this version

- Emby sign-in, with the library cached on disk per account, so a start shows it at once and refreshes it behind
- Settings → 缓存管理 shows and clears shared disk artwork and the current account’s library snapshot separately
- Home: 每日推荐, 最近添加, 最近播放, 我的歌单, 有声书, each with a page that lists all of it
- Library: 歌曲 / 专辑 / 艺人 / 歌单 / 有声书 / 文件夹, 我喜欢的, 最近播放. Song lists sort by column, select with
  Ctrl and Shift, and drag onto a playlist in the sidebar
- Audiobooks: resume the book or a chapter, see completed chapters and the last position
- Emby playlists: create, rename, delete, edit the tracks, and drag them into order in the sidebar
- Search with history, suggestions and a best match, falling back to server search
- Now playing: a page over the window with synced lyrics (click a line to go there) and the queue (drag to
  reorder, 清空待播)
- The next song is loaded ahead, so songs follow each other within a few milliseconds; a sleep timer; the queue
  and its position are restored after a restart
- Stream failover (original → download → transcode), and a reconnect when a stream stalls. Formats Windows can't
  decode (APE, DSD, WavPack) go to Emby's AAC HLS transcode
- Quality settings of their own for 局域网 and 外网: the app plays from the server's local address whenever that
  answers
- Play reporting to Emby
- 云音乐: QR login, 每日推荐 / 私人雷达 / 我喜欢的, hearts synced to NetEase, VIP/试听 tags, and 「VIP 歌曲用 Emby 音源」
- Motion: the player page slides up over the window, pages and panels come in, and colours, covers and lyrics
  change softly. A switch in the settings turns it off
- The transport stays in the middle of the window: as that gets narrower the volume moves into a flyout, the
  song's names go, and lyrics, queue and sleep timer move into a menu
- Windows: Mica, light and dark following the system, Segoe Fluent icons, the system media controls, previous /
  play / next on the taskbar thumbnail, and a tray icon that keeps music going when the window is closed (can be
  turned off)

Not ported: deleting a song's file from the server, which the iOS app offers.

## Testing the UI

A debug build with the `driver` feature takes clicks and keys from a script and saves screenshots. The window is
drawn off screen, so this also works without a desktop:

```powershell
$env:GPUI_KIT_DRIVER = 'stdin'; $env:GPUI_KIT_DRIVER_SIZE = '1240x800'; $env:PRIVSONG_DATA_DIR = "$env:TEMP\privsong-test"
"wait 1000`nclick 70 187`nwait 500`nscreenshot $env:TEMP\songs.png`nquit" | cargo run --features driver
```

Three tests play real sound. They are ignored by default and need an audio device and an Emby server whose audio
ids match those in `src/player/engine.rs`:

```powershell
$env:PRIVSONG_TEST_SERVER = 'http://127.0.0.1:8096/emby'; cargo test -- --ignored --nocapture
```
