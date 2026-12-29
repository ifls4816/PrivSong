//! The signed-in account, with Emby or fnOS Music, and its library. The library is kept on disk per
//! account, so a cold start shows the last one at once and refreshes behind it.

use super::{settings, update_settings};
use crate::data::activity::AccountActivity;
use crate::data::audiobook::{AudiobookProgressStore, EpisodeProgress};
use crate::data::http::{Credential, run};
use crate::data::models::*;
use crate::data::source::{LibraryContent, MusicClient, ServerError};
use crate::data::storage;
use gpui_kit::*;
use std::collections::{HashMap, HashSet};
use std::path::PathBuf;
use std::sync::Arc;
use std::time::Duration;

pub enum LibraryEvent {
    /// Another account, or none.
    AccountChanged,
    /// Songs, or something about them, changed.
    SongsChanged,
}

impl EventEmitter<LibraryEvent> for Library {}

/// A snapshot with what the screens group it into, worked out off the UI thread.
#[derive(Clone, Default)]
struct Built {
    snapshot: LibrarySnapshot,
    albums: Arc<Vec<Arc<MusicAlbum>>>,
    artists: Arc<Vec<Arc<MusicArtist>>>,
    audiobooks: Arc<Vec<Arc<Audiobook>>>,
    by_id: HashMap<String, Song>,
    episode_ids: HashSet<String>,
}

impl Built {
    fn new(snapshot: LibrarySnapshot) -> Self {
        let lists = [&snapshot.recently_added, &snapshot.audiobook_episodes, &snapshot.songs];
        Self {
            albums: Arc::new(music_albums(&snapshot.songs)),
            artists: Arc::new(music_artists(&snapshot.songs)),
            audiobooks: Arc::new(audiobooks(&snapshot.audiobook_episodes)),
            by_id: lists.into_iter().flatten().map(|song| (song.id.clone(), song.clone())).collect(),
            episode_ids: snapshot.audiobook_episodes.iter().map(|song| song.id.clone()).collect(),
            snapshot,
        }
    }
}

pub struct Library {
    pub client: MusicClient,
    pub session: Option<ServerSession>,
    built: Built,
    pub refreshing: bool,
    pub error: Option<String>,
    /// The server no longer takes this session's token.
    pub expired: bool,
    pub activity: AccountActivity,
    pub audiobook_progress: AudiobookProgressStore,
    /// Counts the changes, so what was worked out from a copy can tell that it's out of date.
    revision: u64,
    playlist_revision: u64,
    /// Hearts changed while a refresh is on its way: its answer may be from before them.
    new_favorites: HashMap<String, bool>,
    /// Hearts changed here on songs the library doesn't hold: from a folder, a playlist or a search.
    other_favorites: HashMap<String, bool>,
    refresh: Option<Task<()>>,
    playlist_writes: Arc<smol::lock::Mutex<()>>,
}

fn today() -> String {
    chrono::Local::now().format("%Y-%m-%d").to_string()
}

fn now_ms() -> i64 {
    chrono::Utc::now().timestamp_millis()
}

pub(crate) fn snapshot_file(session: &ServerSession) -> PathBuf {
    storage::path(&format!("library-{}.json", session.account_id()))
}

impl Library {
    pub fn new(cx: &mut Context<Self>) -> Self {
        let settings = settings(cx);
        let session = settings.session();
        let account = session.as_ref().map(ServerSession::account_id);
        Self {
            client: MusicClient::new(&settings.device_id),
            built: Built::default(),
            refreshing: session.is_some(),
            session,
            error: None,
            expired: false,
            activity: AccountActivity::load(account.as_deref()),
            audiobook_progress: AudiobookProgressStore::load(account.as_deref()),
            revision: 0,
            playlist_revision: 0,
            new_favorites: HashMap::new(),
            other_favorites: HashMap::new(),
            refresh: None,
            playlist_writes: Default::default(),
        }
    }

    /// Shows the saved library, then fetches the current one; keeps the daily picks daily.
    pub fn start(&mut self, cx: &mut Context<Self>) {
        self.load_saved(cx);
        cx.spawn(async move |this, cx| {
            loop {
                cx.background_executor().timer(Duration::from_secs(60)).await;
                if this.update(cx, |this, cx| this.rotate_recommendations(cx)).is_err() {
                    return;
                }
            }
        })
        .detach();
    }

