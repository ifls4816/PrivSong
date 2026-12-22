//! Emby's REST API, ported from the iOS and Android clients: the same endpoints, query parameters
//! and fallbacks, so the server sees the same requests from every app. Every call blocks.

use super::http;
use super::models::*;
use reqwest::Method;
use reqwest::blocking::RequestBuilder;
use serde::de::DeserializeOwned;
use serde_json::{Value, json};
use std::collections::HashSet;
use std::sync::{Arc, Mutex, mpsc};
use std::time::Duration;
use url::Url;

const ITEM_FIELDS: &str = "Album,AlbumId,AlbumArtist,AlbumPrimaryImageTag,Artists,Bitrate,Container,DateCreated,\
ImageTags,IndexNumber,MediaType,ParentId,ParentIndexNumber,PrimaryImageItemId,ProductionYear,RunTimeTicks,SortName,UserData";

#[derive(Clone, Debug, PartialEq)]
pub enum EmbyError {
    InvalidUrl,
    /// Sign-in was turned down: wrong name or password.
    InvalidCredentials,
    /// The server turned the session's token down: only signing in again helps.
    Unauthorized,
    Server(u16),
    NoPlayableLibrary(Vec<String>),
    Network(String),
    Other(String),
}

impl std::fmt::Display for EmbyError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::InvalidUrl => f.write_str("服务器地址无效"),
            Self::InvalidCredentials => f.write_str("用户名或密码错误"),
            Self::Unauthorized => f.write_str("Emby 登录已过期"),
            Self::Server(status) => write!(f, "服务器返回错误 {status}"),
            Self::NoPlayableLibrary(names) if names.is_empty() => f.write_str("没有找到音乐或有声书资料库"),
            Self::NoPlayableLibrary(names) => write!(f, "没有找到音乐或有声书资料库（{}）", names.join(", ")),
            Self::Network(message) | Self::Other(message) => f.write_str(message),
        }
    }
}

type Result<T> = std::result::Result<T, EmbyError>;

fn other<T>(message: &str) -> Result<T> {
    Err(EmbyError::Other(message.into()))
}

/// What the first screens need, fetched together after sign-in and on every refresh. None is a part
/// that couldn't be fetched, which is not the same as there being nothing.
#[derive(Clone)]
pub struct LibraryContent {
    pub songs: Vec<Song>,
    pub audiobook_episodes: Option<Vec<Song>>,
    pub playlists: Option<Vec<MusicPlaylist>>,
    pub recently_added: Option<Vec<Song>>,
}

fn fetched<T>(part: &str, answer: Result<T>) -> Option<T> {
    answer.inspect_err(|error| log::warn!("refreshing the {part} failed: {error}")).ok()
}

/// A stream to try for a song.
#[derive(Clone, Debug, PartialEq)]
pub struct StreamUrl {
    pub url: String,
    /// Emby's AAC HLS transcode, rather than the original file.
    pub is_transcode: bool,
    /// At the server's address on this network rather than the one signed in with.
    pub is_local: bool,
}

#[derive(Clone)]
pub struct EmbyClient {
    pub device_id: Arc<str>,
}

type Query<'a> = &'a [(&'a str, &'a str)];

/// Defaults to HTTPS like the other apps; http:// must be typed out.
pub fn normalized_server_url(raw: &str) -> Result<Url> {
    let raw = raw.trim();
    let text = if raw.contains("://") { raw.to_string() } else { format!("https://{raw}") };
    let mut url = Url::parse(&text).map_err(|_| EmbyError::InvalidUrl)?;
    let usable = matches!(url.scheme(), "http" | "https")
        && url.host_str().is_some_and(|host| !host.is_empty())
        && url.username().is_empty()
        && url.query().is_none()
        && url.fragment().is_none();
    if !usable {
        return Err(EmbyError::InvalidUrl);
    }
    if !url.path().ends_with('/') {
        url.set_path(&format!("{}/", url.path()));
    }
    Ok(url)
}

fn endpoint(server: &str, path: &str, query: Query) -> Result<Url> {
    let mut url = Url::parse(server).map_err(|_| EmbyError::InvalidUrl)?;
    url.path_segments_mut().map_err(|_| EmbyError::InvalidUrl)?.pop_if_empty().extend(path.split('/'));
    if !query.is_empty() {
        url.query_pairs_mut().extend_pairs(query);
    }
    Ok(url)
}

fn new_id() -> String {
    uuid::Uuid::new_v4().simple().to_string()
}

pub fn new_play_session_id() -> String {
    new_id()
}

fn distinct(songs: impl IntoIterator<Item = EmbyAudioItem>) -> Vec<Song> {
    let mut seen = HashSet::new();
    songs.into_iter().filter(|song| seen.insert(song.id.clone())).map(Arc::new).collect()
}

fn is_song(item: &EmbyAudioItem) -> bool {
    item.is_audio() && !item.is_audiobook_audio()
}

fn newest(mut songs: Vec<Song>, limit: usize) -> Vec<Song> {
    songs.sort_by_cached_key(|song| std::cmp::Reverse(song.date_created_millis()));
    songs.truncate(limit);
    songs
}

struct Page<'a> {
    parent_id: Option<&'a str>,
    filter: (&'a str, &'a str),
    sort_by: &'a str,
    descending: bool,
    extra: Query<'a>,
}

impl<'a> Page<'a> {
    fn of(parent_id: Option<&'a str>, filter: (&'a str, &'a str)) -> Self {
        Self { parent_id, filter, sort_by: "SortName", descending: false, extra: &[] }
    }
}

const BY_TYPE: (&str, &str) = ("IncludeItemTypes", "Audio");
const BY_MEDIA: (&str, &str) = ("MediaTypes", "Audio");

