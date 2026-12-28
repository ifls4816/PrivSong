//! Songs, sessions, and what the library screens group songs into: the counterpart of Models.kt and
//! EmbyModels.swift. A song has the shape Emby gives it, as in the other apps; what fnOS sends is
//! turned into that (see fnos.rs).

use crate::netease::models::NeteaseTrack;
use serde::{Deserialize, Deserializer, Serialize};
use std::collections::{BTreeMap, HashMap, HashSet};
use std::sync::Arc;

pub type Song = Arc<AudioItem>;

/// The music service a session is with. Sessions saved before there was a choice are Emby's.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum SourceKind {
    #[default]
    Emby,
    Fnos,
}

/// What a service can do. The screens leave out what it can't.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Capabilities {
    /// The library can be browsed by folder.
    pub folders: bool,
    /// A playlist's songs can be put in another order.
    pub playlist_order: bool,
    /// The most characters a playlist's name can have.
    pub playlist_name: usize,
    /// The server tells its own address on the local network, to play from there.
    pub local_address: bool,
}

impl SourceKind {
    /// In the order the sign-in page offers them.
    pub const ALL: [Self; 2] = [Self::Fnos, Self::Emby];

    pub fn name(self) -> &'static str {
        match self {
            Self::Emby => "Emby",
            Self::Fnos => "飞牛音乐",
        }
    }

    /// The name as it stands inside a Chinese sentence, where only Latin letters are set apart.
    pub fn in_text(self) -> &'static str {
        match self {
            Self::Emby => " Emby ",
            Self::Fnos => "飞牛音乐",
        }
    }

    /// Short enough for a tag beside a song.
    pub fn tag(self) -> &'static str {
        match self {
            Self::Emby => "EMBY",
            Self::Fnos => "飞牛",
        }
    }

    pub fn capabilities(self) -> Capabilities {
        match self {
            Self::Emby => Capabilities { folders: true, playlist_order: true, playlist_name: 120, local_address: true },
            Self::Fnos => Capabilities { folders: true, playlist_order: false, playlist_name: 32, local_address: false },
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct ServerSession {
    #[serde(default)]
    pub kind: SourceKind,
    pub server_url: String,
    pub user_id: String,
    pub username: String,
    pub access_token: String,
}

impl ServerSession {
    /// Library snapshots, queues and history are kept per server and user.
    pub fn account_id(&self) -> String {
        let key = format!("{}#{}", self.server_url.trim_end_matches('/'), self.user_id);
        format!("{:x}", java_hash(&key) as u32)
    }
}

/// `String.hashCode()`, so account ids and daily picks don't depend on Rust's hasher.
pub fn java_hash(text: &str) -> i32 {
    text.encode_utf16().fold(0i32, |h, unit| h.wrapping_mul(31).wrapping_add(unit as i32))
}

#[derive(Deserialize)]
pub struct EmbyAuthResponse {
    #[serde(rename = "User")]
    pub user: EmbyUser,
    #[serde(rename = "AccessToken")]
    pub access_token: String,
}

#[derive(Deserialize)]
pub struct EmbyUser {
    #[serde(rename = "Id")]
    pub id: String,
    #[serde(rename = "Name", default, deserialize_with = "null_default")]
    pub name: String,
}

#[derive(Deserialize)]
pub struct EmbyItemsResponse {
    #[serde(rename = "Items", default, deserialize_with = "null_default")]
    pub items: Vec<AudioItem>,
    #[serde(rename = "TotalRecordCount", default)]
    pub total_record_count: Option<usize>,
}

#[derive(Deserialize)]
pub struct EmbyViewsResponse {
    #[serde(rename = "Items", default, deserialize_with = "null_default")]
    pub items: Vec<EmbyLibraryView>,
}

#[derive(Clone, Debug, Deserialize)]
pub struct EmbyLibraryView {
    #[serde(rename = "Id")]
    pub id: String,
    #[serde(rename = "Name", default, deserialize_with = "null_default")]
    pub name: String,
    #[serde(rename = "CollectionType", default)]
    pub collection_type: Option<String>,
}

#[derive(PartialEq)]
enum ViewKind {
    Music,
    Books,
    NonAudio,
    Generic,
}

impl EmbyLibraryView {
    fn kind(&self) -> ViewKind {
        match self.collection_type.as_deref().unwrap_or("").trim().to_lowercase().as_str() {
            "music" => ViewKind::Music,
            "books" | "audiobooks" => ViewKind::Books,
            "musicvideos" | "movies" | "tvshows" | "homevideos" | "photos" | "livetv" | "playlists" | "boxsets"
            | "trailers" | "games" => ViewKind::NonAudio,
            _ => ViewKind::Generic,
        }
    }

    pub fn is_music_library(&self) -> bool {
        match self.kind() {
            ViewKind::Music => true,
            ViewKind::Books | ViewKind::NonAudio => false,
            ViewKind::Generic => self.name.to_lowercase().contains("music") || self.name.contains("音乐"),
        }
    }

    pub fn is_audiobook_library(&self) -> bool {
        match self.kind() {
            ViewKind::Books => true,
            ViewKind::NonAudio => false,
            ViewKind::Music | ViewKind::Generic => {
                let name = self.name.to_lowercase();
                ["audiobook", "audio book", "有声书", "听书"].iter().any(|word| name.contains(word))
            }
        }
    }
}

/// A field that is null, or missing, reads as its default.
pub fn null_default<'de, D, T>(deserializer: D) -> Result<T, D::Error>
where
    D: Deserializer<'de>,
    T: Default + Deserialize<'de>,
{
    Ok(Option::<T>::deserialize(deserializer)?.unwrap_or_default())
}

/// `Artists` is normally a list, but some servers and plugins send a single string.
fn lenient_strings<'de, D: Deserializer<'de>>(deserializer: D) -> Result<Option<Vec<String>>, D::Error> {
    #[derive(Deserialize)]
    #[serde(untagged)]
    enum Names {
        Many(Vec<Option<String>>),
        One(String),
        Other(serde::de::IgnoredAny),
    }
    Ok(match Option::<Names>::deserialize(deserializer)? {
        Some(Names::Many(names)) => Some(names.into_iter().flatten().collect()),
        Some(Names::One(name)) if !name.is_empty() => Some(vec![name]),
        Some(Names::One(_)) | Some(Names::Other(_)) => Some(Vec::new()),
        None => None,
    })
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct MediaStream {
    #[serde(rename = "Type", default, skip_serializing_if = "Option::is_none")]
    pub kind: Option<String>,
    #[serde(rename = "Codec", default, skip_serializing_if = "Option::is_none")]
    pub codec: Option<String>,
    #[serde(rename = "BitRate", default, skip_serializing_if = "Option::is_none")]
    pub bit_rate: Option<i64>,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct MediaFile {
    #[serde(rename = "Id", default, skip_serializing_if = "Option::is_none")]
    pub id: Option<String>,
    #[serde(rename = "Container", default, skip_serializing_if = "Option::is_none")]
    pub container: Option<String>,
    #[serde(rename = "Bitrate", default, skip_serializing_if = "Option::is_none")]
    pub bitrate: Option<i64>,
    #[serde(rename = "MediaStreams", default, skip_serializing_if = "Option::is_none")]
    pub media_streams: Option<Vec<MediaStream>>,
}

impl MediaFile {
    pub fn audio_stream(&self) -> Option<&MediaStream> {
        self.media_streams.as_ref()?.iter().find(|stream| {
            stream.kind.as_deref().is_some_and(|kind| kind.eq_ignore_ascii_case("audio")) || stream.codec.is_some()
        })
    }
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct UserData {
    #[serde(rename = "PlayCount", default, skip_serializing_if = "Option::is_none")]
    pub play_count: Option<i64>,
    #[serde(rename = "LastPlayedDate", default, skip_serializing_if = "Option::is_none")]
    pub last_played_date: Option<String>,
    #[serde(rename = "PlaybackPositionTicks", default, skip_serializing_if = "Option::is_none")]
    pub playback_position_ticks: Option<i64>,
    #[serde(rename = "Played", default, skip_serializing_if = "Option::is_none")]
    pub played: Option<bool>,
    #[serde(rename = "IsFavorite", default, skip_serializing_if = "Option::is_none")]
    pub is_favorite: Option<bool>,
}

impl UserData {
    pub fn last_played_millis(&self) -> i64 {
        emby_date_millis(self.last_played_date.as_deref())
    }
}

/// Emby sends seven fractional digits, sometimes without a zone (then it's UTC).
fn emby_date_millis(raw: Option<&str>) -> i64 {
    let Some(raw) = raw else { return 0 };
    let zoned = raw.ends_with('Z') || raw.contains('+') || raw.rfind('-').is_some_and(|at| at > 9);
    let iso = if zoned { raw.to_string() } else { format!("{raw}Z") };
    chrono::DateTime::parse_from_rfc3339(&iso).map(|date| date.timestamp_millis()).unwrap_or(0)
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct AudioItem {
    #[serde(rename = "Id")]
    pub id: String,
    #[serde(rename = "Name", default, deserialize_with = "null_default")]
    pub name: String,
    #[serde(rename = "Album", default, skip_serializing_if = "Option::is_none")]
    pub album: Option<String>,
    #[serde(rename = "AlbumId", default, skip_serializing_if = "Option::is_none")]
    pub album_id: Option<String>,
    #[serde(rename = "AlbumPrimaryImageTag", default, skip_serializing_if = "Option::is_none")]
    pub album_primary_image_tag: Option<String>,
    #[serde(rename = "Artists", default, deserialize_with = "lenient_strings", skip_serializing_if = "Option::is_none")]
    pub artists: Option<Vec<String>>,
    #[serde(rename = "AlbumArtist", default, skip_serializing_if = "Option::is_none")]
    pub album_artist: Option<String>,
    #[serde(rename = "ParentId", default, skip_serializing_if = "Option::is_none")]
    pub parent_id: Option<String>,
    #[serde(rename = "PrimaryImageItemId", default, skip_serializing_if = "Option::is_none")]
    pub primary_image_item_id: Option<String>,
    #[serde(rename = "Type", default, skip_serializing_if = "Option::is_none")]
    pub kind: Option<String>,
    #[serde(rename = "MediaType", default, skip_serializing_if = "Option::is_none")]
    pub media_type: Option<String>,
    #[serde(rename = "Container", default, skip_serializing_if = "Option::is_none")]
    pub container: Option<String>,
    #[serde(rename = "Bitrate", default, skip_serializing_if = "Option::is_none")]
    pub bitrate: Option<i64>,
    #[serde(rename = "MediaSources", default, skip_serializing_if = "Option::is_none")]
    pub media_sources: Option<Vec<MediaFile>>,
    #[serde(rename = "IsFolder", default, skip_serializing_if = "Option::is_none")]
    pub is_folder: Option<bool>,
    #[serde(rename = "RunTimeTicks", default, skip_serializing_if = "Option::is_none")]
    pub run_time_ticks: Option<i64>,
    #[serde(rename = "IndexNumber", default, skip_serializing_if = "Option::is_none")]
    pub index_number: Option<i64>,
    #[serde(rename = "ParentIndexNumber", default, skip_serializing_if = "Option::is_none")]
    pub parent_index_number: Option<i64>,
    #[serde(rename = "SortName", default, skip_serializing_if = "Option::is_none")]
    pub sort_name: Option<String>,
    #[serde(rename = "ProductionYear", default, skip_serializing_if = "Option::is_none")]
    pub production_year: Option<i64>,
    #[serde(rename = "ImageTags", default, skip_serializing_if = "Option::is_none")]
    pub image_tags: Option<BTreeMap<String, String>>,
    #[serde(rename = "DateCreated", default, skip_serializing_if = "Option::is_none")]
    pub date_created: Option<String>,
    #[serde(rename = "UserData", default, skip_serializing_if = "Option::is_none")]
    pub user_data: Option<UserData>,
    #[serde(rename = "ChildCount", default, skip_serializing_if = "Option::is_none")]
    pub child_count: Option<i64>,
    #[serde(rename = "PlaylistItemId", default, skip_serializing_if = "Option::is_none")]
    pub playlist_item_id: Option<String>,
    /// Set on NetEase songs only (ids prefixed "netease:"). Kept under a name Emby never sends.
    #[serde(rename = "PrivSongNetease", default, skip_serializing_if = "Option::is_none")]
    pub netease: Option<NeteaseTrack>,
    /// One track of a file that holds a whole disc: only a transcode gives it by itself (fnOS).
    #[serde(rename = "PrivSongCue", default, skip_serializing_if = "std::ops::Not::not")]
    pub is_cue: bool,
    /// The server no longer finds the file. The song stays in playlists, but doesn't play (fnOS).
    #[serde(rename = "PrivSongMissing", default, skip_serializing_if = "std::ops::Not::not")]
    pub is_missing: bool,
}

fn filled(text: Option<&str>) -> Option<&str> {
    text.filter(|text| !text.trim().is_empty())
}

fn is_kind(value: Option<&str>, kind: &str) -> bool {
    value.is_some_and(|value| value.eq_ignore_ascii_case(kind))
}

impl AudioItem {
    /// The artists by name, skipping blanks; the album artist when none are listed.
    pub fn artist_names(&self) -> Vec<&str> {
        let names: Vec<&str> =
            self.artists.iter().flatten().map(String::as_str).filter(|name| !name.trim().is_empty()).collect();
        if names.is_empty() { vec![filled(self.album_artist.as_deref()).unwrap_or("未知艺人")] } else { names }
    }

    pub fn artist_line(&self) -> String {
        self.artist_names().join(", ")
    }

    pub fn subtitle(&self) -> String {
        match filled(self.album.as_deref()) {
            Some(album) => format!("{} - {album}", self.artist_line()),
            None => self.artist_line(),
        }
    }

    pub fn duration_ms(&self) -> i64 {
        self.run_time_ticks.unwrap_or(0) / 10_000
    }

    pub fn is_audio(&self) -> bool {
        is_kind(self.kind.as_deref(), "Audio")
            || is_kind(self.kind.as_deref(), "AudioBook")
            || is_kind(self.media_type.as_deref(), "Audio")
    }

    pub fn is_audiobook_audio(&self) -> bool {
        is_kind(self.kind.as_deref(), "AudioBook")
    }

    pub fn is_favorite(&self) -> bool {
        self.user_data.as_ref().and_then(|data| data.is_favorite) == Some(true)
    }

    pub fn album_title(&self) -> &str {
        filled(self.album.as_deref()).unwrap_or("未知专辑")
    }

    /// Emby's AlbumId, else title plus album artist so same-named albums by different artists stay apart.
    pub fn album_group_id(&self) -> String {
        match filled(self.album_id.as_deref()) {
            Some(id) => id.to_string(),
            None => format!("{}\u{1F}{}", self.album_title(), self.album_artist.as_deref().unwrap_or("")),
        }
    }

    pub fn date_created_millis(&self) -> i64 {
        emby_date_millis(self.date_created.as_deref())
    }

    fn first_source(&self) -> Option<&MediaFile> {
        self.media_sources.as_ref()?.first()
    }

    pub fn media_source_id(&self) -> Option<&str> {
        self.first_source()?.id.as_deref().filter(|id| !id.is_empty())
    }

    /// The audio codec when the server listed streams, else the file's format.
    pub fn codec(&self) -> Option<String> {
        self.first_source()
            .and_then(|source| source.audio_stream())
            .and_then(|stream| stream.codec.as_deref())
            .map(str::to_lowercase)
            .or_else(|| self.audio_format())
    }

    /// The file's format, lowercased ("flac", "mp3"), from the item or its first media source.
    pub fn audio_format(&self) -> Option<String> {
        let source = self.first_source();
        [
            self.container.as_deref(),
            source.and_then(|source| source.container.as_deref()),
            source.and_then(|source| source.audio_stream()).and_then(|stream| stream.codec.as_deref()),
        ]
        .into_iter()
        .find_map(filled)
        .map(|format| format.split(',').next().unwrap_or(format).trim().to_lowercase())
    }

    pub fn source_bitrate(&self) -> Option<i64> {
        let source = self.first_source();
        [
            self.bitrate,
            source.and_then(|source| source.bitrate),
            source.and_then(|source| source.audio_stream()).and_then(|stream| stream.bit_rate),
        ]
        .into_iter()
        .flatten()
        .find(|rate| *rate > 0)
    }

    /// 「flac 1411k」, 「mp3 320k」, shown in a song row's quality column.
    pub fn quality_tag(&self) -> Option<String> {
        if let Some(track) = &self.netease {
            return track.bitrate.map(|rate| format!("mp3 {}k", rate / 1000));
        }
        let rate = self.source_bitrate().map(|rate| format!("{}k", (rate / 1000).max(1)));
        let parts: Vec<String> = [self.audio_format(), rate].into_iter().flatten().collect();
        (!parts.is_empty()).then(|| parts.join(" "))
    }

    /// The tags shown next to a song: its quality, then 「VIP」 for NetEase VIP songs.
    pub fn info_tags(&self) -> Vec<String> {
        let vip = self.netease.as_ref().is_some_and(|track| track.is_vip).then(|| "VIP".to_string());
        [self.quality_tag(), vip].into_iter().flatten().collect()
    }

    pub fn audiobook_group_id(&self) -> String {
        [&self.album_id, &self.album, &self.parent_id, &self.primary_image_item_id]
            .into_iter()
            .find_map(|id| filled(id.as_deref()))
            .unwrap_or(&self.id)
            .to_string()
    }

    fn audiobook_title(&self) -> String {
        filled(self.album.as_deref()).or(filled(Some(&self.name))).unwrap_or("未知有声书").to_string()
    }

    fn audiobook_author(&self) -> String {
        let artists = self.artists.as_ref().map(|names| names.join(", "));
        filled(self.album_artist.as_deref()).or(filled(artists.as_deref())).unwrap_or("未知作者").to_string()
    }

    pub fn sort_title(&self) -> &str {
        self.sort_name.as_deref().unwrap_or(&self.name)
    }

    pub fn with_favorite(&self, favorite: bool) -> Self {
        let mut item = self.clone();
        item.user_data.get_or_insert_with(Default::default).is_favorite = Some(favorite);
        item
    }
}

/// Sorts by a title in Chinese order (Han characters by pinyin), the order the other apps give.
/// The sort keys come from Windows once per item, so a big library sorts without a call per compare.
pub fn sort_by_title<T, K: Ord>(items: &mut Vec<T>, before: impl Fn(&T) -> K, title: impl Fn(&T) -> String) {
    let mut keyed: Vec<_> =
        std::mem::take(items).into_iter().map(|item| ((before(&item), crate::platform::text::sort_key(&title(&item))), item)).collect();
    keyed.sort_by(|a, b| a.0.cmp(&b.0));
    items.extend(keyed.into_iter().map(|(_, item)| item));
}

/// Disc, then track, then name: the order tracks appear on the album.
fn sort_tracks(songs: &mut Vec<Song>) {
    sort_by_title(
        songs,
        |song| (song.parent_index_number.unwrap_or(i64::MAX), song.index_number.unwrap_or(i64::MAX)),
        |song| song.sort_title().to_string(),
    );
}

#[derive(Clone, Debug, PartialEq)]
pub struct MusicAlbum {
    pub id: String,
    pub title: String,
    pub artist: String,
    pub songs: Vec<Song>,
}

impl MusicAlbum {
    pub fn year_text(&self) -> String {
        self.songs.iter().filter_map(|song| song.production_year).min().map(|year| year.to_string()).unwrap_or_default()
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct MusicArtist {
    pub name: String,
    pub songs: Vec<Song>,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Audiobook {
    pub id: String,
    pub title: String,
    pub author: String,
    pub episodes: Vec<Song>,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MusicPlaylist {
    pub id: String,
    pub name: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub song_count: Option<usize>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub image_tag: Option<String>,
}

/// Groups in the order the keys first appear.
fn group_by(songs: &[Song], key: impl Fn(&Song) -> String) -> Vec<(String, Vec<Song>)> {
    let mut index: HashMap<String, usize> = HashMap::new();
    let mut groups: Vec<(String, Vec<Song>)> = Vec::new();
    for song in songs {
        let key = key(song);
        match index.get(&key) {
            Some(at) => groups[*at].1.push(song.clone()),
            None => {
                index.insert(key.clone(), groups.len());
                groups.push((key, vec![song.clone()]));
            }
        }
    }
    groups
}

pub fn music_albums(songs: &[Song]) -> Vec<Arc<MusicAlbum>> {
    let mut albums: Vec<MusicAlbum> = group_by(songs, |song| song.album_group_id())
        .into_iter()
        .map(|(id, mut songs)| {
            sort_tracks(&mut songs);
            let first = &songs[0];
            let artist = filled(first.album_artist.as_deref()).map(str::to_string).unwrap_or_else(|| first.artist_line());
            MusicAlbum { id, title: first.album_title().to_string(), artist, songs }
        })
        .collect();
    sort_by_title(&mut albums, |_| (), |album| format!("{}\u{1}{}", album.title, album.artist));
    albums.into_iter().map(Arc::new).collect()
}

pub fn music_artists(songs: &[Song]) -> Vec<Arc<MusicArtist>> {
    let mut index: HashMap<&str, usize> = HashMap::new();
    let mut artists: Vec<MusicArtist> = Vec::new();
    for song in songs {
        for name in song.artist_names() {
            let at = *index.entry(name).or_insert_with(|| {
                artists.push(MusicArtist { name: name.to_string(), songs: Vec::new() });
                artists.len() - 1
            });
            artists[at].songs.push(song.clone());
        }
    }
    sort_by_title(&mut artists, |_| (), |artist| artist.name.clone());
    artists.into_iter().map(Arc::new).collect()
}

pub fn audiobooks(episodes: &[Song]) -> Vec<Arc<Audiobook>> {
    let mut books: Vec<Audiobook> = group_by(episodes, |song| song.audiobook_group_id())
        .into_iter()
        .map(|(id, mut episodes)| {
            sort_tracks(&mut episodes);
            let first = &episodes[0];
            Audiobook { id, title: first.audiobook_title(), author: first.audiobook_author(), episodes }
        })
        .collect();
    sort_by_title(&mut books, |_| (), |book| book.title.clone());
    books.into_iter().map(Arc::new).collect()
}

/// `m:ss`, rounded to the nearest second; an hour or more reads `h:mm:ss`.
pub fn clock_text(ms: i64) -> String {
    if ms <= 0 {
        return "0:00".into();
    }
    let total = (ms + 500) / 1000;
    if total >= 3600 {
        format!("{}:{:02}:{:02}", total / 3600, total / 60 % 60, total % 60)
    } else {
        format!("{}:{:02}", total / 60, total % 60)
    }
}

/// Streaming quality, as in the other apps' settings. No bitrate = the original file, no transcode.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "SCREAMING_SNAKE_CASE")]
pub enum PlaybackQuality {
    #[default]
    Lossless,
    VeryHigh,
    High,
    Standard,
    Low,
}

impl PlaybackQuality {
    pub const ALL: [Self; 5] = [Self::Lossless, Self::VeryHigh, Self::High, Self::Standard, Self::Low];

    pub fn title(self) -> &'static str {
        match self {
            Self::Lossless => "无损（不转码）",
            Self::VeryHigh => "极高 (320 kbps)",
            Self::High => "较高 (256 kbps)",
            Self::Standard => "标准 (192 kbps)",
            Self::Low => "较低 (128 kbps)",
        }
    }

    pub fn bitrate(self) -> Option<u32> {
        match self {
            Self::Lossless => None,
            Self::VeryHigh => Some(320_000),
            Self::High => Some(256_000),
            Self::Standard => Some(192_000),
            Self::Low => Some(128_000),
        }
    }
}

/// Everything the library screens show, kept on disk so a cold start shows it at once.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct LibrarySnapshot {
    pub songs: Vec<Song>,
    pub audiobook_episodes: Vec<Song>,
    pub playlists: Vec<MusicPlaylist>,
    pub random_songs: Vec<Song>,
    pub recently_added: Vec<Song>,
    pub saved_at: i64,
    pub recommendation_day: Option<String>,
    /// Song ids, last played first, where the server keeps such a list (fnOS).
    pub play_history: Option<Vec<String>>,
    /// Whether the server lets its folders be browsed. None until it has said so.
    pub has_folders: Option<bool>,
}

impl LibrarySnapshot {
    /// Today's picks: the same all day, rotated at midnight, without songs that are gone.
    pub fn with_daily_recommendations(mut self, previous: &LibrarySnapshot, day: &str, account_id: &str) -> Self {
        if self.songs.is_empty() {
            self.random_songs = Vec::new();
            self.recommendation_day = None;
            return self;
        }
        let same_day = previous.recommendation_day.as_deref() == Some(day) && !previous.random_songs.is_empty();
        let mut picks: Vec<Song> = Vec::new();
        if same_day {
            let wanted: HashSet<&str> = previous.random_songs.iter().map(|song| song.id.as_str()).collect();
            let by_id: HashMap<&str, &Song> =
                self.songs.iter().filter(|song| wanted.contains(song.id.as_str())).map(|song| (song.id.as_str(), song)).collect();
            picks = previous.random_songs.iter().filter_map(|song| by_id.get(song.id.as_str()).map(|song| (*song).clone())).collect();
        }
        if picks.is_empty() {
            let seed = java_hash(account_id).wrapping_mul(31).wrapping_add(java_hash(day));
            picks = seeded_sample(&self.songs, 50, seed as u32 as u64);
        }
        self.random_songs = picks;
        self.recommendation_day = Some(day.to_string());
        self
    }
}

/// `count` songs picked by a seed: the same seed gives the same picks (SplitMix64, Fisher–Yates).
fn seeded_sample(songs: &[Song], count: usize, mut seed: u64) -> Vec<Song> {
    let mut next = move || {
        seed = seed.wrapping_add(0x9E37_79B9_7F4A_7C15);
        let mut z = seed;
        z = (z ^ (z >> 30)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94D0_49BB_1331_11EB);
        z ^ (z >> 31)
    };
    let mut order: Vec<usize> = (0..songs.len()).collect();
    let count = count.min(songs.len());
    for at in 0..count {
        let other = at + (next() % (order.len() - at) as u64) as usize;
        order.swap(at, other);
    }
    order[..count].iter().map(|at| songs[*at].clone()).collect()
}

pub fn ordered_playlists(playlists: &[MusicPlaylist], order: &[String]) -> Vec<MusicPlaylist> {
    let placed: HashSet<&str> = order.iter().map(String::as_str).collect();
    let mut result: Vec<MusicPlaylist> =
        order.iter().filter_map(|id| playlists.iter().find(|playlist| &playlist.id == id)).cloned().collect();
    result.extend(playlists.iter().filter(|playlist| !placed.contains(playlist.id.as_str())).cloned());
    result
}

/// What `ids` list, newest first, then what the server's dates say was played elsewhere.
pub fn recently_played(songs: &[Song], ids: &[String]) -> Vec<Song> {
    let wanted: HashSet<&str> = ids.iter().map(String::as_str).collect();
    let by_id: HashMap<&str, &Song> =
        songs.iter().filter(|song| wanted.contains(song.id.as_str())).map(|song| (song.id.as_str(), song)).collect();
    let mut result: Vec<Song> = ids.iter().filter_map(|id| by_id.get(id.as_str()).map(|song| (*song).clone())).collect();
    let mut others: Vec<(i64, &Song)> = songs
        .iter()
        .filter(|song| !wanted.contains(song.id.as_str()))
        .filter_map(|song| Some((song.user_data.as_ref()?.last_played_millis(), song)))
        .filter(|(time, _)| *time > 0)
        .collect();
    others.sort_by_key(|(time, _)| std::cmp::Reverse(*time));
    let room = 100usize.saturating_sub(result.len());
    result.extend(others.into_iter().take(room).map(|(_, song)| song.clone()));
    result
}

#[cfg(test)]
mod tests {
    use super::*;

    fn song(id: &str, name: &str) -> AudioItem {
        AudioItem { id: id.into(), name: name.into(), ..Default::default() }
    }

    #[test]
    fn history_and_playlist_ordering_ignore_missing_ids() {
        let old = Arc::new(song("old", "Old"));
        let mut newer = song("new", "Old");
        newer.user_data = Some(UserData { last_played_date: Some("2026-12-09T09:00:00Z".into()), ..Default::default() });
        let newer = Arc::new(newer);
        assert_eq!(recently_played(&[newer.clone(), old.clone()], &["missing".into(), "old".into()]), [old, newer]);
        let playlist = |id: &str| MusicPlaylist { id: id.into(), name: id.into(), song_count: None, image_tag: None };
        let ordered = ordered_playlists(&[playlist("p1"), playlist("p2")], &["deleted".into(), "p2".into()]);
        assert_eq!(ordered, [playlist("p2"), playlist("p1")]);
    }

    fn tracks() -> LibrarySnapshot {
        let songs = (1..=80).map(|n| Arc::new(song(&n.to_string(), &format!("Track {n}")))).collect();
        LibrarySnapshot { songs, ..Default::default() }
    }

    const DAY: &str = "2026-12-09";

    #[test]
    fn refreshing_same_day_preserves_order_and_uses_current_tracks() {
        let previous = tracks().with_daily_recommendations(&Default::default(), DAY, "account");
        assert_eq!(previous.random_songs.len(), 50);
        let mut renamed = (*previous.random_songs[0]).clone();
        renamed.name = "Updated".into();
        let renamed = Arc::new(renamed);
        let mut next = tracks();
        for song in &mut next.songs {
            if song.id == renamed.id {
                *song = renamed.clone();
            }
        }
        let refreshed = next.with_daily_recommendations(&previous, DAY, "account");
        let ids = |songs: &[Song]| songs.iter().map(|song| song.id.clone()).collect::<Vec<_>>();
        assert_eq!(ids(&previous.random_songs), ids(&refreshed.random_songs));
        assert_eq!(refreshed.random_songs[0], renamed);
    }

    #[test]
    fn next_day_rotates_picks_and_stays_deterministic() {
        let today = tracks().with_daily_recommendations(&Default::default(), DAY, "account");
        let tomorrow = tracks().with_daily_recommendations(&today, "2026-12-10", "account");
        assert_ne!(today.random_songs, tomorrow.random_songs);
        assert_eq!(tomorrow, tracks().with_daily_recommendations(&Default::default(), "2026-12-10", "account"));
    }

    #[test]
    fn deleted_tracks_are_dropped_without_reordering_the_rest() {
        let previous = tracks().with_daily_recommendations(&Default::default(), DAY, "account");
        let gone = previous.random_songs[1].id.clone();
        let mut next = tracks();
        next.songs.retain(|song| song.id != gone);
        let refreshed = next.with_daily_recommendations(&previous, DAY, "account");
        let expected: Vec<_> = previous.random_songs.iter().filter(|song| song.id != gone).cloned().collect();
        assert_eq!(refreshed.random_songs, expected);
    }

    #[test]
    fn artists_can_be_a_string_a_list_or_null() {
        let read = |json: &str| serde_json::from_str::<AudioItem>(json).unwrap();
        assert_eq!(read(r#"{"Id":"1","Name":null,"Artists":"A"}"#).artist_line(), "A");
        assert_eq!(read(r#"{"Id":"1","Artists":["A",null,"B"]}"#).artist_line(), "A, B");
        assert_eq!(read(r#"{"Id":"1","Artists":null,"AlbumArtist":"C"}"#).artist_line(), "C");
        assert_eq!(read(r#"{"Id":"1","Artists":3}"#).artist_line(), "未知艺人");
    }

    #[test]
    fn emby_dates_without_a_zone_are_utc() {
        assert_eq!(emby_date_millis(Some("2026-12-08T10:11:12.7654321")), emby_date_millis(Some("2026-12-08T10:11:12.7654321Z")));
        assert_eq!(emby_date_millis(Some("nonsense")), 0);
    }

    #[test]
    fn account_id_matches_android() {
        assert_eq!(java_hash("hello"), 99162322);
        assert_eq!(java_hash("Aa"), java_hash("BB"));
    }

    #[test]
    fn titles_sort_by_pinyin() {
        let mut names = vec!["晴天".to_string(), "爱".into(), "Zoo".into(), "稻香".into(), "apple".into()];
        sort_by_title(&mut names, |_| (), |name| name.clone());
        assert_eq!(names, ["apple", "Zoo", "爱", "稻香", "晴天"]);
    }

    #[test]
    fn clock_text_reads_hours() {
        assert_eq!(clock_text(0), "0:00");
        assert_eq!(clock_text(81_000), "1:21");
        assert_eq!(clock_text(3_600_000 + 62_000), "1:01:02");
    }
}
