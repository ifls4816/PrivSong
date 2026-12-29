//! fnOS Music (飞牛音乐), the music service that comes with fnOS on a NAS. Its interface isn't
//! published: this follows docs/飞牛音乐接入规范.md, and all that knows the protocol is in this file, as
//! an update of fnOS may change it. Every call blocks.

use super::http::{self, Credential};
use super::models::*;
use super::source::{LibraryContent, Result, ServerError, StreamUrl, Transcode, distinct, fetched, for_each_song, is_song, needs_transcode, newest, other, over_limit};
use crate::lyrics::lrc::{self, LyricLine};
use crate::netease::client::uri_component_encode;
use crate::netease::crypto::{md5_hex, random_bytes};
use crate::platform::secret::sha256_hex;
use reqwest::Method;
use reqwest::blocking::RequestBuilder;
use serde::Deserialize;
use serde_json::{Value, json};
use std::collections::{BTreeMap, HashMap, HashSet};
use std::sync::mpsc::{self, RecvTimeoutError};
use std::sync::{Arc, Condvar, Mutex, MutexGuard};
use std::time::{Duration, Instant};
use url::{Host, Url};

const API: &str = "music/api/v1";
/// Both are in the script fnOS serves to every browser; they're nobody's credentials.
const SIGN_PREFIX: &str = "NDzZTVxnRKP8Z0jXg1VAMonaG8akvh";
const SIGN_KEY: &str = "6D5602D4-A342-4799-A0F0-BB795E7167D0";
/// Without HTTPS and with it, as fnOS is set up.
const PORTS: [u16; 2] = [5666, 5667];
/// How many entries of a listing to ask for at a time.
const PAGE: usize = 200;
/// Songs in one change to a playlist.
const BATCH: usize = 200;
/// How often the server wants to hear that a transcode is still listened to.
const HEARTBEAT: Duration = Duration::from_secs(10);

type Query<'a> = &'a [(&'a str, &'a str)];

// ---- Addresses ----

/// Whether the address is one that only means something on this network.
fn is_local(url: &Url) -> bool {
    match url.host() {
        Some(Host::Ipv4(ip)) => ip.is_private() || ip.is_loopback() || ip.is_link_local(),
        Some(Host::Domain(name)) => name == "localhost" || name.ends_with(".local"),
        _ => false,
    }
}

/// An address typed without http:// or https://, with the one that fits.
fn with_scheme(raw: &str) -> Result<String> {
    let parse = |scheme: &str| Url::parse(&format!("{scheme}://{raw}")).map_err(|_| ServerError::InvalidUrl);
    let mut plain = parse("http")?;
    // Each of the two leaves out its own default port, so it takes both to tell whether one was typed.
    let port = plain.port().or(parse("https")?.port());
    let local = is_local(&plain);
    if local && port.is_none() {
        let _ = plain.set_port(Some(PORTS[0]));
        return Ok(plain.into());
    }
    let secure = port == Some(PORTS[1]) || !local && port != Some(PORTS[0]);
    Ok(format!("{}://{raw}", if secure { "https" } else { "http" }))
}

/// The server's address without /music and what follows, which is how the browser shows it. What comes
/// before stays: a reverse proxy may have fnOS in a folder.
pub fn normalized_address(raw: &str) -> Result<Url> {
    let raw = raw.trim();
    let text = if raw.contains("://") { raw.to_string() } else { with_scheme(raw)? };
    let mut url = Url::parse(&text).map_err(|_| ServerError::InvalidUrl)?;
    let usable = matches!(url.scheme(), "http" | "https")
        && url.host_str().is_some_and(|host| !host.is_empty())
        && url.username().is_empty()
        && url.password().is_none()
        && url.query().is_none()
        && url.fragment().is_none();
    if !usable {
        return Err(ServerError::InvalidUrl);
    }
    let mut path = String::from("/");
    for part in url.path().split('/').take_while(|part| *part != "music").filter(|part| !part.is_empty()) {
        path.push_str(part);
        path.push('/');
    }
    url.set_path(&path);
    Ok(url)
}

fn endpoint(server: &str, path: &str, query: Query) -> Result<Url> {
    let mut url = Url::parse(&format!("{server}{API}{path}")).map_err(|_| ServerError::InvalidUrl)?;
    if !query.is_empty() {
        url.query_pairs_mut().extend_pairs(query);
    }
    Ok(url)
}

// ---- Requests ----

/// What `authx` signs: a GET's parameters by name, or whatever else is sent as it is.
fn signature(method: &Method, path: &str, query: Query, body: &str, nonce: &str, timestamp: &str) -> String {
    let data = if *method == Method::GET {
        let mut parameters = query.to_vec();
        parameters.sort();
        parameters.iter().map(|(name, value)| format!("{name}={value}")).collect::<Vec<_>>().join("&")
    } else {
        body.to_string()
    };
    md5_hex(&format!("{SIGN_PREFIX}_{path}_{nonce}_{timestamp}_{}_{SIGN_KEY}", md5_hex(&data)))
}

fn cookie(token: &str) -> String {
    format!("music-token={}", uri_component_encode(token))
}

/// A signed request. It isn't redirected anywhere: that would take the token along.
fn request(server: &str, token: Option<&str>, method: Method, path: &str, query: Query, body: String) -> Result<RequestBuilder> {
    let url = endpoint(server, path, query)?;
    let nonce = (100_000 + u32::from_le_bytes(random_bytes()) % 900_000).to_string();
    let timestamp = chrono::Utc::now().timestamp_millis().to_string();
    let sign = signature(&method, url.path(), query, &body, &nonce, &timestamp);
    let mut request = http::direct()
        .request(method, url)
        .header("authx", format!("nonce={nonce}&timestamp={timestamp}&sign={sign}"))
        .header("Accept", "application/json");
    if let Some(token) = token {
        request = request.header("Cookie", cookie(token));
    }
    if !body.is_empty() {
        request = request.header("Content-Type", "application/json").body(body);
    }
    Ok(request)
}

