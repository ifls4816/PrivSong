//! The NetEase Cloud Music account and its recommendation lists. Separate from the music server's
//! account: it has its own QR login and stays signed in when that connection changes.

use super::app;
use crate::data::http::run;
use crate::data::models::Song;
use crate::data::storage;
use crate::netease::client::{Context as Client, LoginStatus};
use crate::netease::matcher::{LibraryMatcher, NeteaseSongList};
use crate::netease::models::*;
use crate::platform::secret;
use gpui_kit::*;
use serde::{Deserialize, Serialize};
use std::collections::{HashMap, HashSet};
use std::sync::{Arc, Mutex};

#[derive(Clone, Default)]
pub struct SourceState {
    pub songs: Vec<Song>,
    pub loading: bool,
    pub loaded: bool,
    pub error: Option<String>,
    /// The update period the list was loaded in.
    period: Option<String>,
}

#[derive(Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
struct Saved {
    credentials_sealed: Option<String>,
    device: Option<NeteaseDevice>,
    profile: Option<NeteaseProfile>,
    /// From the library, that is. The name is from when that could only be Emby's.
    vip_likes_from_emby: bool,
}

impl Saved {
    fn save(&self) {
        storage::write_json(storage::path("netease.json"), self.clone());
    }
}

pub struct Netease {
    saved: Saved,
    credentials: Option<NeteaseCredentials>,
    device: Arc<NeteaseDevice>,
    sources: HashMap<NeteaseSource, SourceState>,
    /// Song IDs in the account's 我喜欢的音乐, with the likes made here applied. None until loaded.
    liked_ids: Option<HashSet<String>>,
    /// Likes and unlikes made here this session: they win over lists fetched earlier.
    like_changes: HashMap<String, bool>,
    liked_here: HashMap<String, Song>,
    pending_likes: HashSet<String>,
    loading_liked_ids: bool,
    /// Songs whose stream NetEase only gave as a preview clip.
    trial_ids: HashSet<String>,
    /// 我喜欢的 as it shows: with VIP songs swapped for library songs when the switch is on.
    likes: NeteaseSongList,
    matcher: Option<Arc<LibraryMatcher>>,
    matching: Option<Task<()>>,
    /// Changes on sign-in and sign-out, so results for the previous account are dropped.
    pub(crate) generation: u64,
    pub(crate) login_notice: Option<(u64, String)>,
    notice_sent: bool,
    /// The account's user id once known, shared by the requests that need it.
    user_id: Arc<Mutex<Option<i64>>>,
}

fn now_ms() -> i64 {
    chrono::Utc::now().timestamp_millis()
}

/// Asks for the account only once, whichever request needs it first.
fn user_id(known: &Mutex<Option<i64>>, client: &Client) -> Result<i64, NeteaseError> {
    let mut known = known.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
    if let Some(id) = *known {
        return Ok(id);
    }
    let id = client.account()?.user_id;
    *known = Some(id);
    Ok(id)
}

impl Netease {
    pub fn new(_: &mut Context<Self>) -> Self {
        let mut saved: Saved = storage::read_json(&storage::path("netease.json")).unwrap_or_default();
        let device = saved.device.clone().unwrap_or_else(|| {
            let device = NeteaseDevice::generate(now_ms());
            saved.device = Some(device.clone());
            saved.save();
            device
        });
        let credentials: Option<NeteaseCredentials> = saved
            .credentials_sealed
            .as_deref()
            .and_then(secret::open)
            .and_then(|text| serde_json::from_str(&text).ok())
            .filter(|credentials: &NeteaseCredentials| credentials.music_u().is_some());
        let known = saved.profile.as_ref().filter(|_| credentials.is_some()).map(|profile| profile.user_id);
        Self {
            saved,
            credentials,
            device: Arc::new(device),
            sources: HashMap::new(),
            liked_ids: None,
            like_changes: HashMap::new(),
            liked_here: HashMap::new(),
            pending_likes: HashSet::new(),
            loading_liked_ids: false,
            trial_ids: HashSet::new(),
            likes: NeteaseSongList::default(),
            matcher: None,
            matching: None,
            generation: 0,
            login_notice: None,
            notice_sent: false,
            user_id: Arc::new(Mutex::new(known)),
        }
    }

    pub fn is_signed_in(&self) -> bool {
        self.credentials.is_some()
    }

    pub fn profile(&self) -> Option<&NeteaseProfile> {
        self.saved.profile.as_ref().filter(|_| self.is_signed_in())
    }

    pub fn nickname(&self) -> String {
        self.profile().map_or_else(|| "云音乐用户".into(), |profile| profile.nickname.clone())
    }

