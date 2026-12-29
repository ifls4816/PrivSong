//! The signed-in music service. Emby and fnOS Music answer the same questions here, and the session
//! says which of the two is asked; what only one of them can do is in its `Capabilities`. Every call
//! blocks.

use super::emby::EmbyClient;
use super::fnos::{FnosClient, TranscodeLease};
use super::http::{Credential, HttpByteSource};
use super::models::*;
use crate::lyrics::embedded;
use crate::lyrics::lrc::{self, LyricLine};
use std::collections::HashSet;
use std::sync::atomic::{AtomicUsize, Ordering::Relaxed};
use std::sync::{Arc, Mutex};
use std::time::Duration;

#[derive(Clone, Debug, PartialEq)]
pub enum ServerError {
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

impl std::fmt::Display for ServerError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::InvalidUrl => f.write_str("服务器地址无效"),
            Self::InvalidCredentials => f.write_str("用户名或密码错误"),
            Self::Unauthorized => f.write_str("登录已过期，请重新登录"),
            Self::Server(status) => write!(f, "服务器返回错误 {status}"),
            Self::NoPlayableLibrary(names) if names.is_empty() => f.write_str("没有找到音乐或有声书资料库"),
            Self::NoPlayableLibrary(names) => write!(f, "没有找到音乐或有声书资料库（{}）", names.join(", ")),
            Self::Network(message) | Self::Other(message) => f.write_str(message),
        }
    }
}

pub type Result<T> = std::result::Result<T, ServerError>;

pub fn other<T>(message: &str) -> Result<T> {
    Err(ServerError::Other(message.into()))
}

/// What the first screens need, fetched together after sign-in and on every refresh. None is a part
/// that couldn't be fetched, which is not the same as there being nothing.
#[derive(Clone)]
pub struct LibraryContent {
    pub songs: Vec<Song>,
    pub audiobook_episodes: Option<Vec<Song>>,
    pub playlists: Option<Vec<MusicPlaylist>>,
    pub recently_added: Option<Vec<Song>>,
    /// Song ids, last played first. Always None for Emby, which dates the songs instead.
    pub play_history: Option<Vec<String>>,
    pub has_folders: Option<bool>,
}

/// One part of the above.
pub fn fetched<T>(part: &str, answer: Result<T>) -> Option<T> {
    answer.inspect_err(|error| log::warn!("refreshing the {part} failed: {error}")).ok()
}

/// What a song is converted to on the server.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Transcode {
    pub codec: &'static str,
    /// Bits per second.
    pub bitrate: u32,
}

/// A stream to try for a song.
#[derive(Clone, Debug, PartialEq)]
pub struct StreamUrl {
    pub url: String,
    /// Set when this is an HLS playlist of the song converted, rather than the original file.
    pub transcode: Option<Transcode>,
    /// At the server's address on this network rather than the one signed in with.
    pub is_local: bool,
    /// What the server wants with each request for it. Emby's goes in the URL.
    pub credential: Option<Credential>,
}

/// What Windows' own decoders don't take goes straight to the transcode instead of failing first.
/// ALAC, FLAC, AAC, MP3, Opus and WMA all play as they are.
pub fn needs_transcode(item: &AudioItem) -> bool {
    let codec = item.codec().unwrap_or_default();
    matches!(codec.as_str(), "ape" | "dsf" | "dff" | "dsd" | "tta" | "wv" | "wavpack" | "mpc" | "tak" | "ac4") || codec.starts_with("dsd_")
}

/// The limit when the song's own file is over it: one at or below it streams as it is.
pub fn over_limit(item: &AudioItem, max_bitrate: Option<u32>) -> Option<u32> {
    max_bitrate.filter(|limit| item.source_bitrate().is_none_or(|rate| rate > *limit as i64))
}

pub fn new_play_session_id() -> String {
    uuid::Uuid::new_v4().simple().to_string()
}

pub fn distinct(songs: impl IntoIterator<Item = AudioItem>) -> Vec<Song> {
    let mut seen = HashSet::new();
    songs.into_iter().filter(|song| seen.insert(song.id.clone())).map(Arc::new).collect()
}

pub fn is_song(item: &AudioItem) -> bool {
    item.is_audio() && !item.is_audiobook_audio()
}

pub fn newest(mut songs: Vec<Song>, limit: usize) -> Vec<Song> {
    songs.sort_by_cached_key(|song| std::cmp::Reverse(song.date_created_millis()));
    songs.truncate(limit);
    songs
}