/// What every answer is wrapped in.
#[derive(Deserialize)]
struct Reply {
    code: i64,
    #[serde(default, deserialize_with = "null_default")]
    msg: String,
    #[serde(default)]
    data: Value,
}

fn read(request: RequestBuilder) -> Result<Value> {
    let network = |error| ServerError::Network(http::describe(error));
    let response = request.send().map_err(network)?;
    match response.status() {
        status if status.is_success() => {}
        status if status.as_u16() == 401 => return Err(ServerError::Unauthorized),
        status => return Err(ServerError::Server(status.as_u16())),
    }
    // Without the music service fnOS answers with a page.
    let reply: Reply = serde_json::from_str(&response.text().map_err(network)?)
        .map_err(|_| ServerError::Other("这个地址上没有找到飞牛音乐，请检查地址，并确认 NAS 上装了飞牛音乐".into()))?;
    match reply.code {
        0 => Ok(reply.data),
        120001 => Err(ServerError::Unauthorized),
        160001 => other("已经有同名的歌单了"),
        160002 => other("歌单数量已经到了飞牛音乐的上限"),
        code => Err(ServerError::Other(format!("飞牛音乐返回错误 {code}（{}）", reply.msg))),
    }
}

// ---- What the answers mean ----

fn text(value: &Value) -> Option<String> {
    value.as_str().filter(|text| !text.trim().is_empty()).map(str::to_string)
}

fn number(value: &Value) -> Option<i64> {
    value.as_i64().or_else(|| value.as_f64().map(|number| number as i64))
}

fn list(data: &Value) -> &[Value] {
    data["list"].as_array().map(Vec::as_slice).unwrap_or_default()
}

/// A date that may be in seconds or in milliseconds, as Emby writes it.
fn date(stamp: i64) -> Option<String> {
    let millis = match stamp {
        ..=0 => return None,
        1..100_000_000_000 => stamp * 1000,
        _ => stamp,
    };
    chrono::DateTime::from_timestamp_millis(millis).map(|date| date.to_rfc3339())
}

fn is_inside(path: &str, folder: &str) -> bool {
    path.strip_prefix(folder).is_some_and(|rest| rest.starts_with('/'))
}

/// A track as the app knows songs. Those in one of the `books` folders are chapters.
fn item(track: &Value, books: &[String]) -> Option<AudioItem> {
    let (album, spec) = (&track["album"], &track["audioSpec"]);
    let is_book = text(&spec["path"]).is_some_and(|path| books.iter().any(|folder| is_inside(&path, folder)));
    let codec = text(&spec["codec"]);
    let format = text(&spec["format"]).filter(|format| !format.eq_ignore_ascii_case("cue"));
    let cover = text(&track["coverId"]).or_else(|| text(&album["coverId"]));
    let positive = |value: &Value| number(value).filter(|number| *number > 0);
    Some(AudioItem {
        id: text(&track["guid"])?,
        name: text(&track["title"]).unwrap_or_else(|| "未知歌曲".into()),
        album: text(&album["name"]),
        album_id: text(&album["guid"]),
        artists: Some(track["artists"].as_array().into_iter().flatten().filter_map(|artist| text(&artist["name"])).collect()),
        kind: Some(if is_book { "AudioBook" } else { "Audio" }.into()),
        container: format.or_else(|| codec.clone()),
        bitrate: positive(&spec["bitrate"]),
        media_sources: codec.map(|codec| {
            let stream = MediaStream { codec: Some(codec), ..Default::default() };
            vec![MediaFile { media_streams: Some(vec![stream]), ..Default::default() }]
        }),
        run_time_ticks: positive(&track["duration"]).map(|millis| millis * 10_000),
        index_number: positive(&track["trackNo"]),
        parent_index_number: positive(&track["discNo"]),
        production_year: positive(&track["year"]),
        image_tags: cover.map(|id| BTreeMap::from([("Primary".to_string(), id)])),
        date_created: number(&track["createdAt"]).and_then(date),
        user_data: Some(UserData { is_favorite: track["isFavorite"].as_bool(), ..Default::default() }),
        is_cue: track["isCue"].as_bool() == Some(true),
        is_missing: number(&track["accessStatus"]).unwrap_or(0) != 0,
        ..Default::default()
    })
}

fn items(tracks: &[Value], books: &[String]) -> Vec<AudioItem> {
    tracks.iter().filter_map(|track| item(track, books)).collect()
}

fn playlist(entry: &Value) -> Option<MusicPlaylist> {
    Some(MusicPlaylist {
        id: text(&entry["guid"])?,
        name: text(&entry["name"]).unwrap_or_default(),
        song_count: number(&entry["trackCount"]).map(|count| count.max(0) as usize),
        image_tag: text(&entry["coverId"]),
    })
}

/// The lyrics marked as preferred, else the first there are, moved by their offset: a positive one
/// makes them come earlier. Entries with nothing in them don't count.
fn chosen_lyrics(data: &Value) -> Vec<LyricLine> {
    let preferred = text(&data["preferred"]);
    let written: Vec<&Value> =
        list(data).iter().filter(|lyrics| lyrics["content"].as_str().is_some_and(|content| !content.trim().is_empty())).collect();
    let chosen = written.iter().find(|lyrics| preferred.is_some() && text(&lyrics["guid"]) == preferred).or(written.first());
    let Some(lyrics) = chosen else { return Vec::new() };
    let offset = number(&lyrics["offset"]).unwrap_or(0);
    let mut lines = lrc::parse(lyrics["content"].as_str().unwrap_or_default());
    for line in &mut lines {
        line.time_ms = line.time_ms.map(|time| (time - offset).max(0));
    }
    lines
}