    fn load_saved(&mut self, cx: &mut Context<Self>) {
        let Some(session) = self.session.clone() else { return };
        let (file, account) = (snapshot_file(&session), session.account_id());
        cx.spawn(async move |this, cx| {
            let saved = run(move || {
                let snapshot: LibrarySnapshot = storage::read_json(&file)?;
                let previous = LibrarySnapshot {
                    random_songs: snapshot.random_songs.clone(),
                    recommendation_day: snapshot.recommendation_day.clone(),
                    ..Default::default()
                };
                Some(Built::new(snapshot.with_daily_recommendations(&previous, &today(), &account)))
            })
            .await;
            let _ = this.update(cx, |this, cx| {
                if this.session.as_ref() != Some(&session) {
                    return;
                }
                if let Some(built) = saved.filter(|_| this.built.snapshot.saved_at == 0) {
                    this.publish(built, cx);
                }
                this.refresh(cx);
            });
        })
        .detach();
    }

    // ---- What the screens read ----

    pub fn songs(&self) -> &Vec<Song> {
        &self.built.snapshot.songs
    }

    pub fn snapshot(&self) -> &LibrarySnapshot {
        &self.built.snapshot
    }

    pub fn albums(&self) -> &Arc<Vec<Arc<MusicAlbum>>> {
        &self.built.albums
    }

    pub fn artists(&self) -> &Arc<Vec<Arc<MusicArtist>>> {
        &self.built.artists
    }

    pub fn audiobooks(&self) -> &Arc<Vec<Arc<Audiobook>>> {
        &self.built.audiobooks
    }

    pub fn is_empty(&self) -> bool {
        self.songs().is_empty() && self.built.snapshot.audiobook_episodes.is_empty()
    }

    pub fn song(&self, id: &str) -> Option<Song> {
        self.built.by_id.get(id).cloned()
    }

    /// The library's own version of a song knows best; one it doesn't hold goes by what was changed here.
    pub fn is_favorite(&self, song: &AudioItem) -> bool {
        match self.built.by_id.get(&song.id) {
            Some(known) => known.is_favorite(),
            None => self.other_favorites.get(&song.id).copied().unwrap_or_else(|| song.is_favorite()),
        }
    }

    pub fn playlists(&self) -> Vec<MusicPlaylist> {
        ordered_playlists(&self.built.snapshot.playlists, &self.activity.playlist_order)
    }

    pub fn playlist(&self, id: &str) -> Option<&MusicPlaylist> {
        self.built.snapshot.playlists.iter().find(|playlist| playlist.id == id)
    }

    /// An album by id, also one only 最近添加 knows yet.
    pub fn album(&self, id: &str) -> Option<Arc<MusicAlbum>> {
        self.built.albums.iter().find(|album| album.id == id).cloned().or_else(|| {
            music_albums(&self.built.snapshot.recently_added).into_iter().find(|album| album.id == id)
        })
    }

    pub fn recently_played(&self) -> Vec<Song> {
        recently_played(self.songs(), self.built.snapshot.play_history.as_ref().unwrap_or(&self.activity.played))
    }

    /// The service signed in with. Without an account nothing asks.
    pub fn source(&self) -> SourceKind {
        self.session.as_ref().map_or_else(Default::default, |session| session.kind)
    }

    pub fn capabilities(&self) -> Capabilities {
        let service = self.source().capabilities();
        Capabilities { folders: service.folders && self.built.snapshot.has_folders != Some(false), ..service }
    }

    /// What the server wants to see with a request for a cover.
    pub fn credential(&self) -> Option<Credential> {
        self.client.credential(self.session.as_ref()?)
    }

    pub fn is_audiobook_episode(&self, song: &AudioItem) -> bool {
        song.is_audiobook_audio() || self.built.episode_ids.contains(&song.id)
    }

    pub fn image_url(&self, song: &AudioItem, size: u32) -> Option<String> {
        match &song.netease {
            Some(track) => track.artwork_url(size),
            None => self.client.image_url(self.session.as_ref()?, song, size),
        }
    }

    pub fn playlist_image_url(&self, playlist: &MusicPlaylist, size: u32) -> Option<String> {
        self.client.playlist_image_url(self.session.as_ref()?, playlist, size)
    }

    // ---- Account ----

    pub fn sign_in(
        &mut self,
        kind: SourceKind,
        server: String,
        username: String,
        password: String,
        cx: &mut Context<Self>,
    ) -> Task<Result<(), String>> {
        let client = self.client.clone();
        cx.spawn(async move |this, cx| {
            let session = run(move || client.authenticate(kind, &server, &username, &password)).await.map_err(|error| error.to_string())?;
            let _ = this.update(cx, |this, cx| {
                update_settings(cx, |settings| settings.set_session(&session));
                this.switch_account(Some(session), cx);
                this.refreshing = true;
                this.load_saved(cx);
            });
            Ok(())
        })
    }