/// Runs `work` for each song, a few at a time. Says which were done, and what stopped the rest.
pub fn for_each_song(ids: &[String], work: impl Fn(&str) -> Result<()> + Sync) -> (Vec<String>, Option<ServerError>) {
    let next = AtomicUsize::new(0);
    let (done, problem) = (Mutex::new(Vec::new()), Mutex::new(None));
    let lock = |problem: &Mutex<Option<ServerError>>| problem.lock().unwrap_or_else(|poisoned| poisoned.into_inner()).clone();
    std::thread::scope(|scope| {
        for _ in 0..ids.len().min(4) {
            scope.spawn(|| {
                while let Some(id) = ids.get(next.fetch_add(1, Relaxed)).filter(|_| lock(&problem).is_none()) {
                    match work(id) {
                        Ok(()) => done.lock().unwrap_or_else(|poisoned| poisoned.into_inner()).push(id.clone()),
                        Err(error) => *problem.lock().unwrap_or_else(|poisoned| poisoned.into_inner()) = Some(error),
                    }
                }
            });
        }
    });
    (done.into_inner().unwrap_or_default(), problem.into_inner().unwrap_or_default())
}

#[derive(Clone)]
pub struct MusicClient {
    emby: EmbyClient,
    fnos: FnosClient,
}

/// Asks the service the session is with.
macro_rules! ask {
    ($client:ident, $session:ident, $method:ident($($argument:expr),*)) => {
        match $session.kind {
            SourceKind::Emby => $client.emby.$method($session, $($argument),*),
            SourceKind::Fnos => $client.fnos.$method($session, $($argument),*),
        }
    };
}

impl MusicClient {
    pub fn new(device_id: &str) -> Self {
        Self { emby: EmbyClient { device_id: device_id.into() }, fnos: FnosClient::new(device_id) }
    }

    // ---- Account ----

    pub fn authenticate(&self, kind: SourceKind, server: &str, username: &str, password: &str) -> Result<ServerSession> {
        match kind {
            SourceKind::Emby => self.emby.authenticate(server, username, password),
            SourceKind::Fnos => self.fnos.authenticate(server, username, password),
        }
    }

    /// Ends the login on the server, where that takes asking.
    pub fn sign_out(&self, session: &ServerSession) -> Result<()> {
        match session.kind {
            SourceKind::Emby => Ok(()),
            SourceKind::Fnos => self.fnos.sign_out(session),
        }
    }

    /// Whether the server still takes the token. None when it couldn't be reached or answered
    /// something else, which says nothing about the token.
    pub fn is_session_authorized(&self, session: &ServerSession) -> Option<bool> {
        ask!(self, session, is_session_authorized())
    }

    /// What the server wants to see with a request for a cover or a song's file.
    pub fn credential(&self, session: &ServerSession) -> Option<Credential> {
        ask!(self, session, credential())
    }

    // ---- Library ----

    pub fn library_content(&self, session: &ServerSession) -> Result<LibraryContent> {
        ask!(self, session, library_content())
    }

    /// The chapters as the server has them now, with where each was left. fnOS doesn't keep that.
    pub fn audiobook_episodes(&self, session: &ServerSession, ids: &[String]) -> Result<Vec<Song>> {
        match session.kind {
            SourceKind::Emby => self.emby.audiobook_episodes(session, ids),
            SourceKind::Fnos => Ok(Vec::new()),
        }
    }

    /// The music libraries, which are the folders to begin with.
    pub fn folder_roots(&self, session: &ServerSession) -> Result<Vec<Song>> {
        ask!(self, session, folder_roots())
    }

    pub fn folder_children(&self, session: &ServerSession, parent_id: &str) -> Result<Vec<Song>> {
        ask!(self, session, folder_children(parent_id))
    }

    pub fn search_songs(&self, session: &ServerSession, term: &str) -> Result<Vec<Song>> {
        ask!(self, session, search_songs(term))
    }

    pub fn favorite_songs(&self, session: &ServerSession) -> Result<Vec<Song>> {
        ask!(self, session, favorite_songs())
    }

    /// Flips each song's favorite. Says which were done, and what stopped the rest.
    pub fn set_favorites(&self, session: &ServerSession, ids: &[String], favorite: bool) -> (Vec<String>, Option<ServerError>) {
        ask!(self, session, set_favorites(ids, favorite))
    }

    // ---- Playlists ----

    pub fn playlist_entries(&self, session: &ServerSession, id: &str) -> Result<Vec<AudioItem>> {
        ask!(self, session, playlist_entries(id))
    }

    /// Creates a playlist that holds `songs`. When they can't be added it's taken back; should that fail
    /// too, it comes with false, as it's there on the server without them.
    pub fn create_filled_playlist(&self, session: &ServerSession, name: &str, songs: &[String]) -> Result<(MusicPlaylist, bool)> {
        ask!(self, session, create_filled_playlist(name, songs))
    }

