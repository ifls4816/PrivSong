//! What plays: the queue, opening each song's stream, moving on when one fails or ends, and
//! telling the server, Windows and the saved queue about it. The counterpart of the iOS
//! PlayerController and the Android PlaybackService.
//!
//! - Each song of the library has a list of streams (`MusicClient::stream_candidates`); one that
//!   fails moves on to the next, from where it stopped.
//! - NetEase songs get their stream when they're about to play: the URLs expire.
//! - About 20 s before a song ends the next is opened and queued in the engine, so the two run
//!   together without a gap.

use super::library::{Library, LibraryEvent};
use super::netease::Netease;
use super::{artwork, observe_settings, settings, toast, update_settings};
use crate::data::fnos::TranscodeLease;
use crate::data::http::run;
use crate::data::models::*;
use crate::data::source::{MusicClient, ServerError, StreamUrl, new_play_session_id};
use crate::data::storage;
use crate::netease::client::Context as NeteaseClient;
use crate::netease::models::{NeteaseError, NeteasePlayback};
use crate::player::stream::Trouble;
use crate::player::engine::{Engine, EngineEvent, Transport, file_item, has_output, hls_item};
use crate::player::queue::{Queue, RepeatMode, SavedQueue};
use futures::StreamExt;
use futures::channel::mpsc::{UnboundedSender, unbounded};
use gpui_kit::*;
use std::path::PathBuf;
use std::sync::LazyLock;
use std::sync::mpsc::{Sender, channel};
use std::time::{Duration, Instant};
use windows::Media::Playback::{MediaPlaybackItem, MediaPlaybackState};
use windows::Networking::Connectivity::{NetworkInformation, NetworkStatusChangedEventHandler};

/// The next song is opened once the current one has this long left.
const PRELOAD_LEAD_MS: i64 = 20_000;
/// With less left than this it couldn't be ready in time.
const PRELOAD_MINIMUM_MS: i64 = 2_000;
/// Waiting for data longer than this means the connection is gone, not slow.
const STALL_LIMIT: Duration = Duration::from_secs(8);
/// How long after a seek the engine may still go back on it.
const SEEK_SETTLES: Duration = Duration::from_millis(600);
const TICK: Duration = Duration::from_millis(200);

/// Where the song is. Apart from `Player`, so its many changes redraw only what shows them.
#[derive(Default)]
pub struct Clock {
    pub position_ms: i64,
    pub duration_ms: i64,
}

/// How a song is streamed: its candidates, and which one is in use.
#[derive(Clone)]
struct Plan {
    song: Song,
    play_session_id: String,
    streams: Vec<StreamUrl>,
    at: usize,
}

impl Plan {
    fn stream(&self) -> Option<&StreamUrl> {
        self.streams.get(self.at)
    }

    fn is_transcode(&self) -> bool {
        self.stream().is_some_and(|stream| stream.transcode.is_some())
    }
}

struct Active {
    plan: Plan,
    item: MediaPlaybackItem,
    opened: bool,
    _lease: Option<TranscodeLease>,
}

/// The song after this one, opened ahead of time.
struct Prepared {
    key: u64,
    plan: Plan,
    /// None while opening, or when that failed: the song then starts the usual way.
    item: Option<MediaPlaybackItem>,
    lease: Option<TranscodeLease>,
}

/// A seek the engine may not have caught up with.
struct Seeking {
    target: i64,
    since: Instant,
    repeats: u32,
}

impl Seeking {
    fn to(target: i64) -> Self {
        Self { target, since: Instant::now(), repeats: 0 }
    }
}

enum OpenError {
    /// Nothing answered, as opposed to a refusal.
    Unreachable(String),
    Refused(String),
    /// NetEase has no stream for the song.
    Unavailable,
    NeteaseSignedOut,
}

impl From<Trouble> for OpenError {
    fn from(trouble: Trouble) -> Self {
        if trouble.unreachable { Self::Unreachable(trouble.reason) } else { Self::Refused(trouble.reason) }
    }
}

impl From<ServerError> for OpenError {
    fn from(error: ServerError) -> Self {
        match error {
            ServerError::Network(reason) => Self::Unreachable(reason),
            error => Self::Refused(error.to_string()),
        }
    }
}

struct Opened {
    item: MediaPlaybackItem,
    trial: Option<bool>,
    /// Kept for as long as the item is.
    lease: Option<TranscodeLease>,
}

pub struct Player {
    engine: Option<Engine>,
    library: Entity<Library>,
    netease: Entity<Netease>,
    pub queue: Queue,
    pub clock: Entity<Clock>,
    /// Playback is wanted: it plays, or will once the stream is ready.
    wants: bool,
    pub buffering: bool,
    /// Every stream failed; playing again starts over from the same place.
    pub failed: bool,
    active: Option<Active>,
    prepared: Option<Prepared>,
    /// Changes whenever another stream is asked for, so late answers are dropped.
    attempt: u64,
    /// Where the stream being opened should start.
    start_at: i64,
    seeking: Option<Seeking>,
    /// What Emby was told is playing.
    reported: Option<Plan>,
    /// The song that has been heard since it was started, so that it counts as played once.
    heard: Option<String>,
    waiting_since: Option<Instant>,
    paused_since: Option<Instant>,
    stalls: u32,
    smooth_since: Option<Instant>,
    netease_retried: bool,
    skipped_in_a_row: usize,
    ticker: Option<Task<()>>,
    ticks: u32,
    save: Option<Task<()>>,
    pub sleep: Option<(Instant, u64)>,
    /// The server's own address while it answers on this network.
    pub local_server: Option<String>,
    pub detecting: bool,
    detection: Option<Task<()>>,
    network: Option<Task<()>>,
    shown_song: Option<String>,
    _subscriptions: Vec<Subscription>,
}

struct Report {
    send: Box<dyn FnOnce() + Send>,
    /// Progress is only worth sending while it's true.
    stale_after: Option<Instant>,
}