    pub fn source(&self, source: NeteaseSource) -> SourceState {
        self.sources.get(&source).cloned().unwrap_or_default()
    }

    /// How a source's list shows and plays.
    pub fn list(&self, source: NeteaseSource) -> NeteaseSongList {
        match source {
            NeteaseSource::Likes => self.likes.clone(),
            source => NeteaseSongList::plain(self.source(source).songs),
        }
    }

    pub fn is_trial(&self, song_id: &str) -> bool {
        self.trial_ids.contains(song_id)
    }

    /// Signed in, what requests are made with.
    pub fn context(&self) -> Option<Client> {
        Some(Client { credentials: self.credentials.clone()?, device: self.device.clone() })
    }

    // ---- Login ----

    /// Login requests go out before there's an account.
    pub fn login_context(&self) -> Client {
        Client { credentials: Default::default(), device: self.device.clone() }
    }

    pub fn complete_sign_in(&mut self, credentials: NeteaseCredentials, cx: &mut Context<Self>) {
        self.reset_account();
        self.saved.credentials_sealed = serde_json::to_string(&credentials).ok().and_then(|text| secret::seal(&text));
        self.saved.save();
        self.credentials = Some(credentials);
        self.load_profile(cx);
        self.load_all_if_needed(cx);
        cx.notify();
    }

    pub fn sign_out(&mut self, cx: &mut Context<Self>) {
        self.saved.credentials_sealed = None;
        self.credentials = None;
        self.reset_account();
        self.saved.save();
        cx.notify();
    }

    fn reset_account(&mut self) {
        self.generation += 1;
        self.login_notice = None;
        self.notice_sent = false;
        self.saved.profile = None;
        self.sources.clear();
        self.liked_ids = None;
        self.like_changes.clear();
        self.liked_here.clear();
        self.pending_likes.clear();
        self.loading_liked_ids = false;
        self.trial_ids.clear();
        self.likes = NeteaseSongList::default();
        self.user_id = Default::default();
    }

