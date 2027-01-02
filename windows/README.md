# PrivSong (私音) — Windows

Music client for Windows that plays from an Emby server or from fnOS Music (飞牛音乐), the counterpart of the
iOS app in `../ios/PrivSong` and the Android app in `../androidpad`. Written in Rust with [GPUI](https://www.gpui.rs) (through `gpui-kit`): one native executable,
drawn on the GPU, with no browser engine and no runtime to install. It runs on 64-bit Windows 10 1809 and later;
the Mica background needs Windows 11.

## Layout

```text
src/data/        the music server (source.rs, over emby.rs and fnos.rs), models, settings and caches on disk,
                 search, audiobook progress
src/netease/     NetEase Cloud Music: weapi/eapi requests, QR login, matching VIP songs to the library
src/lyrics/      LRC parser, and lyrics read from a file's own tags over HTTP ranges
src/platform/    Win32: single instance, DPAPI, Mica, taskbar buttons, tray, Chinese collation
src/player/      the queue, the engine around Windows' MediaPlayer, and the downloads that feed it: a song's
                 file (stream.rs) and the playlist and segments of a transcode (hls.rs)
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
`PrivSong-windows-1.1-24-setup.exe`. The setup puts the same program in a folder of your choice, by default
`C:\Program Files\PrivSong`, and asks for administrator rights to do so.

Neither file is code-signed, so SmartScreen asks once on a new PC: choose 更多信息, then 仍要运行.

## Music servers

The sign-in page offers 飞牛音乐 and Emby; the choice is kept with the session. `MusicClient` in `src/data/source.rs`
passes each question on to the service the session is with. What a service can't do is in its `Capabilities`, which
the pages go by: with fnOS a playlist's songs can't be reordered, its name has 32 characters at most, and there's no
detecting of a local address (the one signed in with counts as local when it's a private address).

`src/data/fnos.rs` has everything about the protocol of fnOS Music, following
[its description](../docs/飞牛音乐接入规范.md). Its session cookie goes to the session's own scheme, host and port only:
redirects are followed by the app itself (`http::get_file`), so a file on a cloud drive is fetched without it.

Its transcodes are HLS with fragmented MP4: Opus under a bitrate limit, FLAC otherwise. Windows' own HLS source plays
them, but can't be given a cookie. So the app fetches the playlist and answers the source's `DownloadRequested` with
each segment it has fetched, and nothing goes through `INetCache` either. This was tried on Windows 11, where both
codecs play, have a length and seek; Microsoft doesn't list FLAC in MP4 as supported, and Windows 10 is untried. Where
the transcode doesn't play, the original file is tried next.

## Continuous integration

The Windows job of the [combined release](../.github/workflows/release.yml) runs Clippy, unit tests and
`package.ps1`. The installer and the portable executable, named `PrivSong-windows-…-portable.exe` there, are two
downloads in Actions and share the release `v<version>-<build>` with the other platforms.

## Version

`version` in `Cargo.toml` carries both numbers: `1.1.24` is `1.1 (24)`. The last number is the build number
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

The server session, its address included, and the NetEase cookie are encrypted with DPAPI, which ties them to
the Windows user and the PC. A file that can't be made sense of is kept as `.broken` before a new one replaces it.
Uninstalling leaves `PrivSong-data` in place.

`PRIVSONG_DATA_DIR` points the app at another folder, for tests. Copies with different data folders run beside each
other.

## What's in this version

- Sign-in to fnOS Music or Emby, with the library cached on disk per account, so a start shows it at once and
  refreshes it behind
- Settings → 清理缓存 shows total disk usage and clears covers and the library snapshot together
- Home: 每日推荐, 最近添加, 最近播放, 我的歌单, 有声书, each with a page that lists all of it
- Library: 歌曲 / 专辑 / 艺人 / 歌单 / 有声书 / 文件夹, 我喜欢的, 最近播放. Song lists sort by column, select with
  Ctrl and Shift, and drag onto a playlist in the sidebar
- Audiobooks: resume the book or a chapter, see completed chapters and the last position
- The server's playlists: create, rename, delete, edit the tracks, and drag them into order in the sidebar
- Search with history, suggestions and a best match, falling back to server search
- Now playing: a page over the window with synced lyrics (click a line to go there) and the queue (drag to
  reorder, 清空待播)
- The next song is loaded ahead, so songs follow each other within a few milliseconds; a sleep timer; the queue
  and its position are restored after a restart
- Stream failover (original → download → transcode), and a reconnect when a stream stalls. Formats Windows can't
  decode (APE, DSD, WavPack) go to the server's HLS transcode: AAC from Emby, FLAC from fnOS. So do the tracks of a
  CUE sheet on fnOS
- Quality settings of their own for 局域网 and 外网: with Emby the app plays from the server's local address whenever
  that answers
- Play reporting to Emby; fnOS is told of each song that was really heard
- 云音乐: QR login, 每日推荐 / 私人雷达 / 我喜欢的, hearts synced to NetEase, VIP/试听 tags, and VIP songs played from
  the server's library instead (「VIP 歌曲用 Emby 音源」, or 飞牛音乐)
- Motion: the player page slides up over the window, pages and panels come in, and colours, covers and lyrics
  change softly. A switch in the settings turns it off
- The transport stays in the middle of the window: as that gets narrower the volume moves into a flyout, the
  song's names go, and lyrics, queue and sleep timer move into a menu
- Windows: Mica, light and dark following the system, Segoe Fluent icons, the system media controls, previous /
  play / next on the taskbar thumbnail, and a tray icon that keeps music going when the window is closed (can be
  turned off)

Not ported: deleting a song's file from the server, which the iOS app offers.

## Testing against a server

[tests/media-server](../tests/media-server/server.mjs) serves one small library both as fnOS Music and as Emby. With
its address in `PRIVSONG_TEST_SERVER`, `cargo test` also signs in to both, loads the library, changes favorites and
playlists, reads songs and covers, and runs a transcode; without it those tests pass at once.

```powershell
node ..\tests\media-server\server.mjs --port 5666    # in another window
$env:PRIVSONG_TEST_SERVER = 'http://127.0.0.1:5666'; cargo test
cargo test -- --ignored behind_a_cookie                # plays that transcode; needs an audio device
```

## Testing the UI

A debug build with the `driver` feature takes clicks and keys from a script and saves screenshots. The window is
drawn off screen, so this also works without a desktop:

```powershell
$env:GPUI_KIT_DRIVER = 'stdin'; $env:GPUI_KIT_DRIVER_SIZE = '1240x800'; $env:PRIVSONG_DATA_DIR = "$env:TEMP\privsong-test"
"wait 1000`nclick 70 187`nwait 500`nscreenshot $env:TEMP\songs.png`nquit" | cargo run --features driver
```

Three more tests play real sound. They are ignored by default and need an audio device and an Emby server whose audio
ids match those in `src/player/engine.rs`:

```powershell
$env:PRIVSONG_TEST_SERVER = 'http://127.0.0.1:8096/emby'; cargo test -- --ignored --nocapture --skip behind_a_cookie
```