/// Reports go out one at a time, in order: a song's 停止 arriving after the next one's 开始 would
/// make Emby think nothing plays.
static REPORTS: LazyLock<Sender<Report>> = LazyLock::new(|| {
    let (sender, reports) = channel::<Report>();
    std::thread::spawn(move || {
        for report in reports {
            if report.stale_after.is_none_or(|limit| Instant::now() < limit) {
                (report.send)();
            }
        }
    });
    sender
});

/// Opens what `plan` points at. Blocks on the network.
fn open_stream(plan: &Plan, account: Option<(MusicClient, ServerSession)>, netease: Option<NeteaseClient>) -> Result<Opened, OpenError> {
    if let Some(track) = &plan.song.netease {
        let client = netease.ok_or(OpenError::NeteaseSignedOut)?;
        return match client.playback(track, plan.song.duration_ms()) {
            Ok(NeteasePlayback::Full { url }) => Ok(Opened { item: file_item(&url, None)?, trial: Some(false), lease: None }),
            Ok(NeteasePlayback::Trial { url, .. }) => Ok(Opened { item: file_item(&url, None)?, trial: Some(true), lease: None }),
            Ok(NeteasePlayback::Unavailable) => Err(OpenError::Unavailable),
            Err(NeteaseError::NotSignedIn) => Err(OpenError::NeteaseSignedOut),
            Err(NeteaseError::Network(message)) => Err(OpenError::Unreachable(message)),
            Err(error) => Err(OpenError::Refused(error.to_string())),
        };
    }
    let stream = plan.stream().ok_or_else(|| OpenError::Refused("没有可用的音源".into()))?;
    let credential = stream.credential.as_ref();
    let Some(wanted) = &stream.transcode else {
        return Ok(Opened { item: file_item(&stream.url, credential)?, trial: None, lease: None });
    };
    let (client, session) = account.ok_or_else(|| OpenError::Refused("未登录".into()))?;
    let lease = client.start_transcode(&session, &plan.song.id, wanted)?;
    Ok(Opened { item: hls_item(&stream.url, credential)?, trial: None, lease })
}

fn queue_file(session: &ServerSession) -> PathBuf {
    storage::path(&format!("queue-{}.json", session.account_id()))
}

impl Player {
    pub fn new(library: Entity<Library>, netease: Entity<Netease>, cx: &mut Context<Self>) -> Self {
        let (sender, mut events) = unbounded();
        let engine = Engine::new(sender).inspect_err(|error| log::error!("no media player: {error}")).ok();
        cx.spawn(async move |this, cx| {
            while let Some(event) = events.next().await {
                if this.update(cx, |this, cx| this.handle(event, cx)).is_err() {
                    return;
                }
            }
        })
        .detach();

        let (changed, mut changes): (UnboundedSender<()>, _) = unbounded();
        let watch = NetworkInformation::NetworkStatusChanged(&NetworkStatusChangedEventHandler::new(move |_| {
            let _ = changed.unbounded_send(());
            Ok(())
        }));
        if let Err(error) = watch {
            log::warn!("can't follow network changes: {error}");
        }
        cx.spawn(async move |this, cx| {
            while changes.next().await.is_some() {
                if this.update(cx, |this, cx| this.network_changed(cx)).is_err() {
                    return;
                }
            }
        })
        .detach();

        let follow_library = cx.subscribe(&library, |this, library, event, cx| match event {
            LibraryEvent::AccountChanged => this.account_changed(cx),
            LibraryEvent::SongsChanged => {
                let library = library.read(cx);
                if this.queue.refresh_songs(|id| library.song(id)) {
                    cx.notify();
                }
            }
        });
        let this = cx.weak_entity();
        let mut quality = (settings(cx).quality, settings(cx).local_quality);
        let follow_settings = observe_settings(cx, move |cx| {
            let now = (settings(cx).quality, settings(cx).local_quality);
            if std::mem::replace(&mut quality, now) != now {
                let _ = this.update(cx, |this, cx| this.quality_changed(cx));
            }
        });
        let player = Self {
            engine,
            library,
            netease,
            queue: Queue::default(),
            clock: cx.new(|_| Clock::default()),
            wants: false,
            buffering: false,
            failed: false,
            active: None,
            prepared: None,
            attempt: 0,
            start_at: 0,
            seeking: None,
            reported: None,
            heard: None,
            waiting_since: None,
            paused_since: None,
            stalls: 0,
            smooth_since: None,
            netease_retried: false,
            skipped_in_a_row: 0,
            ticker: None,
            ticks: 0,
            save: None,
            sleep: None,
            local_server: None,
            detecting: false,
            detection: None,
            network: None,
            shown_song: None,
            _subscriptions: vec![follow_library, follow_settings],
        };
        player.apply_volume(cx);
        player
    }

    // ---- What the screens read ----

    pub fn is_playing(&self) -> bool {
        self.wants && !self.failed
    }

    pub fn current(&self) -> Option<&Song> {
        self.queue.current_song()
    }

    fn position(&self, cx: &App) -> i64 {
        self.clock.read(cx).position_ms
    }

    fn duration(&self, cx: &App) -> i64 {
        self.clock.read(cx).duration_ms
    }

    pub fn is_on_local_network(&self) -> bool {
        self.local_server.is_some()
    }

    fn set_clock(&self, position_ms: i64, duration_ms: i64, cx: &mut Context<Self>) {
        self.clock.update(cx, |clock, cx| {
            if (clock.position_ms, clock.duration_ms) != (position_ms, duration_ms) {
                (clock.position_ms, clock.duration_ms) = (position_ms, duration_ms);
                cx.notify();
            }
        });
    }

    // ---- Account ----