    pub fn rename_playlist(&self, session: &ServerSession, id: &str, name: &str) -> Result<()> {
        ask!(self, session, rename_playlist(id, name))
    }

    pub fn delete_playlist(&self, session: &ServerSession, id: &str) -> Result<()> {
        ask!(self, session, delete_playlist(id))
    }

    /// Makes the playlist, which is thought to hold `expected`, hold `replacement` instead: in that
    /// order where the service keeps one.
    pub fn replace_playlist_songs(&self, session: &ServerSession, id: &str, expected: &[String], replacement: &[String]) -> Result<()> {
        ask!(self, session, replace_playlist_songs(id, expected, replacement))
    }

    // ---- Covers and lyrics ----

    pub fn image_url(&self, session: &ServerSession, item: &AudioItem, size: u32) -> Option<String> {
        ask!(self, session, image_url(item, size))
    }

    pub fn playlist_image_url(&self, session: &ServerSession, playlist: &MusicPlaylist, size: u32) -> Option<String> {
        ask!(self, session, playlist_image_url(playlist, size))
    }

    /// The lyrics the service has for the song, else those in the tags of its file.
    pub fn lyrics(&self, session: &ServerSession, song: &AudioItem) -> std::result::Result<Vec<LyricLine>, String> {
        if session.kind == SourceKind::Fnos {
            match self.fnos.lyrics(session, song) {
                Ok(lines) if !lines.is_empty() => return Ok(lines),
                Err(error @ (ServerError::Network(_) | ServerError::Unauthorized)) => return Err(error.to_string()),
                // The tags of a whole disc's file say nothing about one of its tracks.
                _ if song.is_cue => return Ok(Vec::new()),
                _ => {}
            }
        }
        let url = ask!(self, session, original_file_url(song)).ok_or("服务器地址无效")?;
        let credential = self.credential(session).filter(|_| session.kind == SourceKind::Fnos);
        let text = embedded::read(&mut HttpByteSource::new(url, credential))?;
        Ok(text.map(|text| lrc::parse(&text)).unwrap_or_default())
    }

    // ---- Playback ----

    /// The streams to try for `item`, best first.
    pub fn stream_candidates(
        &self,
        session: &ServerSession,
        item: &AudioItem,
        max_bitrate: Option<u32>,
        play_session_id: &str,
        local_server: Option<&str>,
    ) -> Vec<StreamUrl> {
        match session.kind {
            SourceKind::Emby => self.emby.stream_candidates(session, item, max_bitrate, play_session_id, local_server),
            SourceKind::Fnos => self.fnos.stream_candidates(session, item, max_bitrate),
        }
    }

    /// Has the server start converting a song, where it wants to be asked before the stream is there.
    /// It goes on for as long as the lease is kept. Emby starts by itself.
    pub fn start_transcode(&self, session: &ServerSession, song_id: &str, wanted: &Transcode) -> Result<Option<TranscodeLease>> {
        match session.kind {
            SourceKind::Emby => Ok(None),
            SourceKind::Fnos => self.fnos.start_transcode(session, song_id, wanted).map(Some),
        }
    }

    /// Ends the transcode a stream opened ahead of time may have started. For fnOS that's the lease's to do.
    pub fn stop_transcoding(&self, session: &ServerSession, play_session_id: &str) -> Result<()> {
        match session.kind {
            SourceKind::Emby => self.emby.stop_transcoding(session, play_session_id),
            SourceKind::Fnos => Ok(()),
        }
    }

    /// Waits until the server has heard about the leases that were given up, on the way out of the app.
    pub fn finish_transcodes(&self, limit: Duration) {
        self.fnos.finish_transcodes(limit);
    }

    /// Where the song is, for Emby's play reports. fnOS only takes note of a song that was heard.
    #[allow(clippy::too_many_arguments)]
    pub fn report_playback(
        &self,
        session: &ServerSession,
        path: &str,
        item: &AudioItem,
        play_session_id: &str,
        transcoding: bool,
        position_ms: i64,
        paused: bool,
        volume: u32,
    ) -> Result<()> {
        match session.kind {
            SourceKind::Emby => self.emby.report_playback(session, path, item, play_session_id, transcoding, position_ms, paused, volume),
            SourceKind::Fnos => Ok(()),
        }
    }

    /// A song has really begun to sound. Emby goes by its play reports.
    pub fn report_heard(&self, session: &ServerSession, song_id: &str) -> Result<()> {
        match session.kind {
            SourceKind::Emby => Ok(()),
            SourceKind::Fnos => self.fnos.report_heard(session, song_id),
        }
    }