/// What to add and what to take out for a playlist that holds `current` to hold `wanted`. It has no
/// order to change, and holds a song only once.
fn difference(current: &[String], wanted: &[String]) -> (Vec<String>, Vec<String>) {
    let kept: HashSet<&str> = wanted.iter().map(String::as_str).collect();
    let mut there: HashSet<&str> = current.iter().map(String::as_str).collect();
    let added = wanted.iter().filter(|id| there.insert(id.as_str())).cloned().collect();
    let removed = current.iter().filter(|id| !kept.contains(id.as_str())).cloned().collect();
    (added, removed)
}

/// The server's libraries, those of audiobooks apart: only their names tell.
#[derive(Default)]
struct Libraries {
    /// Name and folder.
    music: Vec<(String, String)>,
    /// Folders.
    books: Vec<String>,
}

/// One page of a listing, and how many entries there are on all of them.
struct Page {
    entries: Vec<Value>,
    total: usize,
}

#[derive(Clone)]
pub struct FnosClient {
    device_id: Arc<str>,
    /// How many leases there are on each song's transcode, and a sign of there being one less.
    transcodes: Arc<(Mutex<HashMap<String, usize>>, Condvar)>,
}

/// Keeps a song's transcode going on the server until it's dropped.
pub struct TranscodeLease {
    _open: mpsc::Sender<()>,
}

impl FnosClient {
    pub fn new(device_id: &str) -> Self {
        // fnOS wants 32 hex digits, which is the UUID made at the first start without its hyphens.
        let plain = device_id.replace('-', "").to_lowercase();
        let usable = plain.len() == 32 && plain.bytes().all(|byte| byte.is_ascii_hexdigit());
        Self { device_id: if usable { plain } else { md5_hex(device_id) }.into(), transcodes: Default::default() }
    }

    fn get(&self, session: &ServerSession, path: &str, query: Query) -> Result<Value> {
        read(request(&session.server_url, Some(&session.access_token), Method::GET, path, query, String::new())?)
    }

    fn posting(&self, session: &ServerSession, path: &str, body: Value) -> Result<RequestBuilder> {
        request(&session.server_url, Some(&session.access_token), Method::POST, path, &[], body.to_string())
    }

    fn post(&self, session: &ServerSession, path: &str, body: Value) -> Result<Value> {
        read(self.posting(session, path, body)?)
    }

    fn page(&self, session: &ServerSession, path: &str, query: Query, number: usize, size: usize) -> Result<Page> {
        let (number, size) = (number.to_string(), size.to_string());
        let mut asked = vec![("page", number.as_str()), ("size", size.as_str())];
        asked.extend(query);
        let mut data = self.get(session, path, &asked)?;
        let total = data["total"].as_u64().unwrap_or(0) as usize;
        let entries = match data.get_mut("list").map(Value::take) {
            Some(Value::Array(entries)) => entries,
            _ => Vec::new(),
        };
        Ok(Page { entries, total })
    }

    /// Every entry of a listing. The server may give fewer at a time than it's asked for: what the
    /// first page then holds is the size the others are counted in.
    fn pages(&self, session: &ServerSession, path: &str, query: Query) -> Result<Vec<Value>> {
        let Page { mut entries, total } = self.page(session, path, query, 1, PAGE)?;
        let size = entries.len();
        if size == 0 {
            return Ok(entries);
        }
        let rest: Vec<usize> = (2..=total.div_ceil(size)).collect();
        for numbers in rest.chunks(4) {
            let found: Vec<Result<Page>> = std::thread::scope(|scope| {
                let asked: Vec<_> = numbers.iter().map(|number| scope.spawn(move || self.page(session, path, query, *number, size))).collect();
                asked.into_iter().map(|page| page.join().unwrap_or_else(|_| other("读取列表失败"))).collect()
            });
            for page in found {
                entries.extend(page?.entries);
            }
        }
        Ok(entries)
    }

    // ---- Account ----

    pub fn authenticate(&self, server: &str, username: &str, password: &str) -> Result<ServerSession> {
        let base = normalized_address(server)?;
        let body = json!({ "username": username, "password": sha256_hex(password), "deviceId": &*self.device_id });
        let signing_in = request(base.as_str(), None, Method::POST, "/user/password-login", &[], body.to_string())?;
        let data = read(signing_in).map_err(|error| match error {
            // Here it's the name and password that were turned down, not a session.
            ServerError::Unauthorized => ServerError::InvalidCredentials,
            error => error,
        })?;
        let (Some(token), Some(id)) = (text(&data["userToken"]), text(&data["user"]["guid"])) else {
            return other("飞牛音乐没有返回登录信息");
        };
        Ok(ServerSession {
            kind: SourceKind::Fnos,
            server_url: base.into(),
            user_id: id,
            username: text(&data["user"]["name"]).unwrap_or_else(|| username.to_string()),
            access_token: token,
        })
    }

    /// Has the server forget the login. The transcodes come first, as it takes the login to end them.
    pub fn sign_out(&self, session: &ServerSession) -> Result<()> {
        self.finish_transcodes(Duration::from_secs(5));
        let request = request(&session.server_url, Some(&session.access_token), Method::POST, "/user/logout", &[], String::new())?;
        read(request.timeout(Duration::from_secs(15))).map(drop)
    }