    /// Another account: its own queue comes back, paused where it was.
    pub fn account_changed(&mut self, cx: &mut Context<Self>) {
        self.stop(cx);
        self.queue = Queue::default();
        self.local_server = None;
        self.show_current(cx);
        cx.notify();
        let Some(session) = self.library.read(cx).session.clone() else { return };
        self.detect_local_server(cx);
        let file = queue_file(&session);
        cx.spawn(async move |this, cx| {
            let saved: Option<SavedQueue> = run(move || storage::read_json(&file)).await;
            let _ = this.update(cx, |this, cx| {
                let still_wanted = this.library.read(cx).session.as_ref() == Some(&session) && this.queue.entries.is_empty();
                let Some(saved) = saved.filter(|saved| still_wanted && !saved.songs.is_empty()) else { return };
                let position = saved.position_ms;
                this.queue = Queue::restore(saved);
                let library = this.library.read(cx);
                this.queue.refresh_songs(|id| library.song(id));
                let duration = this.current().map_or(0, |song| song.duration_ms());
                this.set_clock(position, duration, cx);
                this.show_current(cx);
                cx.notify();
            });
        })
        .detach();
    }

    // ---- Commands ----

    /// Plays `songs` from `index`. Shuffled without an index, a random song starts.
    pub fn play_songs(&mut self, songs: Vec<Song>, index: Option<usize>, shuffled: bool, position_ms: i64, cx: &mut Context<Self>) {
        if songs.is_empty() {
            return;
        }
        self.skipped_in_a_row = 0;
        self.queue.set(songs, index, shuffled);
        self.start(position_ms, true, cx);
    }

    pub fn play_entry(&mut self, key: u64, cx: &mut Context<Self>) {
        let Some(at) = self.queue.place_of(key) else { return };
        self.skipped_in_a_row = 0;
        self.go_to(at, cx);
    }

    fn go_to(&mut self, at: usize, cx: &mut Context<Self>) {
        self.queue.current = Some(at);
        self.start(0, true, cx);
    }

    pub fn toggle(&mut self, cx: &mut Context<Self>) {
        if self.is_playing() { self.pause(cx) } else { self.play(cx) }
    }

    pub fn play(&mut self, cx: &mut Context<Self>) {
        if self.current().is_none() || self.is_playing() {
            return;
        }
        // A sleep timer that ran out while paused has nothing left to do.
        self.sleep = self.sleep.filter(|(at, _)| *at > Instant::now());
        // Nothing open (a restored queue, a finished or failed song): open it where it was left.
        let Some(active) = self.active.as_ref().filter(|_| !self.failed) else {
            return self.start(self.position(cx), true, cx);
        };
        self.wants = true;
        if active.opened && let Some(engine) = &self.engine {
            engine.play();
        }
        self.keep_ticking(cx);
        self.playing_changed(cx);
    }

    pub fn pause(&mut self, cx: &mut Context<Self>) {
        if !self.wants {
            return;
        }
        self.wants = false;
        self.buffering = false;
        if let Some(engine) = &self.engine {
            engine.pause();
        }
        self.playing_changed(cx);
        self.save_soon(cx);
    }

    /// Playing or paused, everyone hears about it.
    fn playing_changed(&mut self, cx: &mut Context<Self>) {
        self.record_audiobook(false, cx);
        self.report("Sessions/Playing/Progress", cx);
        self.show_status(cx);
        cx.notify();
    }

    pub fn next(&mut self, cx: &mut Context<Self>) {
        self.skipped_in_a_row = 0;
        if let Some(at) = self.queue.step(1) {
            self.go_to(at, cx);
        }
    }

    /// Back to the start of the song, or in its first seconds to the one before.
    pub fn previous(&mut self, cx: &mut Context<Self>) {
        self.skipped_in_a_row = 0;
        match self.queue.step(-1).filter(|_| self.position(cx) <= 3_000) {
            Some(at) => self.go_to(at, cx),
            None => self.seek(0, cx),
        }
    }

    pub fn seek(&mut self, position_ms: i64, cx: &mut Context<Self>) {
        if self.current().is_none() {
            return;
        }
        let duration = self.duration(cx);
        let target = position_ms.clamp(0, if duration > 0 { duration } else { i64::MAX });
        self.record_audiobook(false, cx);
        self.set_clock(target, duration, cx);
        if self.active.as_ref().is_some_and(|active| active.opened) && !self.failed {
            self.seeking = Some(Seeking::to(target));
            self.waiting_since = None;
            if let Some(engine) = &self.engine {
                engine.seek(target);
            }
            self.record_audiobook(false, cx);
            self.report("Sessions/Playing/Progress", cx);
        } else {
            self.start_at = target;
        }
        self.show_timeline(cx);
        self.save_soon(cx);
    }

    pub fn seek_by(&mut self, delta_ms: i64, cx: &mut Context<Self>) {
        self.seek(self.position(cx) + delta_ms, cx);
    }

    pub fn queue_songs(&mut self, songs: Vec<Song>, next: bool, cx: &mut Context<Self>) {
        if songs.is_empty() {
            return;
        }
        if self.queue.entries.is_empty() {
            return self.play_songs(songs, Some(0), false, 0, cx);
        }
        let count = songs.len();
        self.queue.insert(&songs, next);
        self.queue_changed(cx);
        toast(cx, match (count, next) {
            (1, true) => format!("「{}」将在下一首播放", songs[0].name),
            (1, false) => format!("「{}」已加入播放队列", songs[0].name),
            (_, true) => format!("{count} 首歌曲将接着播放"),
            (_, false) => format!("{count} 首歌曲已加入播放队列"),
        });
    }

    pub fn remove_entry(&mut self, key: u64, cx: &mut Context<Self>) {
        self.queue.remove(key);
        self.queue_changed(cx);
    }

    pub fn move_entry(&mut self, key: u64, before: usize, cx: &mut Context<Self>) {
        self.queue.move_upcoming(key, before);
        self.queue_changed(cx);
    }

    pub fn clear_upcoming(&mut self, cx: &mut Context<Self>) {
        self.queue.clear_upcoming();
        self.queue_changed(cx);
    }

    pub fn toggle_shuffle(&mut self, cx: &mut Context<Self>) {
        self.set_shuffled(!self.queue.is_shuffled(), cx);
    }

    fn set_shuffled(&mut self, shuffled: bool, cx: &mut Context<Self>) {
        self.queue.set_shuffled(shuffled);
        self.queue_changed(cx);
    }

    pub fn cycle_repeat(&mut self, cx: &mut Context<Self>) {
        self.set_repeat(self.queue.repeat.next(), cx);
    }