    /// The server's address on this network, as (server id, address), when there is one to play from.
    /// `remembered` is the one that answered last.
    pub fn reachable_local_address(&self, session: &ServerSession, remembered: Option<(String, String)>) -> Option<(String, String)> {
        match session.kind {
            SourceKind::Emby => self.emby.reachable_local_address(session, remembered),
            // There's no other address to switch to, but the one signed in with may be on this network.
            SourceKind::Fnos => self.fnos.is_on_local_network(session).then(|| (session.user_id.clone(), session.server_url.clone())),
        }
    }
}

/// Against the server in tests/media-server, which has the same library for both services. It's
/// started apart, and PRIVSONG_TEST_SERVER says where; without that there's nothing to test here.
#[cfg(test)]
mod tests {
    use super::*;
    use crate::data::http::{ByteSource, direct, get_file};
    use crate::player::{hls, stream};
    use serde_json::Value;

    fn test_server() -> Option<String> {
        let server = std::env::var("PRIVSONG_TEST_SERVER").ok()?;
        Some(server.trim_end_matches('/').to_string())
    }

    fn sign_in(kind: SourceKind, server: &str) -> (MusicClient, ServerSession) {
        let client = MusicClient::new("0f8fad5b-d9cb-469f-a165-70867728950e");
        let session = client.authenticate(kind, server, "demo", "demo-pass").unwrap();
        (client, session)
    }