impl EmbyClient {
    pub fn authorization_header(&self, token: Option<&str>) -> String {
        let device = std::env::var("COMPUTERNAME").ok().filter(|name| name.is_ascii() && !name.contains('"'));
        let mut header = format!(
            "MediaBrowser Client=\"PrivSong\", Device=\"{}\", DeviceId=\"{}\", Version=\"{}\"",
            device.as_deref().unwrap_or("Windows PC"),
            self.device_id,
            crate::VERSION,
        );
        if let Some(token) = token {
            header.push_str(&format!(", Token=\"{token}\""));
        }
        header
    }

    fn request(&self, session: &EmbySession, method: Method, path: &str, query: Query) -> Result<RequestBuilder> {
        self.request_at(&session.server_url, Some(&session.access_token), method, path, query)
    }

    fn request_at(&self, server: &str, token: Option<&str>, method: Method, path: &str, query: Query) -> Result<RequestBuilder> {
        Ok(http::client()
            .request(method, endpoint(server, path, query)?)
            .header("X-Emby-Authorization", self.authorization_header(token))
            .header("Accept", "application/json"))
    }

    fn text(request: RequestBuilder) -> Result<String> {
        let network = |error| EmbyError::Network(http::describe(error));
        let response = request.send().map_err(network)?;
        match response.status() {
            status if status.is_success() => response.text().map_err(network),
            status if status.as_u16() == 401 => Err(EmbyError::Unauthorized),
            status => Err(EmbyError::Server(status.as_u16())),
        }
    }

    fn read<T: DeserializeOwned>(request: RequestBuilder) -> Result<T> {
        serde_json::from_str(&Self::text(request)?).map_err(|error| EmbyError::Other(format!("无法解析服务器响应：{error}")))
    }

    // ---- Auth ----

    pub fn authenticate(&self, server: &str, username: &str, password: &str) -> Result<EmbySession> {
        let base = normalized_server_url(server)?;
        let request = self
            .request_at(base.as_str(), None, Method::POST, "Users/AuthenticateByName", &[])?
            .json(&json!({ "Username": username, "Pw": password }));
        let answer: EmbyAuthResponse = Self::read(request).map_err(|error| match error {
            // Here a 401 turns down the name and password, not a session.
            EmbyError::Unauthorized => EmbyError::InvalidCredentials,
            error => error,
        })?;
        let name = if answer.user.name.is_empty() { username.to_string() } else { answer.user.name };
        Ok(EmbySession { server_url: base.into(), user_id: answer.user.id, username: name, access_token: answer.access_token })
    }

    /// Whether the server still takes the token. None when it couldn't be reached or answered
    /// something else, which says nothing about the token.
    pub fn is_session_authorized(&self, session: &EmbySession) -> Option<bool> {
        let request = self.request(session, Method::GET, &format!("Users/{}", session.user_id), &[]).ok()?;
        match Self::text(request.timeout(Duration::from_secs(10))) {
            Ok(_) => Some(true),
            Err(EmbyError::Unauthorized | EmbyError::Server(403)) => Some(false),
            Err(_) => None,
        }
    }

    // ---- Library ----

    pub fn views(&self, session: &EmbySession) -> Result<Vec<EmbyLibraryView>> {
        let path = format!("Users/{}/Views", session.user_id);
        let answer: EmbyViewsResponse =
            Self::read(self.request(session, Method::GET, &path, &[("IncludeExternalContent", "false")])?)?;
        Ok(answer.items)
    }

    pub fn library_content(&self, session: &EmbySession) -> Result<LibraryContent> {
        let views = self.views(session)?;
        let music: Vec<_> = views.iter().filter(|view| view.is_music_library()).collect();
        let books: Vec<_> = views.iter().filter(|view| view.is_audiobook_library()).collect();
        if music.is_empty() && books.is_empty() {
            // No library says music: look for audio anywhere the user can see, like the other apps.
            let mut found = self.all_songs(session, &Page::of(None, BY_TYPE))?;
            if found.is_empty() {
                found = self.all_songs(session, &Page::of(None, BY_MEDIA))?;
            }
            let songs = distinct(found.into_iter().filter(is_song));
            if songs.is_empty() {
                let names = views.iter().map(|view| {
                    format!("{}({})", view.name, view.collection_type.as_deref().unwrap_or("unknown"))
                });
                return Err(EmbyError::NoPlayableLibrary(names.collect()));
            }
            return Ok(LibraryContent {
                recently_added: Some(newest(songs.clone(), 50)),
                songs,
                audiobook_episodes: Some(Vec::new()),
                playlists: fetched("playlists", self.playlists(session)),
            });
        }
        std::thread::scope(|scope| {
            let playlists = scope.spawn(|| fetched("playlists", self.playlists(session)));
            let books = scope.spawn(|| fetched("audiobooks", self.audio_in(session, &books, "Audio,AudioBook")));
            let recent = scope.spawn(|| fetched("recently added songs", self.recent_songs(session, &music, 50)));
            let mut songs = self.audio_in(session, &music, "Audio")?;
            songs.retain(|song| !song.is_audiobook_audio());
            Ok(LibraryContent {
                songs,
                audiobook_episodes: books.join().ok().flatten(),
                playlists: playlists.join().ok().flatten(),
                recently_added: recent.join().ok().flatten(),
            })
        })
    }

    /// Audio in each library, by type filter first, then by media type.
    fn audio_in(&self, session: &EmbySession, views: &[&EmbyLibraryView], types: &str) -> Result<Vec<Song>> {
        let mut songs = Vec::new();
        for view in views {
            let mut found = self.all_songs(session, &Page::of(Some(&view.id), ("IncludeItemTypes", types)))?;
            if found.is_empty() {
                found = self.all_songs(session, &Page::of(Some(&view.id), BY_MEDIA))?;
            }
            songs.extend(found);
        }
        Ok(distinct(songs))
    }