    fn set_repeat(&mut self, repeat: RepeatMode, cx: &mut Context<Self>) {
        self.queue.repeat = repeat;
        self.queue_changed(cx);
    }

    fn queue_changed(&mut self, cx: &mut Context<Self>) {
        self.drop_stale_preparation(cx);
        self.show_status(cx);
        self.save_soon(cx);
        cx.notify();
    }

    // ---- Volume ----

    fn apply_volume(&self, cx: &App) {
        if let Some(engine) = &self.engine {
            engine.set_volume(settings(cx).volume, settings(cx).muted);
        }
    }

    pub fn set_volume(&mut self, volume: f32, cx: &mut Context<Self>) {
        update_settings(cx, |settings| {
            settings.volume = (volume.clamp(0., 1.) * 100.).round() / 100.;
            settings.muted = false;
        });
        self.apply_volume(cx);
        cx.notify();
    }

    pub fn toggle_mute(&mut self, cx: &mut Context<Self>) {
        update_settings(cx, |settings| {
            settings.muted = !settings.muted;
            // Unmuting at zero would still be silent.
            if !settings.muted && settings.volume == 0. {
                settings.volume = 0.3;
            }
        });
        self.apply_volume(cx);
        cx.notify();
    }

    // ---- Sleep timer ----

    pub fn set_sleep(&mut self, minutes: Option<u64>, cx: &mut Context<Self>) {
        self.sleep = minutes.map(|minutes| (Instant::now() + Duration::from_secs(minutes * 60), minutes));
        cx.notify();
    }

    // ---- Opening streams ----

    /// The bitrate limit on this network, or None for the original file.
    fn max_bitrate(&self, cx: &App) -> Option<u32> {
        let settings = settings(cx);
        if self.is_on_local_network() { settings.local_quality } else { settings.quality }.bitrate()
    }

    fn plan(&self, song: &Song, cx: &App) -> Plan {
        let play_session_id = new_play_session_id();
        let library = self.library.read(cx);
        let streams = match (&song.netease, &library.session) {
            (None, Some(session)) => {
                library.client.stream_candidates(session, song, self.max_bitrate(cx), &play_session_id, self.local_server.as_deref())
            }
            _ => Vec::new(),
        };
        Plan { song: song.clone(), play_session_id, streams, at: 0 }
    }

    /// What library songs are opened with.
    fn account(&self, cx: &App) -> Option<(MusicClient, ServerSession)> {
        let library = self.library.read(cx);
        Some((library.client.clone(), library.session.clone()?))
    }

    /// Starts the current entry afresh.
    fn start(&mut self, position_ms: i64, autoplay: bool, cx: &mut Context<Self>) {
        let Some(song) = self.current().cloned() else { return };
        if position_ms == 0 {
            self.heard = None;
        }
        self.netease_retried = false;
        self.stalls = 0;
        self.start_plan(self.plan(&song, cx), position_ms, autoplay, cx);
        self.show_current(cx);
        self.save_soon(cx);
    }

    fn start_plan(&mut self, plan: Plan, position_ms: i64, autoplay: bool, cx: &mut Context<Self>) {
        self.close_stream(cx);
        self.set_clock(position_ms, plan.song.duration_ms(), cx);
        self.wants = autoplay;
        self.open(plan, position_ms, cx);
    }

    fn open(&mut self, plan: Plan, position_ms: i64, cx: &mut Context<Self>) {
        self.attempt += 1;
        self.start_at = position_ms;
        self.buffering = self.wants;
        self.failed = false;
        self.seeking = None;
        self.waiting_since = None;
        self.active = None;
        self.keep_ticking(cx);
        self.show_status(cx);
        cx.notify();
        let (attempt, account, netease) = (self.attempt, self.account(cx), self.netease.read(cx).context());
        cx.spawn(async move |this, cx| {
            let opening = plan.clone();
            let opened = run(move || open_stream(&opening, account, netease)).await;
            let _ = this.update(cx, |this, cx| {
                if this.attempt != attempt {
                    // Skipped before it opened: the server may be transcoding it all the same.
                    return this.stop_transcode(&plan, cx);
                }
                match opened {
                    Ok(opened) => {
                        if let Some(trial) = opened.trial {
                            this.netease.update(cx, |netease, cx| netease.set_trial(&plan.song.id, trial, cx));
                        }
                        let loaded = this.engine.as_mut().map(|engine| engine.load(&opened.item));
                        match loaded {
                            Some(Ok(())) => this.active = Some(Active { plan, item: opened.item, opened: false, _lease: opened.lease }),
                            Some(Err(error)) => this.stream_failed(plan, OpenError::Refused(error.message()), cx),
                            None => {
                                toast(cx, "Windows 媒体组件不可用。如果是 N 版 Windows，请先安装“媒体功能包”。");
                                this.give_up(cx);
                            }
                        }
                    }
                    Err(error) => this.stream_failed(plan, error, cx),
                }
            });
        })
        .detach();
    }

    /// Closes the stream, and with it its transcode, and tells Emby the song has stopped.
    fn close_stream(&mut self, cx: &mut Context<Self>) {
        self.drop_preparation(cx);
        self.record_audiobook(false, cx);
        self.report_stopped(cx);
        self.attempt += 1;
        // Emby ends the transcode with the report above, which only a song that opened gets.
        if let Some(active) = self.active.take().filter(|active| !active.opened) {
            self.stop_transcode(&active.plan, cx);
        }
        self.seeking = None;
        self.buffering = false;
        if let Some(engine) = &mut self.engine {
            engine.unload();
        }
    }

    fn stop(&mut self, cx: &mut Context<Self>) {
        self.close_stream(cx);
        self.wants = false;
        self.failed = false;
        self.set_clock(0, 0, cx);
    }

    // ---- What the engine reports ----