    /// Runs a request for the account off the UI thread. A login NetEase no longer takes signs out;
    /// answers for an earlier account are dropped.
    fn request<T: Send + 'static>(
        &mut self,
        cx: &mut Context<Self>,
        work: impl FnOnce(Client, &Mutex<Option<i64>>) -> Result<T, NeteaseError> + Send + 'static,
        done: impl FnOnce(&mut Self, Result<T, NeteaseError>, &mut Context<Self>) + 'static,
    ) {
        let Some(client) = self.context() else { return };
        let (generation, known) = (self.generation, self.user_id.clone());
        cx.spawn(async move |this, cx| {
            let result = run(move || work(client, &known)).await;
            let _ = this.update(cx, |this, cx| {
                if this.generation != generation {
                    return;
                }
                if !this.notice_sent
                    && let Err(error @ (NeteaseError::AccountUnavailable | NeteaseError::MissingLikes)) = &result
                {
                    this.notice_sent = true;
                    this.login_notice = Some((generation, error.to_string()));
                }
                let ended = matches!(result, Err(NeteaseError::NotSignedIn));
                done(this, result, cx);
                if ended {
                    this.expired(cx);
                }
                cx.notify();
            });
        })
        .detach();
    }

    pub fn expired(&mut self, cx: &mut Context<Self>) {
        if self.is_signed_in() {
            self.sign_out(cx);
            self.login_notice = Some((self.generation, NeteaseError::NotSignedIn.to_string()));
        }
    }

    pub fn load_profile(&mut self, cx: &mut Context<Self>) {
        self.request(
            cx,
            |client, known| {
                let profile = client.account()?;
                *known.lock().unwrap_or_else(|poisoned| poisoned.into_inner()) = Some(profile.user_id);
                Ok(profile)
            },
            |this, profile, _| {
                if let Ok(profile) = profile {
                    this.saved.profile = Some(profile);
                    this.saved.save();
                }
            },
        );
    }

    // ---- Lists ----

    pub fn load_all_if_needed(&mut self, cx: &mut Context<Self>) {
        for source in NeteaseSource::ALL {
            let state = self.source(source);
            if !state.loading && !(state.loaded && state.period == source.refresh_period(now_ms())) {
                self.refresh(source, cx);
            }
        }
    }

    pub fn refresh_all(&mut self, cx: &mut Context<Self>) {
        NeteaseSource::ALL.into_iter().for_each(|source| self.refresh(source, cx));
    }

    pub fn refresh(&mut self, source: NeteaseSource, cx: &mut Context<Self>) {
        if !self.is_signed_in() || self.source(source).loading {
            return;
        }
        if source == NeteaseSource::Likes {
            self.notice_sent = false;
        }
        // Taken before the request, so a list fetched just before an update isn't kept past it.
        let period = source.refresh_period(now_ms());
        let state = self.sources.entry(source).or_default();
        state.loading = true;
        state.error = None;
        cx.notify();
        self.request(
            cx,
            move |client, known| client.songs(source, || {
                let id = client.account()?.user_id;
                *known.lock().unwrap_or_else(|poisoned| poisoned.into_inner()) = Some(id);
                Ok(id)
            }),
            move |this, songs, cx| {
                let failed = match songs {
                    Ok(mut songs) => {
                        if source == NeteaseSource::Likes {
                            this.login_notice = None;
                            this.notice_sent = false;
                            songs = this.with_like_changes(songs);
                            this.liked_ids = Some(songs.iter().filter_map(|song| Some(song.netease.as_ref()?.song_id.clone())).collect());
                        }
                        this.sources.insert(source, SourceState { songs, loaded: true, period, ..Default::default() });
                        false
                    }
                    Err(error) => {
                        let state = this.sources.entry(source).or_default();
                        state.loading = false;
                        state.error = Some(error.to_string());
                        true
                    }
                };
                if source == NeteaseSource::Likes {
                    this.resolve_likes(cx);
                }
                if source != NeteaseSource::Likes || failed {
                    this.load_liked_ids_if_needed(cx);
                }
            },
        );
    }

    // ---- Likes ----

    pub fn is_liked(&self, song: &Song) -> bool {
        let Some(track) = &song.netease else { return false };
        let known = || self.liked_ids.as_ref().is_some_and(|ids| ids.contains(&track.song_id));
        self.like_changes.get(&track.song_id).copied().unwrap_or_else(known)
    }

    /// The liked IDs the hearts on 每日推荐 and 私人雷达 need; loading 我喜欢的 brings them too.
    fn load_liked_ids_if_needed(&mut self, cx: &mut Context<Self>) {
        if self.liked_ids.is_some() || self.source(NeteaseSource::Likes).loading || self.loading_liked_ids {
            return;
        }
        self.loading_liked_ids = true;
        self.request(
            cx,
            |client, known| client.liked_song_ids(user_id(known, &client)?),
            |this, ids, _| {
                this.loading_liked_ids = false;
                if let Ok(ids) = ids {
                    this.liked_ids = Some(ids);
                }
            },
        );
    }

    /// Likes or unlikes on NetEase. The lists change at once and go back should NetEase refuse.
    pub fn toggle_like(&mut self, song: &Song, cx: &mut Context<Self>) {
        let Some(track) = &song.netease else { return };
        if !self.is_signed_in() {
            return super::toast(cx, "请先登录云音乐。");
        }
        let id = track.song_id.clone();
        if !self.pending_likes.insert(id.clone()) {
            return;
        }
        let liked = !self.is_liked(song);
        let before = self.like_changes.get(&id).copied();
        let old_place = self.source(NeteaseSource::Likes).songs.iter().position(|other| other.id == song.id);
        let listed = with_source(song, NeteaseSource::Likes);
        if liked {
            self.liked_here.insert(id.clone(), listed.clone());
        }
        self.like_changes.insert(id.clone(), liked);
        self.place_like(&listed, liked.then_some(0));
        self.resolve_likes(cx);
        cx.notify();
        let asked = id.clone();
        self.request(
            cx,
            move |client, known| client.set_liked(liked, &asked, user_id(known, &client)?),
            move |this, result, cx| {
                this.pending_likes.remove(&id);
                if let Err(error) = result {
                    // Takes back this song's change only; likes made meanwhile stay.
                    match before {
                        Some(before) => this.like_changes.insert(id, before),
                        None => this.like_changes.remove(&id),
                    };
                    this.place_like(&listed, old_place);
                    this.resolve_likes(cx);
                    super::toast(cx, error.to_string());
                }
            },
        );
    }

    /// Lists the song in 我喜欢的 at `place`, or takes it out.
    fn place_like(&mut self, song: &Song, place: Option<usize>) {
        let Some(state) = self.sources.get_mut(&NeteaseSource::Likes).filter(|state| state.loaded) else { return };
        state.songs.retain(|other| other.id != song.id);
        if let Some(at) = place {
            state.songs.insert(at.min(state.songs.len()), song.clone());
        }
    }

    /// A 我喜欢的 list fetched before likes made here: those likes go on top, unlikes come out.
    fn with_like_changes(&self, songs: Vec<Song>) -> Vec<Song> {
        let id = |song: &Song| song.netease.as_ref().map(|track| track.song_id.clone()).unwrap_or_default();
        let listed: HashSet<String> = songs.iter().map(id).collect();
        let added = self.like_changes.iter().filter(|(id, liked)| **liked && !listed.contains(*id));
        let added = added.filter_map(|(id, _)| self.liked_here.get(id).cloned());
        added.chain(songs.iter().filter(|song| self.like_changes.get(&id(song)) != Some(&false)).cloned()).collect()
    }

    // ---- 「VIP 歌曲用 Emby 音源」 ----

    pub fn plays_vip_from_library(&self) -> bool {
        self.saved.vip_likes_from_emby
    }

    pub fn set_plays_vip_from_library(&mut self, on: bool, cx: &mut Context<Self>) {
        self.saved.vip_likes_from_emby = on;
        self.saved.save();
        self.library_changed(cx);
    }

    /// The library the switch matches against changed: match again, off the UI thread.
    pub fn library_changed(&mut self, cx: &mut Context<Self>) {
        self.matcher = None;
        self.matching = None;
        if self.plays_vip_from_library() {
            let songs = app(cx).library.read(cx).songs().clone();
            self.matching = Some(cx.spawn(async move |this, cx| {
                let matcher = run(move || LibraryMatcher::new(&songs)).await;
                let _ = this.update(cx, |this, cx| {
                    this.matcher = Some(Arc::new(matcher));
                    this.resolve_likes(cx);
                });
            }));
        }
        self.resolve_likes(cx);
    }

    fn resolve_likes(&mut self, cx: &mut Context<Self>) {
        let songs = self.source(NeteaseSource::Likes).songs;
        self.likes = match (&self.matcher, self.plays_vip_from_library()) {
            (_, false) => NeteaseSongList::plain(songs),
            (Some(matcher), true) => matcher.resolve(&songs),
            (None, true) => NeteaseSongList::resolving(&songs, |_| None),
        };
        cx.notify();
    }

    // ---- Playback ----

    pub fn set_trial(&mut self, song_id: &str, trial: bool, cx: &mut Context<Self>) {
        let changed = if trial { self.trial_ids.insert(song_id.to_string()) } else { self.trial_ids.remove(song_id) };
        if changed {
            cx.notify();
        }
    }
}