    pub fn audiobook_episodes(&self, session: &EmbySession, ids: &[String]) -> Result<Vec<Song>> {
        let mut episodes = Vec::new();
        for chunk in ids.chunks(80) {
            let (list, limit) = (chunk.join(","), chunk.len().to_string());
            let query = [("Ids", list.as_str()), ("Fields", "UserData,RunTimeTicks"), ("Limit", limit.as_str())];
            episodes.extend(self.items(session, &query)?.items);
        }
        Ok(episodes.into_iter().map(Arc::new).collect())
    }

    fn items(&self, session: &EmbySession, query: Query) -> Result<EmbyItemsResponse> {
        Self::read(self.request(session, Method::GET, &format!("Users/{}/Items", session.user_id), query)?)
    }

    /// Every page of a listing; once the total is known the rest is fetched four pages at a time.
    fn all_songs(&self, session: &EmbySession, page: &Page) -> Result<Vec<EmbyAudioItem>> {
        const SIZE: usize = 200;
        let first = self.song_page(session, page, 0, SIZE)?;
        let mut songs = first.items;
        if songs.len() < SIZE {
            return Ok(songs);
        }
        let Some(total) = first.total_record_count else {
            loop {
                let next = self.song_page(session, page, songs.len(), SIZE)?.items;
                let done = next.len() < SIZE;
                songs.extend(next);
                if done {
                    return Ok(songs);
                }
            }
        };
        let starts: Vec<usize> = (SIZE..total).step_by(SIZE).collect();
        let next = std::sync::atomic::AtomicUsize::new(0);
        let (sender, receiver) = mpsc::channel();
        let mut pages: Vec<(usize, Vec<EmbyAudioItem>)> = std::thread::scope(|scope| {
            for _ in 0..starts.len().min(4) {
                let (sender, starts, next) = (sender.clone(), &starts, &next);
                scope.spawn(move || {
                    while let Some(start) = starts.get(next.fetch_add(1, std::sync::atomic::Ordering::Relaxed)) {
                        let answer = self.song_page(session, page, *start, SIZE).map(|page| (*start, page.items));
                        let failed = answer.is_err();
                        if sender.send(answer).is_err() || failed {
                            return;
                        }
                    }
                });
            }
            drop(sender);
            receiver.iter().collect::<Result<_>>()
        })?;
        pages.sort_by_key(|(start, _)| *start);
        songs.extend(pages.into_iter().flat_map(|(_, items)| items));
        Ok(songs)
    }

    fn song_page(&self, session: &EmbySession, page: &Page, start: usize, limit: usize) -> Result<EmbyItemsResponse> {
        let (start, limit) = (start.to_string(), limit.to_string());
        let mut query = vec![
            page.filter,
            ("Recursive", "true"),
            ("Fields", ITEM_FIELDS),
            ("SortBy", page.sort_by),
            ("SortOrder", if page.descending { "Descending" } else { "Ascending" }),
            ("StartIndex", &start),
            ("Limit", &limit),
        ];
        query.extend(page.parent_id.map(|id| ("ParentId", id)));
        query.extend(page.extra);
        self.items(session, &query)
    }

    fn recent_songs(&self, session: &EmbySession, views: &[&EmbyLibraryView], limit: usize) -> Result<Vec<Song>> {
        let mut songs = Vec::new();
        for view in views {
            let page = Page { sort_by: "DateCreated", descending: true, ..Page::of(Some(&view.id), BY_TYPE) };
            songs.extend(self.song_page(session, &page, 0, limit)?.items.into_iter().filter(is_song));
        }
        Ok(newest(distinct(songs), limit))
    }

    pub fn search_songs(&self, session: &EmbySession, term: &str) -> Result<Vec<Song>> {
        const LIMIT: usize = 50;
        let mut songs = Vec::new();
        for view in self.views(session)?.iter().filter(|view| view.is_music_library()) {
            let page = Page { extra: &[("SearchTerm", term)], ..Page::of(Some(&view.id), BY_TYPE) };
            songs.extend(self.song_page(session, &page, 0, LIMIT)?.items.into_iter().filter(is_song));
        }
        let mut songs = distinct(songs);
        songs.truncate(LIMIT);
        Ok(songs)
    }

    pub fn favorite_songs(&self, session: &EmbySession) -> Result<Vec<Song>> {
        let views = self.views(session)?;
        let mut parents: Vec<Option<&str>> =
            views.iter().filter(|view| view.is_music_library()).map(|view| Some(view.id.as_str())).collect();
        if parents.is_empty() {
            parents.push(None);
        }
        let mut songs = Vec::new();
        for parent in parents {
            let page = Page { extra: &[("Filters", "IsFavorite")], ..Page::of(parent, BY_TYPE) };
            songs.extend(paginate(200, |start, limit| self.song_page(session, &page, start, limit))?);
        }
        Ok(distinct(songs.into_iter().filter(is_song)))
    }

    fn set_favorite(&self, session: &EmbySession, id: &str, favorite: bool) -> Result<()> {
        let path = format!("Users/{}/FavoriteItems/{id}", session.user_id);
        let method = if favorite { Method::POST } else { Method::DELETE };
        Self::text(self.request(session, method, &path, &[])?.body("")).map(drop)
    }