    pub fn is_session_authorized(&self, session: &ServerSession) -> Option<bool> {
        let request = request(&session.server_url, Some(&session.access_token), Method::GET, "/user/me", &[], String::new()).ok()?;
        match read(request.timeout(Duration::from_secs(10))) {
            Ok(_) => Some(true),
            Err(ServerError::Unauthorized) => Some(false),
            Err(_) => None,
        }
    }

    /// Players and covers show the token by itself; they don't sign.
    pub fn credential(&self, session: &ServerSession) -> Option<Credential> {
        Credential::new(&session.server_url, "Cookie", cookie(&session.access_token))
    }

    pub fn is_on_local_network(&self, session: &ServerSession) -> bool {
        Url::parse(&session.server_url).is_ok_and(|url| is_local(&url))
    }

    // ---- Library ----

    fn libraries(&self, session: &ServerSession) -> Result<Libraries> {
        let data = self.get(session, "/shared-library/list", &[])?;
        let mut libraries = Libraries::default();
        for library in list(&data) {
            let (Some(name), Some(folder)) = (text(&library["name"]), text(&library["path"])) else { continue };
            let folder = folder.trim_end_matches('/').to_string();
            let known = name.to_lowercase();
            if ["有声书", "听书", "audiobook"].iter().any(|word| known.contains(word)) {
                libraries.books.push(folder);
            } else {
                libraries.music.push((name, folder));
            }
        }
        Ok(libraries)
    }

    pub fn library_content(&self, session: &ServerSession) -> Result<LibraryContent> {
        let books = self.libraries(session)?.books;
        std::thread::scope(|scope| {
            let playlists = scope.spawn(|| fetched("playlists", self.playlists(session)));
            let history = scope.spawn(|| fetched("play history", self.page(session, "/play-history/list", &[], 1, 100)));
            let config = scope.spawn(|| fetched("configuration", self.get(session, "/sys/config", &[])));
            let tracks = self.pages(session, "/track/list", &[("sort", "title,asc")])?;
            let playable = distinct(items(&tracks, &books).into_iter().filter(|song| !song.is_missing));
            let (episodes, songs): (Vec<Song>, Vec<Song>) = playable.into_iter().partition(|song| song.is_audiobook_audio());
            Ok(LibraryContent {
                recently_added: Some(newest(songs.clone(), 50)),
                songs,
                audiobook_episodes: Some(episodes),
                playlists: playlists.join().ok().flatten(),
                play_history: history.join().ok().flatten().map(|page| page.entries.iter().filter_map(|track| text(&track["guid"])).collect()),
                has_folders: config.join().ok().flatten().map(|config| config["capabilities"]["folderView"].as_bool() == Some(true)),
            })
        })
    }

    pub fn search_songs(&self, session: &ServerSession, term: &str) -> Result<Vec<Song>> {
        let books = self.libraries(session)?.books;
        let found = self.page(session, "/search/track", &[("q", term)], 1, 50)?;
        Ok(distinct(items(&found.entries, &books).into_iter().filter(|song| is_song(song) && !song.is_missing)))
    }

    pub fn favorite_songs(&self, session: &ServerSession) -> Result<Vec<Song>> {
        let books = self.libraries(session)?.books;
        let tracks = self.pages(session, "/favorite-track/list", &[])?;
        Ok(distinct(items(&tracks, &books).into_iter().filter(|song| is_song(song) && !song.is_missing)))
    }

    pub fn set_favorites(&self, session: &ServerSession, ids: &[String], favorite: bool) -> (Vec<String>, Option<ServerError>) {
        let path = if favorite { "/favorite-track/create" } else { "/favorite-track/delete" };
        for_each_song(ids, |id| self.post(session, path, json!({ "trackGUID": id })).map(drop))
    }

    /// A folder goes by its path.
    pub fn folder_roots(&self, session: &ServerSession) -> Result<Vec<Song>> {
        let music = self.libraries(session)?.music;
        Ok(music.into_iter().map(|(name, folder)| Arc::new(AudioItem { id: folder, name, is_folder: Some(true), ..Default::default() })).collect())
    }

    pub fn folder_children(&self, session: &ServerSession, parent_id: &str) -> Result<Vec<Song>> {
        let data = self.get(session, "/folder-view/list", &[("parentPath", parent_id), ("sort", "title,asc")])?;
        let there = |entry: &&Value| entry["isAdminDeleted"].as_bool() != Some(true);
        let entries = |name: &str| data["folder"][name].as_array().into_iter().flatten().filter(there);
        let folders = entries("folders").filter_map(|folder| {
            Some(AudioItem { id: text(&folder["path"])?, name: text(&folder["name"])?, is_folder: Some(true), ..Default::default() })
        });
        let songs = entries("tracks").filter_map(|track| item(track, &[])).filter(|song| !song.is_missing);
        Ok(folders.chain(songs).map(Arc::new).collect())
    }

    // ---- Playlists ----

    fn playlists(&self, session: &ServerSession) -> Result<Vec<MusicPlaylist>> {
        let mut playlists: Vec<MusicPlaylist> = self.pages(session, "/playlist/list", &[])?.iter().filter_map(playlist).collect();
        sort_by_title(&mut playlists, |_| (), |playlist| playlist.name.clone());
        Ok(playlists)
    }

    pub fn playlist_entries(&self, session: &ServerSession, id: &str) -> Result<Vec<AudioItem>> {
        Ok(items(&self.pages(session, "/track/playlist-detail/list", &[("playlistGUID", id)])?, &[]))
    }

    fn change_songs(&self, session: &ServerSession, path: &str, id: &str, songs: &[String]) -> Result<()> {
        for batch in songs.chunks(BATCH) {
            self.post(session, path, json!({ "guid": id, "trackGUIDs": batch }))?;
        }
        Ok(())
    }