    fn handle(&mut self, event: EngineEvent, cx: &mut Context<Self>) {
        match event {
            EngineEvent::Opened(item) => {
                let (wants, start_at) = (self.wants, self.start_at);
                let Some(active) = self.active.as_mut().filter(|active| active.item == item && !active.opened) else { return };
                active.opened = true;
                let (engine, plan) = (self.engine.as_ref().expect("it reported this"), active.plan.clone());
                let duration = engine.duration();
                if start_at > 0 {
                    engine.seek(start_at);
                    self.seeking = Some(Seeking::to(start_at));
                }
                if wants {
                    engine.play();
                }
                let duration = if duration > 0 { duration } else { plan.song.duration_ms() };
                self.set_clock(start_at, duration, cx);
                self.started(plan, cx);
            }
            EngineEvent::Advanced(item) => {
                let Some(prepared) = self.prepared.take_if(|prepared| prepared.item.as_ref() == Some(&item)) else { return };
                let Some(at) = self.queue.place_of(prepared.key) else { return };
                let duration = self.duration(cx);
                self.record_audiobook(true, cx);
                self.set_clock(duration, duration, cx);
                self.report_stopped(cx);
                self.queue.current = Some(at);
                self.seeking = None;
                self.netease_retried = false;
                self.stalls = 0;
                let natural = self.engine.as_ref().map_or(0, |engine| engine.duration());
                self.set_clock(0, if natural > 0 { natural } else { prepared.plan.song.duration_ms() }, cx);
                self.heard = None;
                self.active = Some(Active { plan: prepared.plan.clone(), item, opened: true, _lease: prepared.lease });
                self.started(prepared.plan, cx);
                self.show_current(cx);
                self.save_soon(cx);
            }
            EngineEvent::Failed { item, unreachable, reason } => {
                if let Some(prepared) = self.prepared.as_mut().filter(|prepared| prepared.item.as_ref() == Some(&item)) {
                    log::warn!("the next song's stream failed: {reason}");
                    (prepared.item, prepared.lease) = (None, None);
                    if let Some(engine) = &self.engine {
                        engine.withdraw(&item);
                    }
                } else if let Some(active) = self.active.take_if(|active| active.item == item) {
                    let error = if unreachable { OpenError::Unreachable(reason) } else { OpenError::Refused(reason) };
                    self.start_at = if active.opened { self.position(cx) } else { self.start_at };
                    self.stream_failed(active.plan, error, cx);
                }
            }
            EngineEvent::Ended => {
                if self.active.as_ref().is_some_and(|active| active.opened) {
                    self.song_ended(cx);
                }
            }
            EngineEvent::StateChanged => self.read_state(cx),
            EngineEvent::Command(command) => match command {
                Transport::Play => self.play(cx),
                Transport::Pause | Transport::Stop => self.pause(cx),
                Transport::Next => self.next(cx),
                Transport::Previous => self.previous(cx),
            },
            EngineEvent::Seek(position) => self.seek(position, cx),
            EngineEvent::Shuffle(shuffled) => self.set_shuffled(shuffled, cx),
            EngineEvent::Repeat(repeat) => self.set_repeat(repeat, cx),
        }
    }

    /// The song's stream is open: Emby hears about it, and it joins what was played here.
    fn started(&mut self, plan: Plan, cx: &mut Context<Self>) {
        let song = plan.song.clone();
        if song.netease.is_none() {
            self.reported = Some(plan);
            self.report("Sessions/Playing", cx);
        }
        if self.wants {
            self.library.update(cx, |library, cx| library.record_music(&song, cx));
        }
        self.record_audiobook(false, cx);
        self.read_state(cx);
        self.show_status(cx);
        self.show_timeline(cx);
        cx.notify();
    }

    fn song_ended(&mut self, cx: &mut Context<Self>) {
        let duration = self.duration(cx);
        self.set_clock(duration, duration, cx);
        self.record_audiobook(true, cx);
        self.skipped_in_a_row = 0;
        if self.queue.repeat == RepeatMode::One {
            self.start(0, true, cx);
        } else if let Some(at) = self.queue.following() {
            self.go_to(at, cx);
        } else {
            self.finish(cx);
        }
    }

    /// The end of the queue: the last song stays, ready to play again.
    fn finish(&mut self, cx: &mut Context<Self>) {
        self.report_stopped(cx);
        self.close_stream(cx);
        self.wants = false;
        self.set_clock(0, self.duration(cx), cx);
        self.show_status(cx);
        self.show_timeline(cx);
        self.save_soon(cx);
        cx.notify();
    }

    fn read_state(&mut self, cx: &mut Context<Self>) {
        let Some(engine) = &self.engine else { return };
        let waiting = self.wants && !self.failed && !matches!(engine.state(), MediaPlaybackState::Playing);
        if waiting != self.buffering {
            self.buffering = waiting;
            cx.notify();
        }
    }

    // ---- Failures ----

    fn stream_failed(&mut self, mut plan: Plan, error: OpenError, cx: &mut Context<Self>) {
        let (unreachable, reason) = match error {
            OpenError::NeteaseSignedOut => {
                self.netease.update(cx, |netease, cx| netease.expired(cx));
                return self.give_up(cx);
            }
            OpenError::Unavailable => return self.skip(&plan.song, cx),
            OpenError::Unreachable(reason) => (true, reason),
            OpenError::Refused(reason) => (false, reason),
        };
        log::warn!("stream {}/{} of {} failed: {reason}", plan.at + 1, plan.streams.len(), plan.song.id);
        if self.pause_without_output(cx) {
            return;
        }
        if plan.song.netease.is_some() {
            // The URL may have expired (after a long pause, say): ask NetEase for another, once.
            if !std::mem::replace(&mut self.netease_retried, true) {
                return self.open(plan, self.start_at, cx);
            }
            return if unreachable { self.give_up(cx) } else { self.skip(&plan.song, cx) };
        }
        // Nothing answers at the server's local address: its other streams there would each time
        // out in turn, so go straight to its public one.
        let skip_local = unreachable && plan.stream().is_some_and(|stream| stream.is_local);
        if skip_local {
            self.local_server = None;
            self.detect_local_server(cx);
        }
        plan.at += 1;
        while skip_local && plan.stream().is_some_and(|stream| stream.is_local) {
            plan.at += 1;
        }
        if plan.stream().is_some() {
            return self.open(plan, self.start_at, cx);
        }
        self.all_streams_failed(plan.song, cx);
    }