    pub fn sign_out(&mut self, cx: &mut Context<Self>) {
        update_settings(cx, |settings| settings.clear_session());
        if let Some(session) = self.session.clone() {
            let client = self.client.clone();
            // Not waited for: the server may be gone, or have dropped the login already.
            std::thread::spawn(move || {
                if let Err(error) = client.sign_out(&session) {
                    log::debug!("signing out on the server failed: {error}");
                }
            });
        }
        self.switch_account(None, cx);
    }

    fn switch_account(&mut self, session: Option<ServerSession>, cx: &mut Context<Self>) {
        let account = session.as_ref().map(ServerSession::account_id);
        self.refresh = None;
        self.refreshing = false;
        self.error = None;
        self.expired = false;
        self.built = Built::default();
        self.revision += 1;
        self.new_favorites.clear();
        self.other_favorites.clear();
        self.activity = AccountActivity::load(account.as_deref());
        self.audiobook_progress = AudiobookProgressStore::load(account.as_deref());
        self.session = session;
        cx.emit(LibraryEvent::AccountChanged);
        cx.notify();
    }

    pub fn session_expired(&mut self, cx: &mut Context<Self>) {
        self.expired = true;
        self.refreshing = false;
        cx.notify();
    }

    pub fn dismiss_expired(&mut self, cx: &mut Context<Self>) {
        self.expired = false;
        cx.notify();
    }

    // ---- Refreshing ----

    pub fn refresh(&mut self, cx: &mut Context<Self>) {
        let Some(session) = self.session.clone() else { return };
        if self.refresh.is_some() {
            return;
        }
        self.refreshing = true;
        self.error = None;
        cx.notify();
        self.new_favorites.clear();
        let (client, playlist_revision) = (self.client.clone(), self.playlist_revision);
        self.refresh = Some(cx.spawn(async move |this, cx| {
            let fetching = session.clone();
            let content = run(move || client.library_content(&fetching)).await;
            let account = session.account_id();
            let result = loop {
                let mut content = match &content {
                    Ok(content) => content.clone(),
                    Err(error) => break Err(error.clone()),
                };
                let read = this.read_with(cx, |this, _| {
                    (this.built.snapshot.clone(), this.new_favorites.clone(), this.revision, this.playlist_revision != playlist_revision)
                });
                let Ok((previous, favorites, revision, playlists_changed)) = read else { return };
                if playlists_changed {
                    content.playlists = None;
                }
                let account = account.clone();
                let built = run(move || build(content, previous, &favorites, &account)).await;
                // Something changed while it was grouped: publishing this would undo that.
                if this.read_with(cx, |this, _| this.revision == revision).unwrap_or(true) {
                    break Ok(built);
                }
            };
            let _ = this.update(cx, |this, cx| {
                this.refresh = None;
                this.refreshing = false;
                match result {
                    Ok(built) => {
                        this.publish(built, cx);
                        this.save();
                    }
                    Err(ServerError::Unauthorized) => this.expired = true,
                    Err(error) => this.error = Some(error.to_string()),
                }
                cx.notify();
            });
        }));
    }

    fn publish(&mut self, built: Built, cx: &mut Context<Self>) {
        self.built = built;
        self.revision += 1;
        cx.emit(LibraryEvent::SongsChanged);
        cx.notify();
    }

    fn save(&self) {
        if let Some(session) = &self.session {
            storage::write_json(snapshot_file(session), self.built.snapshot.clone());
        }
    }

    fn rotate_recommendations(&mut self, cx: &mut Context<Self>) {
        let day = today();
        let snapshot = &self.built.snapshot;
        if snapshot.songs.is_empty() || snapshot.recommendation_day.as_deref() == Some(&day) {
            return;
        }
        let Some(session) = &self.session else { return };
        self.built.snapshot = snapshot.clone().with_daily_recommendations(&Default::default(), &day, &session.account_id());
        self.revision += 1;
        self.save();
        cx.notify();
    }

    // ---- Requests the screens make ----