    pub fn create_filled_playlist(&self, session: &ServerSession, name: &str, songs: &[String]) -> Result<(MusicPlaylist, bool)> {
        let name = name.trim();
        if name.is_empty() {
            return other("请输入歌单名称");
        }
        let created = self.post(session, "/playlist/create", json!({ "name": name }))?;
        let Some(id) = text(&created["guid"]) else { return other("服务器没有返回新歌单编号") };
        let (added, _) = difference(&[], songs);
        let filled = self.change_songs(session, "/playlist/add-track", &id, &added);
        match filled {
            Err(error) if self.delete_playlist(session, &id).is_ok() => match error {
                ServerError::Unauthorized => Err(error),
                _ => other("歌曲没有加进去，歌单没有创建，请重试"),
            },
            filled => {
                let song_count = filled.is_ok().then_some(added.len());
                Ok((MusicPlaylist { id, name: name.into(), song_count, image_tag: text(&created["coverId"]) }, filled.is_ok()))
            }
        }
    }

    /// An edit sets the cover too, so it's told the one there is.
    pub fn rename_playlist(&self, session: &ServerSession, id: &str, name: &str) -> Result<()> {
        let name = name.trim();
        if name.is_empty() {
            return other("请输入歌单名称");
        }
        let detail = self.get(session, "/playlist/detail", &[("guid", id)])?;
        self.post(session, "/playlist/edit", json!({ "guid": id, "name": name, "coverId": detail["coverId"] })).map(drop)
    }

    pub fn delete_playlist(&self, session: &ServerSession, id: &str) -> Result<()> {
        self.post(session, "/playlist/delete", json!({ "guid": id })).map(drop)
    }

    /// Adds before it takes out: broken off in between, no song has been lost.
    pub fn replace_playlist_songs(&self, session: &ServerSession, id: &str, expected: &[String], replacement: &[String]) -> Result<()> {
        let current: Vec<String> = self.playlist_entries(session, id)?.into_iter().map(|song| song.id).collect();
        if current != expected {
            return other("歌单已在其他设备修改，请重新打开后再编辑");
        }
        let (added, removed) = difference(&current, replacement);
        self.change_songs(session, "/playlist/add-track", id, &added)?;
        self.change_songs(session, "/playlist/remove-track", id, &removed)
    }

    // ---- Covers and lyrics ----

    fn cover_url(&self, session: &ServerSession, id: &str, size: u32) -> Option<String> {
        endpoint(&session.server_url, "/static/cover", &[("coverId", id), ("size", &size.to_string())]).ok().map(Into::into)
    }

    pub fn image_url(&self, session: &ServerSession, item: &AudioItem, size: u32) -> Option<String> {
        self.cover_url(session, item.image_tags.as_ref()?.get("Primary")?, size)
    }

    pub fn playlist_image_url(&self, session: &ServerSession, playlist: &MusicPlaylist, size: u32) -> Option<String> {
        self.cover_url(session, playlist.image_tag.as_deref()?, size)
    }

    pub fn lyrics(&self, session: &ServerSession, song: &AudioItem) -> Result<Vec<LyricLine>> {
        Ok(chosen_lyrics(&self.get(session, "/lyric/list", &[("trackGUID", &song.id)])?))
    }

    // ---- Playback ----

    pub fn original_file_url(&self, session: &ServerSession, song: &AudioItem) -> Option<String> {
        endpoint(&session.server_url, "/track/stream", &[("guid", &song.id)]).ok().map(Into::into)
    }

    /// The file as it is and its transcode, whichever suits first. A limit on the bitrate is Opus' to
    /// keep; without one FLAC loses nothing. A track of a whole disc's file has only the transcode.
    pub fn stream_candidates(&self, session: &ServerSession, item: &AudioItem, max_bitrate: Option<u32>) -> Vec<StreamUrl> {
        let wanted = match max_bitrate.filter(|_| !item.is_cue) {
            Some(bitrate) => Transcode { codec: "opus", bitrate },
            None => Transcode { codec: "flac", bitrate: 320_000 },
        };
        let stream = |url: String, transcode| StreamUrl { url, transcode, is_local: false, credential: self.credential(session) };
        let playlist = endpoint(&session.server_url, &format!("/track/hls/{}/preset.m3u8", item.id), &[]).ok();
        let converted = playlist.map(|url| stream(url.into(), Some(wanted)));
        let original = self.original_file_url(session, item).filter(|_| !item.is_cue).map(|url| stream(url, None));
        let ordered = if over_limit(item, max_bitrate).is_some() || needs_transcode(item) { [converted, original] } else { [original, converted] };
        ordered.into_iter().flatten().collect()
    }

    fn held(&self) -> MutexGuard<'_, HashMap<String, usize>> {
        self.transcodes.0.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    /// Asks for the song converted, and waits until there is something of it to play.
    pub fn start_transcode(&self, session: &ServerSession, id: &str, wanted: &Transcode) -> Result<TranscodeLease> {
        *self.held().entry(id.to_string()).or_insert(0) += 1;
        let lease = self.keep_transcode(session.clone(), id.to_string());
        let output = json!({ "codec": wanted.codec, "bitrate": wanted.bitrate / 1000, "channel": 2 });
        let give_up = Instant::now() + Duration::from_secs(20);
        loop {
            let answer = self.post(session, "/track/transcode", json!({ "guid": id, "output": output }))?;
            let failure = number(&answer["errno"]).filter(|code| *code != 0);
            match answer["status"].as_str() {
                Some("ready" | "success") => return Ok(lease),
                Some("failed") | None => return Err(ServerError::Other(format!("飞牛音乐转码失败（{}）", failure.unwrap_or(0)))),
                Some(_) if failure.is_some() || Instant::now() > give_up => return other("飞牛音乐没有及时转码"),
                Some(_) => std::thread::sleep(Duration::from_secs(1)),
            }
        }
    }