    /// With nothing to play through, the stream isn't at fault: wait where the song is.
    fn pause_without_output(&mut self, cx: &mut Context<Self>) -> bool {
        if has_output() {
            return false;
        }
        let (position, duration) = (self.position(cx), self.duration(cx));
        self.close_stream(cx);
        self.wants = false;
        self.set_clock(position, duration, cx);
        self.playing_changed(cx);
        toast(cx, "没有可用的音频输出设备，已暂停播放");
        true
    }

    /// Everything failed. One light request tells an expired login and a server that's gone from
    /// a song that simply doesn't play.
    fn all_streams_failed(&mut self, song: Song, cx: &mut Context<Self>) {
        let library = self.library.read(cx);
        let (client, session, attempt) = (library.client.clone(), library.session.clone(), self.attempt);
        cx.spawn(async move |this, cx| {
            let authorized = run(move || client.is_session_authorized(&session?)).await;
            let _ = this.update(cx, |this, cx| {
                if this.attempt != attempt {
                    return;
                }
                match authorized {
                    Some(true) => this.skip(&song, cx),
                    Some(false) => {
                        this.give_up(cx);
                        this.library.update(cx, |library, cx| library.session_expired(cx));
                    }
                    None => this.give_up(cx),
                }
            });
        })
        .detach();
    }

    /// Moves past a song that doesn't play, unless nothing in the queue does.
    fn skip(&mut self, song: &Song, cx: &mut Context<Self>) {
        self.skipped_in_a_row += 1;
        let following = self.queue.step(1).filter(|_| self.wants && self.skipped_in_a_row < self.queue.entries.len().min(10));
        match following {
            Some(at) => {
                toast(cx, format!("「{}」无法播放，已跳到下一首", song.name));
                self.go_to(at, cx);
            }
            None => {
                toast(cx, format!("「{}」无法播放", song.name));
                self.give_up(cx);
            }
        }
    }

    /// Stops with the failure showing. Playing again, or the network coming back, starts over
    /// from the same place.
    fn give_up(&mut self, cx: &mut Context<Self>) {
        let position = self.start_at;
        let wanted = self.wants;
        self.close_stream(cx);
        self.set_clock(position, self.duration(cx), cx);
        self.wants = wanted;
        self.failed = true;
        self.show_status(cx);
        cx.notify();
    }

    /// Opens the same song again where it is, for a dead connection or another quality.
    fn reconnect(&mut self, cx: &mut Context<Self>) {
        let Some(song) = self.current().cloned() else { return };
        let position = self.seeking.as_ref().map_or(self.position(cx), |seeking| seeking.target);
        self.start_plan(self.plan(&song, cx), position, self.wants, cx);
    }

    /// The new quality applies at once: the rest of the song could be an hour of an audiobook.
    fn quality_changed(&mut self, cx: &mut Context<Self>) {
        self.drop_preparation(cx);
        let Some(active) = self.active.as_ref().filter(|active| active.plan.song.netease.is_none()) else { return };
        let wanted = self.plan(&active.plan.song, cx);
        let kind = |plan: &Plan| plan.stream().and_then(|stream| stream.transcode);
        if kind(&wanted) != kind(&active.plan) {
            self.reconnect(cx);
        }
    }

    // ---- Each tick ----

    fn keep_ticking(&mut self, cx: &mut Context<Self>) {
        if self.ticker.is_some() {
            return;
        }
        self.ticker = Some(cx.spawn(async move |this, cx| {
            loop {
                cx.background_executor().timer(TICK).await;
                if !this.update(cx, |this, cx| this.tick(cx)).unwrap_or(false) {
                    return;
                }
            }
        }));
    }

    /// Whether to go on ticking: nothing moves while paused.
    fn tick(&mut self, cx: &mut Context<Self>) -> bool {
        if self.sleep.is_some_and(|(at, _)| Instant::now() >= at) {
            self.sleep = None;
            self.pause(cx);
            cx.notify();
        }
        if !self.is_playing() {
            self.ticker = None;
            return false;
        }
        self.ticks = self.ticks.wrapping_add(1);
        if let (Some(engine), Some(_)) = (&self.engine, self.active.as_ref().filter(|active| active.opened)) {
            let (now, state) = (engine.position(), engine.state());
            let natural = engine.duration();
            let there = self.seeking.as_ref().is_none_or(|seeking| (now - seeking.target).abs() < 1_500);
            let waited = self.seeking.as_ref().map_or(Duration::MAX, |seeking| seeking.since.elapsed());
            // It names the target right away; only playing on from there shows that it got there.
            let landed = there && self.seeking.as_ref().is_none_or(|seeking| now > seeking.target);
            if waited > if landed { SEEK_SETTLES } else { Duration::from_secs(10) } {
                self.seeking = None;
            } else if let Some(seeking) = self.seeking.as_mut().filter(|_| !there && state == MediaPlaybackState::Playing) {
                // Windows takes a seek back when it comes just as the next song is queued, and plays
                // on from where it was.
                if waited > SEEK_SETTLES * (seeking.repeats + 1) {
                    seeking.repeats += 1;
                    log::info!("seeking to {} ms again, as it plays at {now} ms", seeking.target);
                    engine.seek(seeking.target);
                }
            }
            let settled = there || self.seeking.is_none();
            let moved = settled && now != self.position(cx);
            if settled {
                self.set_clock(now, if natural > 0 { natural } else { self.duration(cx) }, cx);
            }
            self.watch(state, moved, cx);
            if !self.is_playing() {
                return true;
            }
            self.prepare_next(cx);
        } else if self.active.is_some() {
            self.watch(MediaPlaybackState::Opening, false, cx);
        }
        if self.ticks.is_multiple_of(25) {
            self.show_timeline(cx);
        }
        if self.ticks.is_multiple_of(50) {
            self.report("Sessions/Playing/Progress", cx);
        }
        if self.ticks.is_multiple_of(150) {
            self.record_audiobook(false, cx);
            self.save_now(cx);
        }
        // The remaining time of the sleep timer.
        if self.sleep.is_some() && self.ticks.is_multiple_of(25) {
            cx.notify();
        }
        true
    }