    /// Runs a request for the signed-in account off the UI thread. An expired login is noticed here.
    pub fn request<T: Send + 'static>(
        &self,
        cx: &mut Context<Self>,
        work: impl FnOnce(&MusicClient, &ServerSession) -> Result<T, ServerError> + Send + 'static,
    ) -> Task<Result<T, String>> {
        let (client, session) = (self.client.clone(), self.session.clone());
        cx.spawn(async move |this, cx| {
            let Some(session) = session else { return Err(ServerError::Unauthorized.to_string()) };
            let asked_as = session.clone();
            let result = run(move || work(&client, &session)).await;
            this.update(cx, |this, cx| {
                if this.session.as_ref() != Some(&asked_as) {
                    return Err("账号已切换".to_string());
                }
                if matches!(result, Err(ServerError::Unauthorized)) {
                    this.session_expired(cx);
                }
                result.map_err(|error| error.to_string())
            })
            .unwrap_or_else(|_| Err("已退出".into()))
        })
    }

    /// Like `request`, one at a time: two edits of the same playlist would undo each other.
    fn write<T: Send + 'static>(
        &self,
        cx: &mut Context<Self>,
        work: impl FnOnce(&MusicClient, &ServerSession) -> Result<T, ServerError> + Send + 'static,
    ) -> Task<Result<T, String>> {
        let gate = self.playlist_writes.clone();
        self.request(cx, move |client, session| {
            let _turn = smol::block_on(gate.lock());
            work(client, session)
        })
    }

    /// Sees a change through even when whoever asked is gone (a dialog closed, a page left): what the
    /// server did must reach the lists here too.
    fn see_through<T: 'static>(
        cx: &mut Context<Self>,
        work: impl AsyncFnOnce(WeakEntity<Self>, &mut AsyncApp) -> Result<T, String> + 'static,
    ) -> Task<Result<T, String>> {
        let (done, result) = futures::channel::oneshot::channel();
        cx.spawn(async move |this, cx| {
            let _ = done.send(work(this, cx).await);
        })
        .detach();
        cx.spawn(async move |_, _| result.await.unwrap_or_else(|_| Err("已退出".into())))
    }

    /// Flips the favorite on the server, then in every list that holds the song. Should some fail, the
    /// ones that were done show all the same.
    pub fn set_favorite(&mut self, songs: Vec<Song>, favorite: bool, cx: &mut Context<Self>) -> Task<Result<(), String>> {
        let ids: Vec<String> = songs.iter().map(|song| song.id.clone()).collect();
        let session = self.session.clone();
        let request = self.request(cx, move |client, session| Ok(client.set_favorites(session, &ids, favorite)));
        Self::see_through(cx, async move |this, cx| {
            let (done, problem) = request.await?;
            let changes: HashMap<String, bool> = done.into_iter().map(|id| (id, favorite)).collect();
            let _ = this.update(cx, |this, cx| {
                if this.refresh.is_some() {
                    this.new_favorites.extend(changes.clone());
                }
                let unknown = changes.iter().filter(|(id, _)| !this.built.by_id.contains_key(*id));
                this.other_favorites.extend(unknown.map(|(id, favorite)| (id.clone(), *favorite)));
                if problem == Some(ServerError::Unauthorized) {
                    this.session_expired(cx);
                }
                cx.notify();
            });
            while !changes.is_empty() {
                let read = this.read_with(cx, |this, _| (this.built.snapshot.clone(), this.revision, this.session == session));
                let Ok((mut snapshot, revision, true)) = read else { break };
                // Regrouping a big library takes a moment, so it's done off the UI thread too.
                let marks = changes.clone();
                let built = run(move || {
                    mark_favorites(&mut snapshot, &marks);
                    Built::new(snapshot)
                })
                .await;
                let published = this.update(cx, |this, cx| {
                    // Something else changed meanwhile: publishing this would undo that.
                    if this.revision != revision {
                        return false;
                    }
                    this.publish(built, cx);
                    this.save();
                    true
                });
                if published.unwrap_or(true) {
                    break;
                }
            }
            problem.map_or(Ok(()), |error| Err(error.to_string()))
        })
    }

    pub fn playlist_entries(&self, id: String, cx: &mut Context<Self>) -> Task<Result<Vec<Song>, String>> {
        self.request(cx, move |client, session| Ok(client.playlist_entries(session, &id)?.into_iter().map(Arc::new).collect()))
    }

    /// With it, whether the songs made it into the playlist.
    pub fn create_playlist(
        &mut self,
        name: String,
        songs: Vec<String>,
        cx: &mut Context<Self>,
    ) -> Task<Result<(MusicPlaylist, bool), String>> {
        let request = self.write(cx, move |client, session| client.create_filled_playlist(session, &name, &songs));
        Self::see_through(cx, async move |this, cx| {
            let (playlist, filled) = request.await?;
            let added = playlist.clone();
            let _ = this.update(cx, |this, cx| this.change_playlists(cx, |playlists| playlists.push(added)));
            Ok((playlist, filled))
        })
    }

    pub fn rename_playlist(&mut self, id: String, name: String, cx: &mut Context<Self>) -> Task<Result<(), String>> {
        let (playlist, new_name) = (id.clone(), name.trim().to_string());
        let request = self.write(cx, move |client, session| client.rename_playlist(session, &id, &name));
        Self::see_through(cx, async move |this, cx| {
            request.await?;
            let _ = this.update(cx, |this, cx| {
                this.change_playlist(&playlist, cx, |playlist| playlist.name = new_name);
            });
            Ok(())
        })
    }

    pub fn delete_playlist(&mut self, id: String, cx: &mut Context<Self>) -> Task<Result<(), String>> {
        let playlist = id.clone();
        let request = self.write(cx, move |client, session| client.delete_playlist(session, &id));
        Self::see_through(cx, async move |this, cx| {
            request.await?;
            let _ = this.update(cx, |this, cx| {
                this.change_playlists(cx, |playlists| playlists.retain(|other| other.id != playlist));
                let order = this.activity.playlist_order.iter().filter(|id| **id != playlist).cloned().collect();
                this.activity.set_playlist_order(order);
            });
            Ok(())
        })
    }

    pub fn replace_playlist_songs(&mut self, id: String, expected: Vec<String>, songs: Vec<String>, cx: &mut Context<Self>) -> Task<Result<(), String>> {
        let (playlist, count) = (id.clone(), songs.len());
        let request = self.write(cx, move |client, session| client.replace_playlist_songs(session, &id, &expected, &songs));
        Self::see_through(cx, async move |this, cx| {
            request.await?;
            let _ = this.update(cx, |this, cx| {
                this.change_playlist(&playlist, cx, |playlist| playlist.song_count = Some(count));
            });
            Ok(())
        })
    }

    /// Adds the songs a playlist doesn't have yet; says how many that were.
    pub fn append_to_playlist(&mut self, id: String, songs: Vec<String>, cx: &mut Context<Self>) -> Task<Result<usize, String>> {
        let playlist = id.clone();
        let request = self.write(cx, move |client, session| {
            let existing: Vec<String> = client.playlist_entries(session, &id)?.into_iter().map(|item| item.id).collect();
            let mut seen: HashSet<String> = existing.iter().cloned().collect();
            let added: Vec<String> = songs.into_iter().filter(|song| seen.insert(song.clone())).collect();
            let replacement: Vec<String> = existing.iter().cloned().chain(added.iter().cloned()).collect();
            client.replace_playlist_songs(session, &id, &existing, &replacement)?;
            Ok((added.len(), replacement.len()))
        });
        Self::see_through(cx, async move |this, cx| {
            let (added, count) = request.await?;
            let _ = this.update(cx, |this, cx| {
                this.change_playlist(&playlist, cx, |playlist| playlist.song_count = Some(count));
            });
            Ok(added)
        })
    }

    pub fn move_playlist(&mut self, id: &str, before: Option<&str>, cx: &mut Context<Self>) {
        let mut order: Vec<String> = self.playlists().into_iter().map(|playlist| playlist.id).filter(|other| other != id).collect();
        let at = before.and_then(|before| order.iter().position(|other| other == before)).unwrap_or(order.len());
        order.insert(at, id.to_string());
        self.activity.set_playlist_order(order);
        cx.notify();
    }

    fn change_playlist(&mut self, id: &str, cx: &mut Context<Self>, change: impl FnOnce(&mut MusicPlaylist)) {
        self.change_playlists(cx, |playlists| {
            if let Some(playlist) = playlists.iter_mut().find(|playlist| playlist.id == id) {
                change(playlist);
            }
        });
    }

    fn change_playlists(&mut self, cx: &mut Context<Self>, change: impl FnOnce(&mut Vec<MusicPlaylist>)) {
        self.revision += 1;
        self.playlist_revision += 1;
        change(&mut self.built.snapshot.playlists);
        self.save();
        cx.notify();
    }

    // ---- What playing leaves behind ----

    pub fn record_music(&mut self, song: &AudioItem, cx: &mut Context<Self>) {
        if song.netease.is_none() && !self.is_audiobook_episode(song) {
            self.activity.record_playback(&song.id);
            // The server hears of it too; until the next refresh its list is kept up here.
            if let Some(history) = &mut self.built.snapshot.play_history {
                history.retain(|id| *id != song.id);
                history.insert(0, song.id.clone());
                self.revision += 1;
            }
            cx.notify();
        }
    }

    pub fn record_audiobook(&mut self, song: &AudioItem, position_ms: i64, duration_ms: i64, ended: bool, cx: &mut Context<Self>) {
        if self.is_audiobook_episode(song) {
            self.audiobook_progress.record(&song.id, EpisodeProgress::from_playback(position_ms, duration_ms, ended, now_ms()));
            cx.notify();
        }
    }
}