    fn keep_transcode(&self, session: ServerSession, id: String) -> TranscodeLease {
        let client = self.clone();
        let (open, closed) = mpsc::channel::<()>();
        std::thread::spawn(move || {
            while closed.recv_timeout(HEARTBEAT) == Err(RecvTimeoutError::Timeout) {
                let beat = json!({ "guid": id, "timestamp": chrono::Utc::now().timestamp() });
                if let Err(error) = client.post(&session, "/track/transcode/heartbeat", beat) {
                    log::debug!("a transcode's heartbeat failed: {error}");
                }
            }
            client.release_transcode(&session, &id);
        });
        TranscodeLease { _open: open }
    }

    /// One lease less. The server is told with the last, while no other can be taken: the song may be
    /// about to start again, and that transcode must come after this one's end.
    fn release_transcode(&self, session: &ServerSession, id: &str) {
        let mut held = self.held();
        let left = held.get(id).map_or(0, |count| count.saturating_sub(1));
        if left > 0 {
            held.insert(id.to_string(), left);
            return;
        }
        let quit = self.posting(session, "/track/transcode/quit", json!({ "guid": id }));
        if let Err(error) = quit.and_then(|request| read(request.timeout(Duration::from_secs(5)))) {
            log::debug!("ending a transcode failed: {error}");
        }
        held.remove(id);
        self.transcodes.1.notify_all();
    }

    pub fn finish_transcodes(&self, limit: Duration) {
        drop(self.transcodes.1.wait_timeout_while(self.held(), limit, |held| !held.is_empty()));
    }