    /// Notices a stream that has stopped coming, and a player Windows paused by itself.
    fn watch(&mut self, state: MediaPlaybackState, moved: bool, cx: &mut Context<Self>) {
        self.read_state(cx);
        if moved && state == MediaPlaybackState::Playing {
            self.waiting_since = None;
            self.paused_since = None;
            self.skipped_in_a_row = 0;
            self.song_heard(cx);
            // A long audiobook survives any number of separate drops, just not three in a row.
            if self.smooth_since.get_or_insert_with(Instant::now).elapsed() > Duration::from_secs(30) {
                self.stalls = 0;
            }
            return;
        }
        self.smooth_since = None;
        if state == MediaPlaybackState::Paused {
            // Headphones unplugged, or another app took over: show it as paused too.
            if self.paused_since.get_or_insert_with(Instant::now).elapsed() > Duration::from_secs(2) {
                self.paused_since = None;
                self.pause(cx);
            }
            return;
        }
        self.paused_since = None;
        if self.waiting_since.get_or_insert_with(Instant::now).elapsed() < STALL_LIMIT {
            return;
        }
        self.waiting_since = None;
        if self.pause_without_output(cx) {
            return;
        }
        self.stalls += 1;
        log::warn!("playback stalled ({})", self.stalls);
        if self.stalls > 2 {
            self.start_at = self.position(cx);
            return self.give_up(cx);
        }
        if self.active.as_ref().and_then(|active| active.plan.stream()).is_some_and(|stream| stream.is_local) {
            self.local_server = None;
            self.detect_local_server(cx);
        }
        self.reconnect(cx);
    }

    // ---- The next song, ahead of time ----

    fn prepare_next(&mut self, cx: &mut Context<Self>) {
        let remaining = self.duration(cx) - self.position(cx);
        // Queued right after a seek, the next song can make Windows take the seek back.
        if self.seeking.is_some() || self.prepared.is_some() || !(PRELOAD_MINIMUM_MS..=PRELOAD_LEAD_MS).contains(&remaining) || self.buffering {
            return;
        }
        let Some(entry) = self.queue.following().and_then(|at| self.queue.entries.get(at)).cloned() else { return };
        let plan = self.plan(&entry.song, cx);
        self.prepared = Some(Prepared { key: entry.key, plan: plan.clone(), item: None, lease: None });
        let (attempt, account, netease) = (self.attempt, self.account(cx), self.netease.read(cx).context());
        cx.spawn(async move |this, cx| {
            let opening = plan.clone();
            let opened = run(move || open_stream(&opening, account, netease)).await;
            let _ = this.update(cx, |this, cx| {
                let session = plan.play_session_id.as_str();
                let wanted = this.attempt == attempt
                    && this.prepared.as_ref().is_some_and(|prepared| prepared.plan.play_session_id == session);
                let Ok(opened) = opened else { return };
                if !wanted {
                    return this.stop_transcode(&plan, cx);
                }
                if let Some(trial) = opened.trial {
                    this.netease.update(cx, |netease, cx| netease.set_trial(&plan.song.id, trial, cx));
                }
                let queued = this.engine.as_ref().is_some_and(|engine| engine.append(&opened.item).is_ok());
                if let Some(prepared) = this.prepared.as_mut().filter(|_| queued) {
                    (prepared.item, prepared.lease) = (Some(opened.item), opened.lease);
                }
            });
        })
        .detach();
    }

    /// The queue or a mode changed: keep what was prepared only if it still comes next.
    fn drop_stale_preparation(&mut self, cx: &mut Context<Self>) {
        let next = self.queue.following().and_then(|at| self.queue.entries.get(at)).map(|entry| entry.key);
        if self.prepared.as_ref().is_some_and(|prepared| Some(prepared.key) != next) {
            self.drop_preparation(cx);
        }
    }

    fn drop_preparation(&mut self, cx: &mut Context<Self>) {
        let Some(prepared) = self.prepared.take() else { return };
        if let (Some(engine), Some(item)) = (&self.engine, &prepared.item) {
            engine.withdraw(item);
            self.stop_transcode(&prepared.plan, cx);
        }
    }

    fn stop_transcode(&self, plan: &Plan, cx: &mut Context<Self>) {
        if plan.is_transcode() {
            let id = plan.play_session_id.clone();
            let request = self.library.update(cx, |library, cx| library.request(cx, move |client, session| client.stop_transcoding(session, &id)));
            request.detach();
        }
    }

    // ---- What the server hears ----

    /// The song can be heard now, rather than just being opened: that's when it counts as played.
    fn song_heard(&mut self, cx: &App) {
        let Some(song) = self.active.as_ref().map(|active| &active.plan.song).filter(|song| song.netease.is_none()) else { return };
        if self.heard.as_ref() == Some(&song.id) {
            return;
        }
        let id = song.id.clone();
        self.heard = Some(id.clone());
        let Some((client, session)) = self.account(cx) else { return };
        let send = move || {
            if let Err(error) = client.report_heard(&session, &id) {
                log::debug!("reporting a played song failed: {error}");
            }
        };
        let _ = REPORTS.send(Report { send: Box::new(send), stale_after: None });
    }

    fn report(&self, path: &'static str, cx: &mut Context<Self>) {
        if let Some(send) = self.report_job(path, cx) {
            let progress = path == "Sessions/Playing/Progress";
            let _ = REPORTS.send(Report { send: Box::new(send), stale_after: progress.then(|| Instant::now() + Duration::from_secs(5)) });
        }
    }