    /// Flips each song's favorite, a few at a time. Says which were done, and what stopped the rest.
    pub fn set_favorites(&self, session: &EmbySession, ids: &[String], favorite: bool) -> (Vec<String>, Option<EmbyError>) {
        let next = std::sync::atomic::AtomicUsize::new(0);
        let (done, problem) = (Mutex::new(Vec::new()), Mutex::new(None));
        let lock = |problem: &Mutex<Option<EmbyError>>| problem.lock().unwrap_or_else(|poisoned| poisoned.into_inner()).clone();
        std::thread::scope(|scope| {
            for _ in 0..ids.len().min(4) {
                scope.spawn(|| {
                    while let Some(id) = ids.get(next.fetch_add(1, std::sync::atomic::Ordering::Relaxed)).filter(|_| lock(&problem).is_none()) {
                        match self.set_favorite(session, id, favorite) {
                            Ok(()) => done.lock().unwrap_or_else(|poisoned| poisoned.into_inner()).push(id.clone()),
                            Err(error) => *problem.lock().unwrap_or_else(|poisoned| poisoned.into_inner()) = Some(error),
                        }
                    }
                });
            }
        });
        (done.into_inner().unwrap_or_default(), problem.into_inner().unwrap_or_default())
    }

    // ---- Playlists ----

    pub fn playlists(&self, session: &EmbySession) -> Result<Vec<MusicPlaylist>> {
        let items = paginate(100, |start, limit| {
            self.items(
                session,
                &[
                    ("Recursive", "true"),
                    ("IncludeItemTypes", "Playlist"),
                    ("Fields", "ChildCount,DateCreated,ImageTags"),
                    ("SortBy", "SortName"),
                    ("SortOrder", "Ascending"),
                    ("StartIndex", &start.to_string()),
                    ("Limit", &limit.to_string()),
                ],
            )
        })?;
        let mut playlists: Vec<MusicPlaylist> = items
            .into_iter()
            .map(|item| MusicPlaylist {
                image_tag: item.image_tags.as_ref().and_then(|tags| tags.get("Primary")).cloned(),
                song_count: item.child_count.map(|count| count.max(0) as usize),
                id: item.id,
                name: item.name,
            })
            .collect();
        sort_by_title(&mut playlists, |_| (), |playlist| playlist.name.clone());
        Ok(playlists)
    }

    pub fn playlist_entries(&self, session: &EmbySession, id: &str) -> Result<Vec<EmbyAudioItem>> {
        let fields = format!("{ITEM_FIELDS},PlaylistItemId");
        paginate(200, |start, limit| {
            let (start, limit) = (start.to_string(), limit.to_string());
            let query: Query =
                &[("UserId", &session.user_id), ("Fields", &fields), ("StartIndex", &start), ("Limit", &limit)];
            let request = self.request(session, Method::GET, &format!("Playlists/{id}/Items"), query)?;
            Self::read(request.header("Cache-Control", "no-cache"))
        })
    }

    pub fn create_playlist(&self, session: &EmbySession, name: &str) -> Result<MusicPlaylist> {
        let name = name.trim();
        if name.is_empty() {
            return other("请输入歌单名称");
        }
        let query = [("UserId", session.user_id.as_str()), ("Name", name), ("MediaType", "Audio")];
        let answer: Value = Self::read(self.request(session, Method::POST, "Playlists", &query)?.body(""))?;
        let id = answer.get("Id").or(answer.get("PlaylistId")).and_then(|id| match id {
            Value::String(id) if !id.trim().is_empty() => Some(id.clone()),
            Value::Number(id) => Some(id.to_string()),
            _ => None,
        });
        match id {
            Some(id) => Ok(MusicPlaylist { id, name: name.into(), song_count: Some(0), image_tag: None }),
            None => other("服务器没有返回新歌单编号"),
        }
    }

    /// Creates a playlist that holds `songs`. When they can't be added it's taken back; should that fail
    /// too, it comes with false, as it's there on the server without them.
    pub fn create_filled_playlist(&self, session: &EmbySession, name: &str, songs: &[String]) -> Result<(MusicPlaylist, bool)> {
        let mut playlist = self.create_playlist(session, name)?;
        if songs.is_empty() {
            return Ok((playlist, true));
        }
        let filled = self.replace_playlist_songs(session, &playlist.id, &[], songs);
        playlist.song_count = filled.is_ok().then_some(songs.len());
        match filled {
            Err(error) if self.delete_playlist(session, &playlist.id).is_ok() => match error {
                EmbyError::Unauthorized => Err(error),
                _ => other("歌曲没有加进去，歌单没有创建，请重试"),
            },
            filled => Ok((playlist, filled.is_ok())),
        }
    }

    pub fn rename_playlist(&self, session: &EmbySession, id: &str, name: &str) -> Result<()> {
        let name = name.trim();
        if name.is_empty() {
            return other("请输入歌单名称");
        }
        let read = || -> Result<Value> {
            let path = format!("Users/{}/Items/{id}", session.user_id);
            Self::read(self.request(session, Method::GET, &path, &[])?.header("Cache-Control", "no-cache"))
        };
        let mut item = read()?;
        item["Name"] = json!(name);
        item["SortName"] = json!(name);
        Self::text(self.request(session, Method::POST, &format!("Items/{id}"), &[])?.json(&item))?;
        if read()?["Name"] != json!(name) {
            return other("服务器未保存歌单名称");
        }
        Ok(())
    }

    pub fn delete_playlist(&self, session: &EmbySession, id: &str) -> Result<()> {
        Self::text(self.request(session, Method::POST, "Items/Delete", &[("Ids", id)])?.body(""))?;
        if self.playlists(session)?.iter().any(|playlist| playlist.id == id) {
            return other("服务器未删除此歌单，请检查 Emby 权限");
        }
        Ok(())
    }