    pub fn report_heard(&self, session: &ServerSession, song_id: &str) -> Result<()> {
        let event = json!({ "eventType": "track_play", "occurredAt": chrono::Utc::now().timestamp_millis(), "payload": { "trackGUID": song_id } });
        self.post(session, "/event/report", json!({ "events": [event] })).map(drop)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::data::http::tests::{file, serve};

    /// tests/fixtures/fnos-protocol.json, which every app's tests hold as it is.
    const SHARED: &str = r#"{"addresses":[["192.168.1.5","http://192.168.1.5:5666/"],["192.168.1.5:8000","http://192.168.1.5:8000/"],["10.0.0.2:5667","https://10.0.0.2:5667/"],["nas.local","http://nas.local:5666/"],["localhost:5666","http://localhost:5666/"],["172.32.0.1","https://172.32.0.1/"],["nas.example.com","https://nas.example.com/"],["nas.example.com:5666","http://nas.example.com:5666/"],[" http://nas.example.com:8080/music/ ","http://nas.example.com:8080/"],["https://nas.example.com:5667/music/login","https://nas.example.com:5667/"],["https://example.com/nas/music","https://example.com/nas/"],["https://example.com/nas","https://example.com/nas/"]],"badAddresses":["","http://","http://user:pw@nas.local/","https://nas.example.com/?a=1"],"password":["中文 Pass+1","29293f9d6671c9cd755d1b2d41623dd853786f0c5f727188eecbb2453c206d23"],"signatures":[{"method":"GET","path":"/music/api/v1/track/list","query":{"size":"200","page":"1","sort":"title,asc"},"body":"","nonce":"123456","timestamp":"1767225600000","sign":"20b4951e3c403285b7c2e8d4bf41029b"},{"method":"GET","path":"/music/api/v1/search/track","query":{"q":"周杰伦 C++ & 100%","page":"1","size":"50"},"body":"","nonce":"654321","timestamp":"1767225600123","sign":"09b6ef21eb9171e59416679dc3287e45"},{"method":"GET","path":"/music/api/v1/user/me","query":{},"body":"","nonce":"100000","timestamp":"1767225600456","sign":"47efff9ef4a2feceb0b8beba77fd43b9"},{"method":"POST","path":"/music/api/v1/favorite-track/create","query":{},"body":"{\"trackGUID\":\"0cc175b9c0f1b6a831c399e269772661\"}","nonce":"999999","timestamp":"1767225600789","sign":"4f2e13360132f405121edecfdf7798e0"},{"method":"POST","path":"/music/api/v1/user/logout","query":{},"body":"","nonce":"222222","timestamp":"1767225600999","sign":"9c2f88dc2e3f2190e19b3b3a07082d56"}]}"#;

    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase")]
    struct Shared {
        addresses: Vec<(String, String)>,
        bad_addresses: Vec<String>,
        password: (String, String),
        signatures: Vec<Signed>,
    }

    #[derive(Deserialize)]
    struct Signed {
        method: String,
        path: String,
        query: BTreeMap<String, String>,
        body: String,
        nonce: String,
        timestamp: String,
        sign: String,
    }

    fn shared() -> Shared {
        serde_json::from_str(SHARED).unwrap()
    }

    fn client() -> FnosClient {
        FnosClient::new("0F8FAD5B-D9CB-469F-A165-70867728950E")
    }

    fn session(server: &str) -> ServerSession {
        ServerSession { kind: SourceKind::Fnos, server_url: server.into(), user_id: "u".into(), username: "me".into(), access_token: "t+k/=".into() }
    }

    fn reply(data: Value) -> String {
        file(&json!({ "code": 0, "msg": "", "data": data }).to_string())
    }

    /// A parameter of a request the server got.
    fn asked(request: &str, name: &str) -> String {
        let url = Url::parse(&format!("http://x{}", request.split(' ').nth(1).unwrap())).unwrap();
        url.query_pairs().find(|(key, _)| key == name).map(|(_, value)| value.into_owned()).unwrap_or_default()
    }

    #[test]
    fn addresses_are_completed_as_agreed() {
        for (typed, wanted) in shared().addresses {
            assert_eq!(normalized_address(&typed).map(String::from), Ok(wanted), "{typed}");
        }
        for typed in shared().bad_addresses.iter().map(String::as_str).chain(["ftp://nas.local", "https://nas.local/#x", "me@nas.local"]) {
            assert_eq!(normalized_address(typed), Err(ServerError::InvalidUrl), "{typed}");
        }
        // A default port that was typed is one that is meant.
        assert_eq!(normalized_address("192.168.1.5:80").map(String::from), Ok("http://192.168.1.5/".into()));
    }

    #[test]
    fn passwords_and_requests_are_signed_as_agreed() {
        let shared = shared();
        assert_eq!(sha256_hex(&shared.password.0), shared.password.1);
        for case in &shared.signatures {
            // In another order than the one they're signed in.
            let query: Vec<(&str, &str)> = case.query.iter().rev().map(|(name, value)| (name.as_str(), value.as_str())).collect();
            let method = Method::from_bytes(case.method.as_bytes()).unwrap();
            assert_eq!(signature(&method, &case.path, &query, &case.body, &case.nonce, &case.timestamp), case.sign, "{}", case.path);
        }
    }

    #[test]
    fn the_device_id_is_32_hex_digits() {
        assert_eq!(&*client().device_id, "0f8fad5bd9cb469fa16570867728950e");
        assert_eq!(FnosClient::new("something else").device_id.len(), 32);
    }

    fn track() -> Value {
        json!({
            "guid": "t1", "title": "出发", "coverId": null, "year": 2019, "discNo": 1, "trackNo": 3, "duration": 201_500,
            "isCue": false, "createdAt": 1_767_225_600, "accessStatus": 0, "isFavorite": true,
            "album": { "guid": "a1", "name": "晨光", "coverId": "album_a1" },
            "artists": [{ "guid": "r1", "name": "林一" }, { "guid": "r2", "name": "许念" }],
            "audioSpec": { "format": "flac", "codec": "flac", "bitrate": 911_000, "path": "/vol1/Music/林一/出发.flac" },
        })
    }

    #[test]
    fn a_track_becomes_a_song() {
        let song = item(&track(), &["/vol1/Books".into()]).unwrap();
        assert_eq!((song.id.as_str(), song.name.as_str(), song.subtitle().as_str()), ("t1", "出发", "林一, 许念 - 晨光"));
        assert_eq!((song.album_group_id().as_str(), song.duration_ms(), song.production_year), ("a1", 201_500, Some(2019)));
        assert_eq!((song.parent_index_number, song.index_number), (Some(1), Some(3)));
        assert_eq!(song.quality_tag().as_deref(), Some("flac 911k"));
        assert!(is_song(&song) && song.is_favorite() && !song.is_cue && !song.is_missing);
        // Seconds and milliseconds are told apart; the cover is the album's for want of its own.
        assert_eq!(song.date_created_millis(), 1_767_225_600_000);
        let url = client().image_url(&session("http://nas.local:5666/"), &song, 192).unwrap();
        assert_eq!(url, "http://nas.local:5666/music/api/v1/static/cover?coverId=album_a1&size=192");

        let mut other = track();
        other["createdAt"] = json!(1_767_225_600_123i64);
        other["coverId"] = json!("track_t1");
        other["isCue"] = json!(true);
        other["accessStatus"] = json!(3);
        other["audioSpec"] = json!({ "format": "cue", "codec": "ape", "path": "/vol1/Books/长篇/1.ape" });
        let song = item(&other, &["/vol1/Books".into()]).unwrap();
        assert_eq!((song.date_created_millis(), song.audio_format().as_deref()), (1_767_225_600_123, Some("ape")));
        assert_eq!(song.image_tags.as_ref().unwrap()["Primary"], "track_t1");
        assert!(song.is_audiobook_audio() && song.is_cue && song.is_missing);
        // What the app keeps on disk still says so.
        let kept: AudioItem = serde_json::from_str(&serde_json::to_string(&song).unwrap()).unwrap();
        assert_eq!(kept, song);

        // A folder's listing has little about each track, and only what is inside a folder belongs to it.
        let song = item(&json!({ "guid": "t2", "title": "x", "audioSpec": { "format": "mp3", "path": "/vol1/Books2/x.mp3" } }), &["/vol1/Books".into()]).unwrap();
        assert!(is_song(&song) && !song.is_missing && song.codec().as_deref() == Some("mp3"));
        assert_eq!(item(&json!({ "title": "x" }), &[]), None);
    }

    #[test]
    fn pages_are_counted_in_what_the_server_gives() {
        let (server, log) = serve(|request| {
            let number = |name: &str| asked(request, name).parse::<usize>().unwrap();
            let size = number("size").min(10);
            let entries: Vec<usize> = (0..25).skip((number("page") - 1) * size).take(size).collect();
            reply(json!({ "list": entries, "total": 25 }))
        });
        let entries = client().pages(&session(&server), "/track/list", &[("sort", "title,asc")]).unwrap();
        assert_eq!(entries, (0..25u64).map(Value::from).collect::<Vec<_>>());
        let log = log.lock().unwrap();
        assert_eq!(log.iter().map(|request| asked(request, "size")).collect::<Vec<_>>(), ["200", "10", "10"]);
        assert!(log.iter().all(|request| request.contains("authx: nonce=") && request.contains("cookie: music-token=t%2Bk%2F%3D\r\n")));
    }

    #[test]
    fn answers_are_judged_by_status_then_by_code() {
        let answer = |status: u16, body: &'static str| {
            let (server, _) = serve(move |_| format!("HTTP/1.1 {status} X\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}", body.len()));
            (client().get(&session(&server), "/user/me", &[]), client().authenticate(&server, "me", "pw"))
        };
        let expired = r#"{"code":120001,"msg":"UNAUTHORIZED","data":null}"#;
        for (status, body) in [(401, "{}"), (200, expired)] {
            let (called, signed_in) = answer(status, body);
            assert_eq!((called, signed_in), (Err(ServerError::Unauthorized), Err(ServerError::InvalidCredentials)));
        }
        assert_eq!(answer(502, "").0, Err(ServerError::Server(502)));
        assert_eq!(answer(200, r#"{"code":160001,"msg":"x"}"#).0, other("已经有同名的歌单了"));
        assert!(answer(200, "<!doctype html>").1.unwrap_err().to_string().contains("没有找到飞牛音乐"));
        assert_eq!(answer(200, r#"{"code":0,"data":{"guid":"u"}}"#).0, Ok(json!({ "guid": "u" })));
    }

    #[test]
    fn the_token_is_for_the_sessions_own_server() {
        let own = session("http://nas.local:5666/");
        let expected = Credential::new("http://nas.local:5666/elsewhere", "Cookie", "music-token=t%2Bk%2F%3D".into());
        assert_eq!(client().credential(&own), expected);
        assert_ne!(client().credential(&session("https://nas.local:5666/")), expected);
        assert!(client().is_on_local_network(&own) && !client().is_on_local_network(&session("https://nas.example.com/")));
    }

    #[test]
    fn stream_order_follows_quality_and_format() {
        let streams = |spec: Value, cue: bool, limit| {
            let mut track = track();
            (track["audioSpec"], track["isCue"]) = (spec, json!(cue));
            let song = item(&track, &[]).unwrap();
            let streams = client().stream_candidates(&session("http://nas.local:5666/"), &song, limit);
            streams.into_iter().map(|stream| stream.transcode.map_or("file".to_string(), |to| format!("{} {}", to.codec, to.bitrate / 1000))).collect::<Vec<_>>()
        };
        let flac = json!({ "format": "flac", "codec": "flac", "bitrate": 911_000 });
        assert_eq!(streams(flac.clone(), false, None), ["file", "flac 320"]);
        assert_eq!(streams(flac.clone(), false, Some(192_000)), ["opus 192", "file"]);
        assert_eq!(streams(json!({ "format": "mp3", "codec": "mp3", "bitrate": 128_000 }), false, Some(192_000)), ["file", "opus 192"]);
        assert_eq!(streams(json!({ "format": "ape", "codec": "ape" }), false, None), ["flac 320", "file"]);
        // The file is the whole disc.
        assert_eq!(streams(json!({ "format": "cue", "codec": "flac", "bitrate": 911_000 }), true, Some(192_000)), ["flac 320"]);
    }

    #[test]
    fn a_playlist_changes_by_what_differs() {
        let ids = |ids: &str| ids.chars().map(String::from).collect::<Vec<_>>();
        assert_eq!(difference(&ids("abc"), &ids("cadda")), (ids("d"), ids("b")));
        assert_eq!(difference(&ids("abc"), &ids("cba")), (ids(""), ids("")));
        assert_eq!(difference(&[], &ids("aba")), (ids("ab"), ids("")));
    }

    #[test]
    fn preferred_lyrics_come_by_their_offset() {
        let lyrics = |preferred: Value| {
            chosen_lyrics(&json!({ "preferred": preferred, "list": [
                { "guid": "blank", "content": " \n", "isLRC": true, "offset": 0 },
                { "guid": "other", "content": "别的歌词", "isLRC": false, "offset": 0 },
                { "guid": "own", "content": "[00:00.20]一\n[00:05.00]二", "isLRC": true, "offset": 500 },
            ] }))
        };
        assert_eq!(lyrics(json!("own")).iter().map(|line| line.time_ms).collect::<Vec<_>>(), [Some(0), Some(4_500)]);
        for preferred in [Value::Null, json!("gone"), json!("blank")] {
            assert_eq!(lyrics(preferred), [LyricLine { time_ms: None, text: "别的歌词".into() }]);
        }
        assert!(chosen_lyrics(&json!({ "list": [], "preferred": "" })).is_empty() && chosen_lyrics(&Value::Null).is_empty());
    }

    #[test]
    fn a_transcode_goes_on_until_its_last_lease_is_dropped() {
        let (server, log) = serve(|_| reply(json!({ "status": "ready" })));
        let (client, session) = (client(), session(&server));
        let wanted = Transcode { codec: "flac", bitrate: 320_000 };
        let first = client.start_transcode(&session, "t1", &wanted).unwrap();
        let second = client.start_transcode(&session, "t1", &wanted).unwrap();
        let quits = || log.lock().unwrap().iter().filter(|request| request.contains("/track/transcode/quit")).count();
        // The same song again before the first is given up, as with repeat on.
        drop(first);
        std::thread::sleep(Duration::from_millis(300));
        assert_eq!(quits(), 0);
        drop(second);
        client.finish_transcodes(Duration::from_secs(5));
        assert_eq!(quits(), 1);
        let log = log.lock().unwrap();
        assert!(log[0].contains(r#""codec":"flac""#) && log[0].contains(r#""bitrate":320"#) && log[0].contains(r#""channel":2"#), "{}", log[0]);
    }

    #[test]
    fn a_transcode_the_server_turns_down_is_an_error() {
        let (server, _) = serve(|_| reply(json!({ "status": "failed", "errno": 8192 })));
        let refused = client().start_transcode(&session(&server), "t1", &Transcode { codec: "aac", bitrate: 1 });
        assert!(refused.err().unwrap().to_string().contains("8192"));
    }
}