    fn report_job(&self, path: &'static str, cx: &App) -> Option<impl FnOnce() + Send + use<>> {
        let plan = self.reported.clone()?;
        let library = self.library.read(cx);
        let (client, session) = (library.client.clone(), library.session.clone()?);
        let (position, paused) = (self.position(cx), !self.is_playing());
        let volume = if settings(cx).muted { 0 } else { (settings(cx).volume * 100.) as u32 };
        Some(move || {
            let result = client.report_playback(
                &session, path, &plan.song, &plan.play_session_id, plan.is_transcode(), position, paused, volume,
            );
            if let Err(error) = result.or_else(|error| if error == ServerError::Unauthorized { Ok(()) } else { Err(error) }) {
                log::debug!("report {path} failed: {error}");
            }
        })
    }

    fn report_stopped(&mut self, cx: &mut Context<Self>) {
        self.report("Sessions/Playing/Stopped", cx);
        self.reported = None;
    }

    fn record_audiobook(&self, ended: bool, cx: &mut Context<Self>) {
        let Some(active) = self.active.as_ref().filter(|active| active.opened) else { return };
        let (song, position, duration) = (active.plan.song.clone(), self.position(cx), self.duration(cx));
        self.library.update(cx, |library, cx| library.record_audiobook(&song, position, duration, ended, cx));
    }

    // ---- The saved queue ----

    fn save_soon(&mut self, cx: &mut Context<Self>) {
        self.save = Some(cx.spawn(async move |this, cx| {
            cx.background_executor().timer(Duration::from_millis(350)).await;
            let _ = this.update(cx, |this, cx| this.save_now(cx));
        }));
    }

    fn save_now(&self, cx: &App) {
        if let Some(session) = self.library.read(cx).session.as_ref().filter(|_| !self.queue.entries.is_empty()) {
            storage::write_json(queue_file(session), self.queue.save(self.position(cx)));
        }
    }

    // ---- Windows' media controls ----

    fn show_current(&mut self, cx: &mut Context<Self>) {
        let Some(engine) = &self.engine else { return };
        let Some(song) = self.queue.current_song().cloned() else {
            self.shown_song = None;
            return engine.clear_controls();
        };
        if self.shown_song.as_ref() == Some(&song.id) {
            return;
        }
        self.shown_song = Some(song.id.clone());
        let (artist, album) = (song.artist_line(), song.album.clone().unwrap_or_default());
        engine.show_song(&song.name, &artist, &album, None);
        self.show_status(cx);
        let library = self.library.read(cx);
        let Some(url) = library.image_url(&song, 320) else { return };
        let credential = library.credential().filter(|_| song.netease.is_none());
        cx.spawn(async move |this, cx| {
            let Some(cover) = run(move || artwork::fetch(&url, credential)).await else { return };
            let _ = this.update(cx, |this, _| {
                if let Some(engine) = this.engine.as_ref().filter(|_| this.shown_song.as_ref() == Some(&song.id)) {
                    engine.show_song(&song.name, &artist, &album, Some(&cover));
                }
            });
        })
        .detach();
    }

    fn show_status(&self, _: &App) {
        if let Some(engine) = self.engine.as_ref().filter(|_| self.current().is_some()) {
            let (next, previous) = (self.queue.step(1).is_some(), self.current().is_some());
            engine.show_status(self.is_playing(), next, previous, self.queue.is_shuffled(), self.queue.repeat);
        }
    }

    fn show_timeline(&self, cx: &App) {
        if let Some(engine) = self.engine.as_ref().filter(|_| self.current().is_some()) {
            engine.show_timeline(self.position(cx), self.duration(cx));
        }
    }

    // ---- The network, and the server on it ----

    fn network_changed(&mut self, cx: &mut Context<Self>) {
        // Changes come in bursts while the adapters switch over.
        self.network = Some(cx.spawn(async move |this, cx| {
            cx.background_executor().timer(Duration::from_secs(1)).await;
            let _ = this.update(cx, |this, cx| {
                this.detect_local_server(cx);
                if this.failed && this.wants {
                    this.start(this.position(cx), true, cx);
                }
            });
        }));
    }

    /// Looks for the server at its own address on this network. Songs then stream from there, at
    /// the quality set for it.
    pub fn detect_local_server(&mut self, cx: &mut Context<Self>) {
        let library = self.library.read(cx);
        let (client, Some(session)) = (library.client.clone(), library.session.clone()) else { return };
        let account = session.account_id();
        let remembered = settings(cx).local_server.clone().filter(|(owner, ..)| *owner == account).map(|(_, id, url)| (id, url));
        self.detecting = true;
        cx.notify();
        self.detection = Some(cx.spawn(async move |this, cx| {
            let asking = session.clone();
            let found = run(move || client.reachable_local_address(&asking, remembered)).await;
            let _ = this.update(cx, |this, cx| {
                this.detecting = false;
                cx.notify();
                let address = found.as_ref().map(|(_, address)| address.clone());
                let was_local = this.is_on_local_network();
                if let Some((id, address)) = found {
                    let known = Some((session.account_id(), id, address));
                    if settings(cx).local_server != known {
                        update_settings(cx, |settings| settings.local_server = known);
                    }
                }
                // Signed in at that very address, there's nothing to switch to; it still counts
                // as the local network.
                if this.local_server != address {
                    this.local_server = address;
                    this.drop_preparation(cx);
                    if was_local != this.is_on_local_network() {
                        this.quality_changed(cx);
                    }
                }
            });
        }));
    }

    // ---- The way out ----

    pub fn shut_down(&mut self, cx: &mut Context<Self>) {
        self.record_audiobook(false, cx);
        self.save_now(cx);
        self.wants = false;
        if let Some(send) = self.report_job("Sessions/Playing/Stopped", cx) {
            // Emby should hear that playback stopped, but not at the price of a window that hangs.
            let (done, wait) = channel();
            let last = move || {
                send();
                let _ = done.send(());
            };
            let _ = REPORTS.send(Report { send: Box::new(last), stale_after: None });
            let _ = wait.recv_timeout(Duration::from_millis(1500));
        }
        if let Some(engine) = &mut self.engine {
            engine.clear_controls();
            engine.unload();
        }
        // Giving up what's open ends its transcode; the server should hear that as well.
        (self.active, self.prepared) = (None, None);
        self.library.read(cx).client.finish_transcodes(Duration::from_millis(1500));
    }
}