/// Sets the hearts in every list that holds the songs.
fn mark_favorites(snapshot: &mut LibrarySnapshot, favorites: &HashMap<String, bool>) {
    if favorites.is_empty() {
        return;
    }
    for list in [&mut snapshot.songs, &mut snapshot.audiobook_episodes, &mut snapshot.random_songs, &mut snapshot.recently_added] {
        for song in list.iter_mut() {
            if let Some(favorite) = favorites.get(&song.id) {
                *song = Arc::new(song.with_favorite(*favorite));
            }
        }
    }
}

/// The library as the server now has it. What it couldn't be asked for stays as it was.
fn build(content: LibraryContent, previous: LibrarySnapshot, favorites: &HashMap<String, bool>, account: &str) -> Built {
    let mut snapshot = LibrarySnapshot {
        songs: content.songs,
        audiobook_episodes: content.audiobook_episodes.unwrap_or_else(|| previous.audiobook_episodes.clone()),
        playlists: content.playlists.unwrap_or_else(|| previous.playlists.clone()),
        recently_added: content.recently_added.unwrap_or_else(|| previous.recently_added.clone()),
        play_history: content.play_history.or_else(|| previous.play_history.clone()),
        has_folders: content.has_folders.or(previous.has_folders),
        saved_at: now_ms(),
        ..Default::default()
    };
    mark_favorites(&mut snapshot, favorites);
    Built::new(snapshot.with_daily_recommendations(&previous, &today(), account))
}

