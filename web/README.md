# PrivSong (私音) — Web

The PrivSong music player in the browser, for fnOS Music (飞牛音乐) and Emby, with NetEase Cloud Music (云音乐)
beside either. A React page and a small gateway that talks to the servers for it: fnOS and NetEase answer no page
but their own (no CORS headers, a cookie, signed or encrypted requests), so the browser can't reach them directly. Works in Chrome and Edge 123+, Firefox 120+ and Safari 17.5+,
and can be installed as an app.

## Layout

```text
server/     the gateway: sessions, media proxy, and one file per music server
  fnos.ts     everything known about the fnOS protocol (docs/飞牛音乐接入规范.md)
  emby.ts     Emby, with the same requests as the Android app
  netease.ts  NetEase, with the same requests as the Windows app; neteaseCrypto.ts encrypts them
  app.ts      the /api routes the page uses, the same for both
shared/     the types the page and the gateway share
src/        the page
  player/     the queue, the two audio decks that take turns, media keys, shortcuts
  library/    grouping, search ranking, audiobook progress, the picks of the day, NetEase songs in the library
  state/      what the interface observes: session, library, NetEase, settings
  shell/      sidebar, player bar, player page; pages/ and ui/ hold the rest
plugins/    the service worker and the Vite plugin that fills in its file list
test/       unit tests; e2e/ has the Playwright tests
```

## Run

Needs Node 22.12 or later.

```sh
npm ci
npm run dev                        # http://localhost:5180, reloading on changes
npm run build && npm start         # the real thing, on port 5180
```

`dist/` is all that runs: the gateway is packed into one file and needs no `node_modules`.

## Configure

Everything is optional and set in the environment.

| Variable | Default | |
|---|---|---|
| `PORT` | `5180` | |
| `HOST` | `0.0.0.0` | the address to listen on |
| `PRIVSONG_SERVER` | | the one music server to talk to; sign-in then only asks for a name and password |
| `PRIVSONG_SERVER_KIND` | `fnos` | `fnos` or `emby`, for `PRIVSONG_SERVER` |
| `PRIVSONG_DATA` | `./data` | where the session key is kept |
| `NODE_EXTRA_CA_CERTS` | | a CA file, for a music server whose HTTPS certificate is self-signed |
| `PRIVSONG_NETEASE_URL` | | for tests only: a server that stands in for all of NetEase's, with their logins and files |

## Deploy next to fnOS

On the NAS, or on any machine that can reach it, with Docker:

```sh
echo 'PRIVSONG_SERVER=http://host.docker.internal:5666' > .env
docker compose up -d --build
```

Then open `http://<NAS>:5180`. `host.docker.internal` is the machine Docker runs on; for a server elsewhere write
its own address. The container runs without root, with a read-only file system and one volume for the key.

Over plain HTTP the player works, but browsers keep installing, offline start and the cover cache for HTTPS. For
those, or for use from outside, put a reverse proxy with a certificate in front. It has to pass on `Host` and set
`X-Forwarded-Proto`, serve the app at the root of its host name, and not buffer responses:

```nginx
location / {
    proxy_pass http://127.0.0.1:5180;
    proxy_set_header Host $host;
    proxy_set_header X-Forwarded-Proto $scheme;
    proxy_buffering off;
}
```

## Security

- The music server's token never reaches the browser. It's sealed with AES-256-GCM into a cookie that scripts
  can't read (`HttpOnly`, `SameSite=Strict`, `Secure` over HTTPS); the gateway itself remembers no one. The key is
  `session.key` in `PRIVSONG_DATA`: whoever has it and a cookie has that login, and deleting it signs everyone out.
- The NetEase login is sealed the same way in a cookie of its own, so signing out of one leaves the other. It only
  goes to NetEase's two API hosts. Songs and pictures come from NetEase's CDN, which is asked without it, and the
  gateway fetches them from no other host (`126.net`, `127.net`, `music.163.com`).
- Passwords are passed on once at sign-in, and neither stored nor logged.
- A request that changes something must come from the gateway's own page (`Sec-Fetch-Site`, or `Origin` where
  browsers leave that out).
- The browser can only name songs, covers and folders, never an address other than of a file on NetEase's CDN. A stream that redirects to a cloud drive
  is followed by the gateway, which leaves the login behind.
- **Set `PRIVSONG_SERVER` if strangers can reach the gateway.** Without it, anyone who opens the sign-in page can
  make it try to connect to any address it can reach. What such a server redirects to is only fetched from the
  internet or from that server itself, never from another machine behind the gateway; with `PRIVSONG_SERVER` set, the
  server is trusted to redirect anywhere. There is no limit on sign-in attempts beyond the music server's own, and the
  music server sees them all come from the gateway.

## Playback

「无损」 plays the original file. Formats a browser can't decode (APE, DSD, WMA, ALAC outside Safari), tracks of a
whole-disc CUE file and every other quality go through the server's transcoder over HLS: on fnOS to Opus, or to FLAC
for Safari, CUE tracks and 「无损」; on Emby to AAC. When a stream fails the next way is tried, then the next song;
after a whole queue or ten songs in a row the player stops.

| Keys | |
|---|---|
| Space | play / pause |
| ←, → | back / ahead 10 seconds |
| Ctrl+←, Ctrl+→ | previous / next song |
| Ctrl+↑, Ctrl+↓, M | volume, mute |
| S, R | shuffle, repeat |
| L, Q | lyrics, queue |
| /, Ctrl+K | search |
| Esc | close the player page |

fnOS can't order the songs in a playlist or hold one twice, so the arrows in the playlist editor only show for Emby.

## NetEase Cloud Music

「云音乐」 signs in with a code scanned by the NetEase app and shows 每日推荐, 私人雷达 and 我喜欢的. NetEase isn't
contacted before that page is opened or one of its songs is in the queue. Those songs share the queue, lyrics and hearts with
the library's, but the music server hears nothing of them: they aren't in its history or in 最近播放, and can't go
into its playlists. They stream as MP3 at up to 320 kbps whatever the quality in 设置. Where NetEase only gives a clip,
that plays, marked 「试听」; a song without any stream is skipped.

With 「VIP 歌曲用资料库音源」 on, the VIP songs in 我喜欢的 play from the library when it has the same title by the same
artist, and are greyed out otherwise.

## Tests

```sh
npm run check                                  # types, lint, unit tests
npx playwright install --with-deps chromium    # once; also webkit
npm run build && npm run e2e                   # add -- --project=chromium for one browser
```

The e2e tests start the mock fnOS, Emby and NetEase server from `../tests/media-server` and the built gateway by themselves,
one of each per worker, on free ports. WebKit skips the tests that need sound where its build can't play any.

`test/fnos-protocol.test.ts` carries the one line of `../tests/fixtures/fnos-protocol.json` that every client checks
its protocol code against; `../scripts/check-parity.ps1` compares the copies.

## Version

`version` in `package.json` carries both numbers: `1.1.23` is `1.1 (23)`, the same as on the other platforms.