/// One attempt at a QR login: the code to show, and what NetEase says about it.
pub struct QrLogin {
    pub url: Option<String>,
    pub status: Option<LoginStatus>,
    pub error: Option<String>,
    /// The connection dropped; the code stays valid.
    pub note: Option<String>,
    task: Option<Task<()>>,
}

impl QrLogin {
    pub fn new(cx: &mut Context<Self>) -> Self {
        let mut login = Self { url: None, status: None, error: None, note: None, task: None };
        login.restart(cx);
        login
    }

    /// A fresh code, asked about every 2 s until it's confirmed or expires.
    pub fn restart(&mut self, cx: &mut Context<Self>) {
        (self.url, self.status, self.error, self.note) = (None, None, None, None);
        cx.notify();
        let client = app(cx).netease.read(cx).login_context();
        self.task = Some(cx.spawn(async move |this, cx| {
            let asking = client.clone();
            let key = match run(move || asking.login_qr_key()).await {
                Ok(key) => key,
                Err(error) => {
                    let _ = this.update(cx, |this, cx| {
                        this.error = Some(error.to_string());
                        cx.notify();
                    });
                    return;
                }
            };
            let url = format!("https://music.163.com/login?codekey={key}");
            let _ = this.update(cx, |this, cx| {
                this.url = Some(url);
                this.status = Some(LoginStatus::WaitingForScan);
                cx.notify();
            });
            loop {
                cx.background_executor().timer(std::time::Duration::from_secs(2)).await;
                let (asking, code) = (client.clone(), key.clone());
                let answer = run(move || asking.check_login_qr(&code)).await;
                let go_on = this.update(cx, |this, cx| {
                    cx.notify();
                    this.note = None;
                    match answer {
                        Ok(LoginStatus::SignedIn(credentials)) => {
                            app(cx).netease.clone().update(cx, |netease, cx| netease.complete_sign_in(credentials, cx));
                            false
                        }
                        Ok(status) => {
                            let waiting = status != LoginStatus::Expired;
                            this.status = Some(status);
                            waiting
                        }
                        Err(NeteaseError::Network(_)) => {
                            this.note = Some("网络连接中断，正在重试…".into());
                            true
                        }
                        Err(error) => {
                            this.error = Some(error.to_string());
                            false
                        }
                    }
                });
                if !go_on.unwrap_or(false) {
                    return;
                }
            }
        }));
    }
}