#[cfg(test)]
mod tests {
    // By name: gpui has a `test` macro of its own.
    use super::{Arc, AudioItem, HashMap, LibraryContent, LibrarySnapshot, MusicPlaylist, Song, build};

    fn song(id: &str) -> Song {
        Arc::new(AudioItem { id: id.into(), name: id.into(), kind: Some("Audio".into()), ..Default::default() })
    }

    #[test]
    fn a_refresh_keeps_what_it_couldnt_fetch_and_the_hearts_changed_meanwhile() {
        let playlist = MusicPlaylist { id: "p".into(), name: "p".into(), song_count: None, image_tag: None };
        let previous = LibrarySnapshot {
            songs: vec![song("1")],
            audiobook_episodes: vec![song("book")],
            playlists: vec![playlist],
            recently_added: vec![song("2")],
            play_history: Some(vec!["2".into()]),
            has_folders: Some(false),
            ..Default::default()
        };
        let content = LibraryContent {
            songs: vec![song("1"), song("2")],
            audiobook_episodes: None,
            playlists: None,
            recently_added: None,
            play_history: None,
            has_folders: None,
        };
        let favorites = HashMap::from([("2".to_string(), true), ("book".to_string(), true)]);
        let built = build(content.clone(), previous.clone(), &favorites, "account");
        assert_eq!((built.snapshot.songs.len(), built.snapshot.playlists.len(), built.audiobooks.len()), (2, 1, 1));
        assert_eq!((built.snapshot.play_history.as_deref(), built.snapshot.has_folders), (Some(&["2".to_string()][..]), Some(false)));
        let liked = |id: &str| built.by_id[id].is_favorite();
        assert!(liked("2") && liked("book") && !liked("1"));
        assert!(built.snapshot.recently_added[0].is_favorite() && built.audiobooks[0].episodes[0].is_favorite());
        assert!(built.artists[0].songs.iter().any(|song| song.id == "2" && song.is_favorite()));
        // Nothing there is an answer too.
        let empty = LibraryContent { audiobook_episodes: Some(Vec::new()), playlists: Some(Vec::new()), recently_added: Some(Vec::new()), ..content };
        let built = build(empty, previous, &HashMap::new(), "account");
        assert!(built.snapshot.playlists.is_empty() && built.audiobooks.is_empty() && built.snapshot.recently_added.is_empty());
    }
}