    fn named<'a>(songs: &'a [Song], name: &str) -> &'a Song {
        songs.iter().find(|song| song.name == name).unwrap_or_else(|| panic!("no {name}"))
    }

    fn ids(songs: &[AudioItem]) -> Vec<&str> {
        songs.iter().map(|song| song.id.as_str()).collect()
    }

    /// What the test server took note of.
    fn state(server: &str) -> Value {
        get_file(direct(), &format!("{server}/__mock__/state"), None, None).unwrap().json().unwrap()
    }

    fn holds(list: &Value, id: &str) -> bool {
        list.as_array().unwrap().iter().any(|entry| entry == id)
    }

    #[test]
    fn both_services_answer_alike() {
        let Some(server) = test_server() else { return };
        for kind in SourceKind::ALL {
            let name = kind.name();
            let (client, session) = sign_in(kind, &server);
            assert_eq!((session.kind, session.username.as_str()), (kind, "demo"));
            assert_eq!(client.authenticate(kind, &server, "demo", "wrong"), Err(ServerError::InvalidCredentials), "{name}");
            assert_eq!(client.is_session_authorized(&session), Some(true), "{name}");
            let expired = ServerSession { access_token: "gone".into(), ..session.clone() };
            assert_eq!(client.is_session_authorized(&expired), Some(false), "{name}");
            assert_eq!(client.library_content(&expired).err(), Some(ServerError::Unauthorized), "{name}");

            let content = client.library_content(&session).unwrap();
            let songs = &content.songs;
            assert!(songs.len() > 30 && songs.iter().all(|song| song.name != "丢失的歌" && !song.name.starts_with("第1章")), "{name}");
            assert_eq!(content.audiobook_episodes.unwrap().len(), 3, "{name}");
            assert!(!content.recently_added.unwrap().is_empty() && content.has_folders == Some(true), "{name}");
            assert!(content.playlists.unwrap().iter().any(|playlist| playlist.name == "通勤" && playlist.song_count == Some(3)), "{name}");
            assert_eq!(client.search_songs(&session, "C++").unwrap()[0].name, "C++ Blues", "{name}");

            let roots = client.folder_roots(&session).unwrap();
            assert_eq!(roots.iter().map(|root| root.name.as_str()).collect::<Vec<_>>(), ["音乐"], "{name}");
            assert!(client.folder_children(&session, &roots[0].id).unwrap().iter().any(|child| child.is_folder == Some(true)), "{name}");

            let (first, second, third) = (named(songs, "雪").id.clone(), named(songs, "旧信").id.clone(), named(songs, "车站").id.clone());
            for favorite in [true, false] {
                assert_eq!(client.set_favorites(&session, std::slice::from_ref(&first), favorite), (vec![first.clone()], None), "{name}");
                assert_eq!(client.favorite_songs(&session).unwrap().iter().any(|song| song.id == first), favorite, "{name}");
            }

            let title = format!("测试 {}", &new_play_session_id()[..8]);
            let (playlist, filled) = client.create_filled_playlist(&session, &title, &[first.clone(), second.clone()]).unwrap();
            assert!(filled && playlist.song_count == Some(2), "{name}");
            assert_eq!(ids(&client.playlist_entries(&session, &playlist.id).unwrap()), [first.as_str(), second.as_str()], "{name}");
            let (before, after) = ([first.clone(), second.clone()], [second.clone(), third.clone()]);
            client.replace_playlist_songs(&session, &playlist.id, &before, &after).unwrap();
            assert_eq!(ids(&client.playlist_entries(&session, &playlist.id).unwrap()), [second.as_str(), third.as_str()], "{name}");
            // Changed meanwhile, as far as this edit knows.
            assert!(client.replace_playlist_songs(&session, &playlist.id, &before, &after).is_err(), "{name}");
            let renamed = format!("{title}改");
            client.rename_playlist(&session, &playlist.id, &renamed).unwrap();
            let listed = || client.library_content(&session).unwrap().playlists.unwrap().into_iter().find(|other| other.id == playlist.id);
            assert_eq!(listed().map(|playlist| playlist.name), Some(renamed), "{name}");
            client.delete_playlist(&session, &playlist.id).unwrap();
            assert_eq!(listed(), None, "{name}");

            // A cover and the song itself, each shown what the server wants to see.
            let song = named(songs, "出发");
            let cover = client.image_url(&session, song, 96).unwrap();
            let answer = get_file(direct(), &cover, client.credential(&session).as_ref(), None).unwrap();
            assert!(answer.status().is_success() && answer.headers()["content-type"] == "image/png", "{name}");
            let original = client.stream_candidates(&session, song, None, "play", None).remove(0);
            assert_eq!(original.transcode, None, "{name}");
            let (opened, format) = stream::open(&original.url, original.credential.as_ref()).unwrap();
            assert!(opened.Size().unwrap() > 100_000 && format == "audio/flac", "{name}");
            let mut bytes = HttpByteSource::new(original.url, original.credential);
            assert_eq!(bytes.read(0, 4).unwrap(), b"fLaC", "{name}");
            assert!(client.lyrics(&session, song).is_ok(), "{name}");
        }
    }

    #[test]
    fn fnos_streams_transcodes_and_counts_plays() {
        let Some(server) = test_server() else { return };
        let (client, session) = sign_in(SourceKind::Fnos, &server);
        let songs = client.library_content(&session).unwrap().songs;

        let song = named(&songs, "出发");
        let cover = client.image_url(&session, song, 96).unwrap();
        assert_eq!(get_file(direct(), &cover, None, None).unwrap().status().as_u16(), 401);
        let times: Vec<_> = client.lyrics(&session, song).unwrap().iter().map(|line| line.time_ms).collect();
        assert_eq!(times, [Some(0), Some(4_500), Some(9_500), Some(14_500)]);

        // On a cloud drive, which must not see the token.
        let cloud = client.stream_candidates(&session, named(&songs, "云端"), None, "", None).remove(0);
        let (opened, _) = stream::open(&cloud.url, cloud.credential.as_ref()).unwrap();
        assert!(opened.Size().unwrap() > 100_000);
        assert_eq!(state(&server)["leakedCookies"], 0);

        assert_eq!(client.stream_candidates(&session, named(&songs, "现场 第一首"), None, "", None).len(), 1);
        let song = named(&songs, "母带");
        let stream = client.stream_candidates(&session, song, None, "", None).remove(0);
        let wanted = stream.transcode.unwrap();
        assert_eq!(wanted, Transcode { codec: "flac", bitrate: 320_000 });
        let lease = client.start_transcode(&session, &song.id, &wanted).unwrap();
        let credential = stream.credential.unwrap();
        let (address, playlist) = hls::open(&stream.url, Some(&credential)).unwrap();
        assert!(String::from_utf8(playlist).unwrap().contains("seg3.m4s"));
        for part in ["init.mp4", "seg0.m4s"] {
            assert!(hls::part(&address.replace("preset.m3u8", part), &credential).unwrap().len() > 500, "{part}");
        }
        assert!(holds(&state(&server)["activeTranscodes"], &song.id));
        drop(lease);
        client.finish_transcodes(Duration::from_secs(5));
        let after = state(&server);
        assert!(holds(&after["quits"], &song.id) && !holds(&after["activeTranscodes"], &song.id));

        client.report_heard(&session, &song.id).unwrap();
        assert_eq!(client.library_content(&session).unwrap().play_history.unwrap()[0], song.id);
        client.sign_out(&session).unwrap();
        assert_eq!(client.is_session_authorized(&session), Some(false));
        assert_eq!(state(&server)["badSignatures"], serde_json::json!([]));
    }
}