    /// Makes the playlist hold `replacement`, in order. Emby can't do that in one request, so when
    /// a step fails the songs it held before are put back.
    pub fn replace_playlist_songs(&self, session: &EmbySession, id: &str, expected: &[String], replacement: &[String]) -> Result<()> {
        let original = self.playlist_entries(session, id)?;
        let ids = |items: &[EmbyAudioItem]| items.iter().map(|item| item.id.clone()).collect::<Vec<_>>();
        let original_ids = ids(&original);
        if original_ids != expected {
            return other("歌单已在其他设备修改，请重新打开后再编辑");
        }
        if original_ids == replacement {
            return Ok(());
        }
        let append_only = replacement.starts_with(&original_ids);
        let to_remove = if append_only { Vec::new() } else { editable_entry_ids(&original)? };
        let to_add = if append_only { &replacement[original_ids.len()..] } else { replacement };
        let change = || -> Result<()> {
            self.mutate_playlist(session, id, &to_remove, true)?;
            self.mutate_playlist(session, id, to_add, false)?;
            if ids(&self.playlist_entries(session, id)?) != replacement {
                return other("服务器返回的曲目顺序不符");
            }
            Ok(())
        };
        if change().is_ok() {
            return Ok(());
        }
        let restore = || -> Result<()> {
            let current = self.playlist_entries(session, id)?;
            if ids(&current) != original_ids {
                self.mutate_playlist(session, id, &editable_entry_ids(&current)?, true)?;
                self.mutate_playlist(session, id, &original_ids, false)?;
            }
            Ok(())
        };
        let _ = restore();
        let restored = self.playlist_entries(session, id).is_ok_and(|items| ids(&items) == original_ids);
        other(if restored { "歌单保存失败，原曲目已恢复" } else { "歌单保存中断，请重新打开并核对服务器上的曲目" })
    }

    fn mutate_playlist(&self, session: &EmbySession, id: &str, ids: &[String], remove: bool) -> Result<()> {
        for chunk in ids.chunks(80) {
            let list = chunk.join(",");
            let query = [("UserId", session.user_id.as_str()), (if remove { "EntryIds" } else { "Ids" }, list.as_str())];
            let method = if remove { Method::DELETE } else { Method::POST };
            Self::text(self.request(session, method, &format!("Playlists/{id}/Items"), &query)?.body(""))?;
        }
        Ok(())
    }

    pub fn folder_children(&self, session: &EmbySession, parent_id: &str) -> Result<Vec<Song>> {
        let items = paginate(200, |start, limit| {
            self.items(
                session,
                &[
                    ("ParentId", parent_id),
                    ("Recursive", "false"),
                    ("SortBy", "IsFolder,SortName"),
                    ("StartIndex", &start.to_string()),
                    ("Limit", &limit.to_string()),
                    ("Fields", ITEM_FIELDS),
                ],
            )
        })?;
        Ok(items.into_iter().filter(|item| item.is_folder == Some(true) || is_song(item)).map(Arc::new).collect())
    }

    // ---- Playback ----

    /// The original file, for reading its tags (lyrics).
    pub fn original_file_url(&self, session: &EmbySession, item: &EmbyAudioItem) -> Option<String> {
        let query = [("Static", "true"), ("api_key", session.access_token.as_str())];
        endpoint(&session.server_url, &format!("Audio/{}/stream", item.id), &query).ok().map(Into::into)
    }

    /// The streams to try for `item`, best first: at the server's address on this network, then
    /// the one signed in with, and at each the transcode (when wanted), the original, its download.
    /// The token travels in the URL: Emby builds the HLS segment URLs from the playlist's query.
    pub fn stream_candidates(
        &self,
        session: &EmbySession,
        item: &EmbyAudioItem,
        max_bitrate: Option<u32>,
        play_session_id: &str,
        local_server: Option<&str>,
    ) -> Vec<StreamUrl> {
        // A file already at or below the limit streams as it is.
        let over_limit = max_bitrate.filter(|limit| item.source_bitrate().is_none_or(|rate| rate > *limit as i64));
        let transcode = over_limit.or_else(|| needs_transcode(item).then_some(320_000));
        // Signed in at that very address, there's only one place to ask.
        let local_server = local_server.filter(|url| url.trim_end_matches('/') != session.server_url.trim_end_matches('/'));
        let mut streams: Vec<StreamUrl> = Vec::new();
        for (server, is_local) in local_server.map(|url| (url, true)).into_iter().chain([(session.server_url.as_str(), false)]) {
            let token = session.access_token.as_str();
            let hls = |bitrate: u32| {
                let rate = bitrate.to_string();
                let mut query = vec![
                    ("UserId", session.user_id.as_str()),
                    ("DeviceId", &self.device_id),
                    ("PlaySessionId", play_session_id),
                    ("Static", "false"),
                    ("Container", "ts"),
                    ("TranscodingContainer", "ts"),
                    ("TranscodingProtocol", "hls"),
                    ("AudioCodec", "aac"),
                    ("AudioBitRate", &rate),
                    ("MaxAudioBitrate", &rate),
                    ("MaxStreamingBitrate", &rate),
                    ("EnableAutoStreamCopy", "false"),
                    ("EnableDirectPlay", "false"),
                    ("EnableDirectStream", "false"),
                    ("api_key", token),
                ];
                query.extend(item.media_source_id().map(|id| ("MediaSourceId", id)));
                endpoint(server, &format!("Audio/{}/universal", item.id), &query)
            };
            let original = endpoint(
                server,
                &format!("Audio/{}/stream", item.id),
                &[("Static", "true"), ("PlaySessionId", play_session_id), ("api_key", token)],
            );
            let download = endpoint(server, &format!("Items/{}/Download", item.id), &[("api_key", token)]);
            // The transcode last as well, for a file this PC turns out not to decode.
            let ordered = [
                transcode.map(|bitrate| (hls(bitrate), true)),
                Some((original, false)),
                Some((download, false)),
                transcode.is_none().then(|| (hls(320_000), true)),
            ];
            for (url, is_transcode) in ordered.into_iter().flatten() {
                if let Ok(url) = url {
                    streams.push(StreamUrl { url: url.into(), is_transcode, is_local });
                }
            }
        }
        streams
    }

    #[allow(clippy::too_many_arguments)]
    pub fn report_playback(
        &self,
        session: &EmbySession,
        path: &str,
        item: &EmbyAudioItem,
        play_session_id: &str,
        transcoding: bool,
        position_ms: i64,
        paused: bool,
        volume: u32,
    ) -> Result<()> {
        let mut body = json!({
            "ItemId": item.id,
            "PlaySessionId": play_session_id,
            "PlayMethod": if transcoding { "Transcode" } else { "DirectStream" },
            "PositionTicks": position_ms * 10_000,
            "IsPaused": paused,
            "IsMuted": volume == 0,
            "VolumeLevel": volume,
        });
        if let Some(id) = item.media_source_id() {
            body["MediaSourceId"] = json!(id);
        }
        if path == "Sessions/Playing" {
            body["CanSeek"] = json!(true);
            body["QueueableMediaTypes"] = json!(["Audio"]);
        }
        let request = self.request(session, Method::POST, path, &[])?.json(&body).timeout(Duration::from_secs(15));
        Self::text(request).map(drop)
    }

    /// Ends the transcode a stream opened ahead of time may have started, without a stopped report.
    pub fn stop_transcoding(&self, session: &EmbySession, play_session_id: &str) -> Result<()> {
        let query = [("DeviceId", &*self.device_id), ("PlaySessionId", play_session_id)];
        Self::text(self.request(session, Method::DELETE, "Videos/ActiveEncodings", &query)?).map(drop)
    }

    // ---- The server on this network ----

    /// The server's own address on this network, when it answers there. `remembered` is the
    /// (server id, address) that last answered, asked first. Addresses are only trusted when the
    /// server there says it's the same one, and they're asked without credentials.
    pub fn reachable_local_address(&self, session: &EmbySession, remembered: Option<(String, String)>) -> Option<(String, String)> {
        if let Some((id, address)) = remembered
            && self.server_info(&address, None, 2).and_then(|info| info.id).as_deref() == Some(&id)
        {
            return Some((id, address));
        }
        let signed_in = self.server_info(&session.server_url, Some(&session.access_token), 5);
        let (id, addresses) = signed_in
            .and_then(|info| info.discovery())
            .or_else(|| self.server_info(&session.server_url, None, 3)?.discovery())?;
        let (sender, receiver) = mpsc::channel();
        for address in addresses {
            let (client, sender, id) = (self.clone(), sender.clone(), id.clone());
            std::thread::spawn(move || {
                let answers = client.server_info(&address, None, 2).and_then(|info| info.id).as_deref() == Some(&id);
                let _ = sender.send(answers.then_some(address));
            });
        }
        drop(sender);
        receiver.iter().flatten().next().map(|address| (id, address))
    }

    fn server_info(&self, server: &str, token: Option<&str>, timeout: u64) -> Option<ServerInfo> {
        let path = if token.is_some() { "System/Info" } else { "System/Info/Public" };
        let request = self.request_at(server, token, Method::GET, path, &[]).ok()?;
        Self::read(request.timeout(Duration::from_secs(timeout))).ok()
    }

    // ---- Images ----

    pub fn image_url(&self, session: &EmbySession, item: &EmbyAudioItem, size: u32) -> Option<String> {
        let filled = |text: &Option<String>| text.clone().filter(|text| !text.is_empty());
        let own = item.image_tags.as_ref().and_then(|tags| tags.get("Primary")).filter(|tag| !tag.is_empty());
        let (id, tag) = if let Some(tag) = own {
            (item.id.clone(), Some(tag.clone()))
        } else if let Some(id) = filled(&item.primary_image_item_id) {
            let tag = if item.album_id.as_ref() == Some(&id) { filled(&item.album_primary_image_tag) } else { None };
            (id, tag)
        } else {
            (filled(&item.album_id)?, Some(filled(&item.album_primary_image_tag)?))
        };
        self.item_image_url(session, &id, tag.as_deref(), size)
    }

    pub fn item_image_url(&self, session: &EmbySession, id: &str, tag: Option<&str>, size: u32) -> Option<String> {
        let size = size.to_string();
        let mut query = vec![("maxHeight", size.as_str()), ("maxWidth", size.as_str()), ("quality", "90")];
        query.extend(tag.map(|tag| ("Tag", tag)));
        endpoint(&session.server_url, &format!("Items/{id}/Images/Primary"), &query).ok().map(Into::into)
    }
}

#[derive(serde::Deserialize)]
struct ServerInfo {
    #[serde(rename = "Id", default)]
    id: Option<String>,
    #[serde(rename = "LocalAddress", default)]
    local_address: Option<String>,
    #[serde(rename = "LocalAddresses", default)]
    local_addresses: Option<Vec<String>>,
}

impl ServerInfo {
    fn discovery(self) -> Option<(String, Vec<String>)> {
        let id = self.id.filter(|id| !id.is_empty())?;
        let mut seen = HashSet::new();
        let addresses: Vec<String> = self
            .local_address
            .into_iter()
            .chain(self.local_addresses.into_iter().flatten())
            .filter_map(|address| normalized_server_url(&address).ok())
            .map(String::from)
            .filter(|address| seen.insert(address.clone()))
            .collect();
        (!addresses.is_empty()).then_some((id, addresses))
    }
}

/// What Windows' own decoders don't take goes straight to the AAC transcode instead of failing
/// first. ALAC, FLAC, AAC, MP3, Opus and WMA all play as they are.
fn needs_transcode(item: &EmbyAudioItem) -> bool {
    let codec = item.codec().unwrap_or_default();
    matches!(codec.as_str(), "ape" | "dsf" | "dff" | "dsd" | "tta" | "wv" | "wavpack" | "mpc" | "tak" | "ac4") || codec.starts_with("dsd_")
}

fn editable_entry_ids(items: &[EmbyAudioItem]) -> Result<Vec<String>> {
    items
        .iter()
        .map(|item| item.playlist_item_id.clone().filter(|id| !id.trim().is_empty()))
        .collect::<Option<_>>()
        .ok_or_else(|| EmbyError::Other("此服务器未返回歌单条目编号".into()))
}

fn paginate(size: usize, mut fetch: impl FnMut(usize, usize) -> Result<EmbyItemsResponse>) -> Result<Vec<EmbyAudioItem>> {
    let mut items = Vec::new();
    loop {
        let page = fetch(items.len(), size)?;
        let count = page.items.len();
        items.extend(page.items);
        if count < size || page.total_record_count.is_some_and(|total| items.len() >= total) {
            return Ok(items);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::{BufRead, BufReader, Read, Write};
    use std::net::TcpListener;

    #[test]
    fn server_addresses_default_to_https() {
        let ok = |raw: &str| normalized_server_url(raw).map(String::from);
        assert_eq!(ok(" music.example.com "), Ok("https://music.example.com/".into()));
        assert_eq!(ok("http://10.0.0.2:8096/emby"), Ok("http://10.0.0.2:8096/emby/".into()));
        for bad in ["", "ftp://a", "https://user@host", "https://host/?a=1", "https://host/#x"] {
            assert_eq!(ok(bad), Err(EmbyError::InvalidUrl), "{bad}");
        }
    }

    fn session(server: &str) -> EmbySession {
        EmbySession { server_url: server.into(), user_id: "u".into(), username: "u".into(), access_token: "t+k".into() }
    }

    fn client() -> EmbyClient {
        EmbyClient { device_id: "device".into() }
    }

    fn item(json: Value) -> EmbyAudioItem {
        serde_json::from_value(json).unwrap()
    }

    #[test]
    fn stream_order_follows_quality_format_and_network() {
        let streams = |song: Value, limit, local| {
            client()
                .stream_candidates(&session("https://a/emby/"), &item(song), limit, "ps", local)
                .into_iter()
                .map(|stream| format!("{}{}", if stream.is_local { "local " } else { "" }, stream.url.split('?').next().unwrap().rsplit('/').next().unwrap()))
                .collect::<Vec<_>>()
        };
        let flac = json!({"Id": "1", "Container": "flac", "Bitrate": 900_000});
        assert_eq!(streams(flac.clone(), None, None), ["stream", "Download", "universal"]);
        assert_eq!(streams(flac.clone(), Some(320_000), None), ["universal", "stream", "Download"]);
        // Already below the limit: no point in transcoding it.
        assert_eq!(streams(json!({"Id": "1", "Container": "mp3", "Bitrate": 128_000}), Some(320_000), None)[0], "stream");
        assert_eq!(streams(json!({"Id": "1", "Container": "ape"}), None, None), ["universal", "stream", "Download"]);
        assert_eq!(streams(json!({"Id": "1", "Container": "m4a", "MediaSources": [{"MediaStreams": [{"Codec": "alac"}]}]}), None, None)[0], "stream");
        assert_eq!(streams(flac, None, Some("http://10.0.0.2/"))[..4], ["local stream", "local Download", "local universal", "stream"]);
        let mp3 = json!({"Id": "1", "Container": "mp3"});
        assert_eq!(streams(mp3, None, Some("https://a/emby")), ["stream", "Download", "universal"]);
    }

    #[test]
    fn queries_keep_plus_signs() {
        let url = endpoint("https://a/emby/", "Users/1/Items", &[("SearchTerm", "C++ 晴天")]).unwrap();
        assert_eq!(url.as_str(), "https://a/emby/Users/1/Items?SearchTerm=C%2B%2B+%E6%99%B4%E5%A4%A9");
    }

    #[test]
    fn failed_replacement_restores_duplicate_entries_in_original_order() {
        let ids = Arc::new(Mutex::new(vec!["a".to_string(), "b".into(), "a".into()]));
        let operations = Arc::new(Mutex::new(Vec::new()));
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let server = format!("http://{}/", listener.local_addr().unwrap());
        let (state, log) = (ids.clone(), operations.clone());
        std::thread::spawn(move || {
            let mut reject_next = true;
            for stream in listener.incoming() {
                let mut reader = BufReader::new(stream.unwrap());
                let mut line = String::new();
                reader.read_line(&mut line).unwrap();
                let mut length = 0;
                loop {
                    let mut header = String::new();
                    reader.read_line(&mut header).unwrap();
                    if let Some(value) = header.to_lowercase().strip_prefix("content-length:") {
                        length = value.trim().parse().unwrap();
                    }
                    if header.trim().is_empty() {
                        break;
                    }
                }
                reader.by_ref().take(length).read_to_end(&mut Vec::new()).unwrap();
                let mut parts = line.split(' ');
                let method = parts.next().unwrap();
                let url = Url::parse(&format!("http://x{}", parts.next().unwrap())).unwrap();
                let query = |name: &str| {
                    let value = url.query_pairs().find(|(key, _)| key == name).unwrap().1.into_owned();
                    value.split(',').map(str::to_string).collect::<Vec<_>>()
                };
                let mut ids = state.lock().unwrap();
                let (mut status, mut body) = (200, String::new());
                match method {
                    "GET" => {
                        let items: Vec<_> = ids.iter().enumerate()
                            .map(|(at, id)| json!({"Id": id, "PlaylistItemId": format!("entry-{at}"), "Type": "Audio"})).collect();
                        body = json!({ "Items": items }).to_string();
                    }
                    "DELETE" => {
                        log.lock().unwrap().push("remove");
                        let mut places: Vec<usize> = query("EntryIds").iter().map(|id| id[6..].parse().unwrap()).collect();
                        places.sort();
                        places.iter().rev().for_each(|at| drop(ids.remove(*at)));
                    }
                    _ => {
                        log.lock().unwrap().push("append");
                        let added = query("Ids");
                        if std::mem::take(&mut reject_next) {
                            ids.push(added[0].clone());
                            status = 500;
                        } else {
                            ids.extend(added);
                        }
                    }
                }
                write!(reader.get_mut(), "HTTP/1.1 {status} X\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}", body.len()).unwrap();
            }
        });
        let strings = |ids: &[&str]| ids.iter().map(|id| id.to_string()).collect::<Vec<_>>();
        let result = client().replace_playlist_songs(&session(&server), "p", &strings(&["a", "b", "a"]), &strings(&["c", "b"]));
        assert_eq!(result, Err(EmbyError::Other("歌单保存失败，原曲目已恢复".into())));
        assert_eq!(*ids.lock().unwrap(), ["a", "b", "a"]);
        assert_eq!(*operations.lock().unwrap(), ["remove", "append", "remove", "append"]);
    }

    /// A server that answers with `answer(method, url)`; its log has each request's method and path.
    fn serve(answer: impl Fn(&str, &Url) -> (u16, Value) + Send + Sync + 'static) -> (String, Arc<Mutex<Vec<String>>>) {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let server = format!("http://{}/", listener.local_addr().unwrap());
        let (log, answer) = (Arc::new(Mutex::new(Vec::new())), Arc::new(answer));
        let requests = log.clone();
        std::thread::spawn(move || {
            for stream in listener.incoming() {
                let (log, answer) = (requests.clone(), answer.clone());
                std::thread::spawn(move || {
                    let mut reader = BufReader::new(stream.unwrap());
                    let (mut line, mut header) = (String::new(), String::new());
                    reader.read_line(&mut line).unwrap();
                    while reader.read_line(&mut header).unwrap() > 2 {
                        header.clear();
                    }
                    let mut parts = line.split(' ');
                    let (method, path) = (parts.next().unwrap(), parts.next().unwrap());
                    let url = Url::parse(&format!("http://x{path}")).unwrap();
                    log.lock().unwrap().push(format!("{method} {}", url.path()));
                    let (status, body) = answer(method, &url);
                    let body = body.to_string();
                    write!(reader.get_mut(), "HTTP/1.1 {status} X\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}", body.len()).unwrap();
                });
            }
        });
        (server, log)
    }

    fn asks_for(url: &Url, name: &str, value: &str) -> bool {
        url.query_pairs().any(|(key, found)| key == name && found == value)
    }

    #[test]
    fn a_part_of_the_library_that_fails_is_told_from_an_empty_one() {
        let (server, _) = serve(|_, url| {
            if url.path().ends_with("/Views") {
                return (200, json!({"Items": [{"Id": "m", "Name": "Music", "CollectionType": "music"}]}));
            }
            if asks_for(url, "IncludeItemTypes", "Playlist") || asks_for(url, "SortBy", "DateCreated") {
                return (500, json!({}));
            }
            (200, json!({"Items": [{"Id": "1", "Type": "Audio"}], "TotalRecordCount": 1}))
        });
        let content = client().library_content(&session(&server)).unwrap();
        assert_eq!(content.songs.len(), 1);
        assert!(content.playlists.is_none() && content.recently_added.is_none());
        // There is no audiobook library, so there really are none.
        assert_eq!(content.audiobook_episodes, Some(Vec::new()));
    }

    #[test]
    fn favorites_say_which_were_done_when_some_fail() {
        let (server, log) = serve(|_, url| (if url.path().ends_with("/7") { 500 } else { 200 }, json!({})));
        let ids: Vec<String> = (0..40).map(|id| id.to_string()).collect();
        let (done, problem) = client().set_favorites(&session(&server), &ids, true);
        assert_eq!(problem, Some(EmbyError::Server(500)));
        assert!(done.contains(&"0".to_string()) && !done.contains(&"7".to_string()) && done.len() < 39, "{done:?}");
        // Each one the server took is one that's reported.
        assert_eq!(log.lock().unwrap().len(), done.len() + 1);
        assert_eq!(client().set_favorites(&session(&server), &ids[..5], false).0.len(), 5);
    }

    #[test]
    fn a_playlist_that_cant_be_filled_is_taken_back() {
        for deletable in [true, false] {
            let there = Arc::new(Mutex::new(false));
            let state = there.clone();
            let (server, _) = serve(move |method, url| {
                let mut there = state.lock().unwrap();
                match (method, url.path()) {
                    ("POST", "/Playlists") => {
                        *there = true;
                        (200, json!({"Id": "p"}))
                    }
                    ("POST", "/Items/Delete") if deletable => {
                        *there = false;
                        (200, json!({}))
                    }
                    ("GET", "/Playlists/p/Items") => (200, json!({"Items": []})),
                    ("GET", _) => (200, json!({"Items": if *there { vec![json!({"Id": "p", "Name": "n"})] } else { Vec::new() }})),
                    _ => (500, json!({})),
                }
            });
            let result = client().create_filled_playlist(&session(&server), "n", &["1".into()]);
            assert_eq!(*there.lock().unwrap(), !deletable);
            match result {
                Err(error) => assert!(deletable && error.to_string().contains("没有创建")),
                // Still on the server, so the app has to list it.
                Ok((playlist, filled)) => assert!(!deletable && playlist.id == "p" && playlist.song_count.is_none() && !filled),
            }
        }
    }
}
