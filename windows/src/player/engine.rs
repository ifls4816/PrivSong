//! Windows' MediaPlayer: it decodes, buffers and plays; System Media Transport Controls show what
//! plays on the lock screen, the volume flyout and the media keys. This wraps both. Which song
//! plays, and what happens when one fails, is decided in state/player.rs.
//!
//! One MediaPlaybackList holds the current item and, near its end, the one after it: that's what
//! lets Windows run the two together without a gap.

use super::hls;
use super::queue::RepeatMode;
use super::stream::{self, Trouble, refused};
use crate::data::http::Credential;
use futures::channel::mpsc::UnboundedSender;
use windows::Foundation::{TimeSpan, TypedEventHandler, Uri};
use windows::Media::Core::MediaSource;
use windows::Media::Devices::{AudioDeviceRole, MediaDevice};
use windows::Media::Playback::{
    MediaPlaybackItem, MediaPlaybackItemErrorCode, MediaPlaybackList, MediaPlaybackState, MediaPlayer, MediaPlayerAudioCategory,
};
use windows::Media::Streaming::Adaptive::{
    AdaptiveMediaSource, AdaptiveMediaSourceCreationStatus, AdaptiveMediaSourceDownloadRequestedEventArgs,
};
use windows::Media::{
    MediaPlaybackAutoRepeatMode, MediaPlaybackStatus, MediaPlaybackType, SystemMediaTransportControls,
    SystemMediaTransportControlsButton, SystemMediaTransportControlsTimelineProperties,
};
use windows::Storage::Streams::{DataWriter, InMemoryRandomAccessStream, RandomAccessStreamReference};
use windows::core::{HSTRING, Result};

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Transport {
    Play,
    Pause,
    Next,
    Previous,
    Stop,
}

/// What the media player and the system's controls report, from their own threads.
#[derive(Debug)]
pub enum EngineEvent {
    Opened(MediaPlaybackItem),
    /// `unreachable`: the network failed, rather than the server refusing or the file not decoding.
    Failed { item: MediaPlaybackItem, unreachable: bool, reason: String },
    /// Moved on to the item queued behind the last one.
    Advanced(MediaPlaybackItem),
    Ended,
    StateChanged,
    Command(Transport),
    Seek(i64),
    Shuffle(bool),
    Repeat(RepeatMode),
}

pub struct Engine {
    player: MediaPlayer,
    controls: SystemMediaTransportControls,
    list: Option<MediaPlaybackList>,
    events: UnboundedSender<EngineEvent>,
}

/// A server that can't be reached is reported as a source that isn't supported; the detail tells.
/// From nserror.h: can't connect, timeout, connection failure, server not found, connect timeout.
/// Then WinINet's: timeout, name not resolved, can't connect, connection aborted, connection reset.
const UNREACHABLE: [u32; 10] = [
    0xC00D_0006, 0xC00D_0013, 0xC00D_0029, 0xC00D_0035, 0xC00D_2F06, 0x8007_2EE2, 0x8007_2EE7, 0x8007_2EFD, 0x8007_2EFE,
    0x8007_2EFF,
];

fn span(ms: i64) -> TimeSpan {
    TimeSpan { Duration: ms.max(0) * 10_000 }
}

fn millis(span: TimeSpan) -> i64 {
    span.Duration / 10_000
}

fn stream_of(bytes: &[u8]) -> Result<InMemoryRandomAccessStream> {
    let stream = InMemoryRandomAccessStream::new()?;
    let writer = DataWriter::CreateDataWriter(&stream.GetOutputStreamAt(0)?)?;
    writer.WriteBytes(bytes)?;
    writer.StoreAsync()?.join()?;
    writer.DetachStream()?;
    Ok(stream)
}

/// Whether there is anything to play through. A PC can lose its last output: headphones without
/// speakers behind them, or a remote session that was closed. The driver's runs don't need one.
pub fn has_output() -> bool {
    cfg!(feature = "driver") || MediaDevice::GetDefaultAudioRenderId(AudioDeviceRole::Default).is_ok_and(|id| !id.is_empty())
}

/// An item for a file. Blocks until the server answers.
pub fn file_item(url: &str, credential: Option<&Credential>) -> std::result::Result<MediaPlaybackItem, Trouble> {
    let (stream, kind) = stream::open(url, credential)?;
    Ok(MediaPlaybackItem::Create(&MediaSource::CreateFromStream(&stream, &HSTRING::from(kind))?)?)
}

/// Answers Windows' requests for the parts of a transcode with what the app has fetched. The cookie
/// they need is never in Windows' hands, which would send it along wherever a server points.
fn supply(source: &AdaptiveMediaSource, credential: &Credential) -> Result<()> {
    let credential = credential.clone();
    source.DownloadRequested(&TypedEventHandler::new(
        move |_, args: windows::core::Ref<AdaptiveMediaSourceDownloadRequestedEventArgs>| {
            let args = args.ok()?.clone();
            let (deferral, credential) = (args.GetDeferral()?, credential.clone());
            std::thread::spawn(move || {
                let answer = || -> std::result::Result<(), Trouble> {
                    let bytes = hls::part(&args.ResourceUri()?.AbsoluteUri()?.to_string_lossy(), &credential)?;
                    let writer = DataWriter::new()?;
                    writer.WriteBytes(&bytes)?;
                    args.Result()?.SetBuffer(&writer.DetachBuffer()?)?;
                    Ok(())
                };
                // Left without an answer Windows asks by itself, is turned down, and the stream fails.
                if let Err(trouble) = answer() {
                    log::warn!("part of a transcode didn't come: {}", trouble.reason);
                }
                let _ = deferral.Complete();
            });
            Ok(())
        },
    ))?;
    Ok(())
}

/// An item for an HLS playlist. Emby's transcode URL has no .m3u8 to tell by, so the playlist is
/// fetched here and handed over as what it is. With a `credential`, so is all it names. Blocks.
pub fn hls_item(url: &str, credential: Option<&Credential>) -> std::result::Result<MediaPlaybackItem, Trouble> {
    // The segments are relative to where the playlist came from in the end.
    let (base, playlist) = hls::open(url, credential)?;
    let create = || -> Result<_> {
        let base = Uri::CreateUri(&HSTRING::from(base))?;
        let kind = HSTRING::from("application/vnd.apple.mpegurl");
        AdaptiveMediaSource::CreateFromStreamAsync(&stream_of(&playlist)?, &base, &kind)?.join()
    };
    let created = create()?;
    match created.Status()? {
        AdaptiveMediaSourceCreationStatus::Success => {
            let source = created.MediaSource()?;
            if let Some(credential) = credential {
                supply(&source, credential)?;
            }
            Ok(MediaPlaybackItem::Create(&MediaSource::CreateFromAdaptiveMediaSource(&source)?)?)
        }
        status => Err(refused(format!("无法打开转码流（{}）", status.0))),
    }
}

impl Engine {
    pub fn new(events: UnboundedSender<EngineEvent>) -> Result<Self> {
        let player = MediaPlayer::new()?;
        player.SetAutoPlay(false)?;
        player.SetAudioCategory(MediaPlayerAudioCategory::Media)?;
        // The queue lives in the app, so the app answers the transport controls itself.
        player.CommandManager()?.SetIsEnabled(false)?;

        let send = events.clone();
        player.MediaEnded(&TypedEventHandler::new(move |_, _| {
            let _ = send.unbounded_send(EngineEvent::Ended);
            Ok(())
        }))?;
        let send = events.clone();
        player.PlaybackSession()?.PlaybackStateChanged(&TypedEventHandler::new(move |_, _| {
            let _ = send.unbounded_send(EngineEvent::StateChanged);
            Ok(())
        }))?;

        let controls = player.SystemMediaTransportControls()?;
        controls.SetIsEnabled(false)?;
        controls.SetIsPlayEnabled(true)?;
        controls.SetIsPauseEnabled(true)?;
        controls.SetIsStopEnabled(true)?;
        let send = events.clone();
        controls.ButtonPressed(&TypedEventHandler::new(
            move |_, args: windows::core::Ref<windows::Media::SystemMediaTransportControlsButtonPressedEventArgs>| {
                let command = match args.ok()?.Button()? {
                    SystemMediaTransportControlsButton::Play => Transport::Play,
                    SystemMediaTransportControlsButton::Pause => Transport::Pause,
                    SystemMediaTransportControlsButton::Next => Transport::Next,
                    SystemMediaTransportControlsButton::Previous => Transport::Previous,
                    SystemMediaTransportControlsButton::Stop => Transport::Stop,
                    _ => return Ok(()),
                };
                let _ = send.unbounded_send(EngineEvent::Command(command));
                Ok(())
            },
        ))?;
        let send = events.clone();
        controls.PlaybackPositionChangeRequested(&TypedEventHandler::new(
            move |_, args: windows::core::Ref<windows::Media::PlaybackPositionChangeRequestedEventArgs>| {
                let _ = send.unbounded_send(EngineEvent::Seek(millis(args.ok()?.RequestedPlaybackPosition()?)));
                Ok(())
            },
        ))?;
        let send = events.clone();
        controls.ShuffleEnabledChangeRequested(&TypedEventHandler::new(
            move |_, args: windows::core::Ref<windows::Media::ShuffleEnabledChangeRequestedEventArgs>| {
                let _ = send.unbounded_send(EngineEvent::Shuffle(args.ok()?.RequestedShuffleEnabled()?));
                Ok(())
            },
        ))?;
        let send = events.clone();
        controls.AutoRepeatModeChangeRequested(&TypedEventHandler::new(
            move |_, args: windows::core::Ref<windows::Media::AutoRepeatModeChangeRequestedEventArgs>| {
                let mode = match args.ok()?.RequestedAutoRepeatMode()? {
                    MediaPlaybackAutoRepeatMode::List => RepeatMode::All,
                    MediaPlaybackAutoRepeatMode::Track => RepeatMode::One,
                    _ => RepeatMode::None,
                };
                let _ = send.unbounded_send(EngineEvent::Repeat(mode));
                Ok(())
            },
        ))?;
        Ok(Self { player, controls, list: None, events })
    }

    /// Loads `item` in place of whatever is there. It stays paused until `play`.
    pub fn load(&mut self, item: &MediaPlaybackItem) -> Result<()> {
        let list = MediaPlaybackList::new()?;
        list.SetMaxPlayedItemsToKeepOpen(None)?;
        let send = self.events.clone();
        list.ItemOpened(&TypedEventHandler::new(
            move |_, args: windows::core::Ref<windows::Media::Playback::MediaPlaybackItemOpenedEventArgs>| {
                let _ = send.unbounded_send(EngineEvent::Opened(args.ok()?.Item()?));
                Ok(())
            },
        ))?;
        let send = self.events.clone();
        list.ItemFailed(&TypedEventHandler::new(
            move |_, args: windows::core::Ref<windows::Media::Playback::MediaPlaybackItemFailedEventArgs>| {
                let args = args.ok()?;
                let error = args.Error()?;
                let (code, detail) = (error.ErrorCode()?, error.ExtendedError()?);
                let _ = send.unbounded_send(EngineEvent::Failed {
                    item: args.Item()?,
                    unreachable: code == MediaPlaybackItemErrorCode::NetworkError || UNREACHABLE.contains(&(detail.0 as u32)),
                    reason: format!("code {} {detail}", code.0),
                });
                Ok(())
            },
        ))?;
        let send = self.events.clone();
        list.CurrentItemChanged(&TypedEventHandler::new(
            move |_, args: windows::core::Ref<windows::Media::Playback::CurrentMediaPlaybackItemChangedEventArgs>| {
                let args = args.ok()?;
                // The first item becoming current has no old one; the end of the list has no new one.
                if let (Ok(_), Ok(item)) = (args.OldItem(), args.NewItem()) {
                    let _ = send.unbounded_send(EngineEvent::Advanced(item));
                }
                Ok(())
            },
        ))?;
        list.Items()?.Append(item)?;
        self.player.SetSource(&list)?;
        self.list = Some(list);
        Ok(())
    }

    /// Queues `item` to follow the current one without a gap.
    pub fn append(&self, item: &MediaPlaybackItem) -> Result<()> {
        match &self.list {
            Some(list) => list.Items()?.Append(item),
            None => Ok(()),
        }
    }

    /// Takes a queued item back out, unless it already plays.
    pub fn withdraw(&self, item: &MediaPlaybackItem) {
        let withdraw = || -> Result<()> {
            let Some(list) = &self.list else { return Ok(()) };
            let items = list.Items()?;
            let mut at = 0;
            if list.CurrentItem().ok().as_ref() != Some(item) && items.IndexOf(item, &mut at)? {
                items.RemoveAt(at)?;
            }
            Ok(())
        };
        if let Err(error) = withdraw() {
            log::warn!("withdrawing the queued item failed: {error}");
        }
    }

    pub fn unload(&mut self) {
        let _ = self.player.Pause();
        let _ = self.player.SetSource(None);
        self.list = None;
    }

    pub fn play(&self) {
        let _ = self.player.Play();
    }

    pub fn pause(&self) {
        let _ = self.player.Pause();
    }

    pub fn state(&self) -> MediaPlaybackState {
        self.player.PlaybackSession().and_then(|session| session.PlaybackState()).unwrap_or(MediaPlaybackState::None)
    }

    pub fn position(&self) -> i64 {
        self.player.PlaybackSession().and_then(|session| session.Position()).map_or(0, millis)
    }

    /// 0 while it isn't known. For a stream without an end Windows says some 29,000 years.
    pub fn duration(&self) -> i64 {
        let duration = self.player.PlaybackSession().and_then(|session| session.NaturalDuration()).map_or(0, millis);
        if duration < 365 * 24 * 3_600_000 { duration } else { 0 }
    }

    pub fn seek(&self, ms: i64) {
        let _ = self.player.PlaybackSession().and_then(|session| session.SetPosition(span(ms)));
    }

    pub fn set_volume(&self, volume: f32, muted: bool) {
        let _ = self.player.SetVolume(volume.clamp(0., 1.) as f64);
        let _ = self.player.SetIsMuted(muted);
    }

    // ---- System Media Transport Controls ----

    pub fn show_song(&self, title: &str, artist: &str, album: &str, cover: Option<&[u8]>) {
        let show = || -> Result<()> {
            self.controls.SetIsEnabled(true)?;
            let display = self.controls.DisplayUpdater()?;
            display.SetType(MediaPlaybackType::Music)?;
            let music = display.MusicProperties()?;
            music.SetTitle(&title.into())?;
            music.SetArtist(&artist.into())?;
            music.SetAlbumTitle(&album.into())?;
            match cover {
                Some(bytes) => display.SetThumbnail(&RandomAccessStreamReference::CreateFromStream(&stream_of(bytes)?)?)?,
                None => display.SetThumbnail(None)?,
            }
            display.Update()
        };
        if let Err(error) = show() {
            log::warn!("updating the media controls failed: {error}");
        }
    }

    pub fn show_status(&self, playing: bool, has_next: bool, has_previous: bool, shuffled: bool, repeat: RepeatMode) {
        let show = || -> Result<()> {
            self.controls.SetPlaybackStatus(if playing { MediaPlaybackStatus::Playing } else { MediaPlaybackStatus::Paused })?;
            self.controls.SetIsNextEnabled(has_next)?;
            self.controls.SetIsPreviousEnabled(has_previous)?;
            self.controls.SetShuffleEnabled(shuffled)?;
            self.controls.SetAutoRepeatMode(match repeat {
                RepeatMode::None => MediaPlaybackAutoRepeatMode::None,
                RepeatMode::All => MediaPlaybackAutoRepeatMode::List,
                RepeatMode::One => MediaPlaybackAutoRepeatMode::Track,
            })
        };
        let _ = show();
    }

    pub fn show_timeline(&self, position_ms: i64, duration_ms: i64) {
        let show = || -> Result<()> {
            let timeline = SystemMediaTransportControlsTimelineProperties::new()?;
            timeline.SetEndTime(span(duration_ms))?;
            timeline.SetMaxSeekTime(span(duration_ms))?;
            timeline.SetPosition(span(position_ms.min(duration_ms)))?;
            self.controls.UpdateTimelineProperties(&timeline)
        };
        let _ = show();
    }

    pub fn clear_controls(&self) {
        let _ = self.controls.DisplayUpdater().and_then(|display| display.ClearAll().and_then(|_| display.Update()));
        let _ = self.controls.SetPlaybackStatus(MediaPlaybackStatus::Closed);
        let _ = self.controls.SetIsEnabled(false);
    }
}

/// Plays real streams on this PC's own decoders. Needs an Emby-like server and an audio device, so
/// it only runs when asked: PRIVSONG_TEST_SERVER=http://… cargo test -- --ignored engine
#[cfg(test)]
mod tests {
    use super::*;
    use futures::channel::mpsc::{UnboundedReceiver, unbounded};
    use std::time::{Duration, Instant};

    fn wait(events: &mut UnboundedReceiver<EngineEvent>, limit: u64, wanted: impl Fn(&EngineEvent) -> bool) -> Option<EngineEvent> {
        let deadline = Instant::now() + Duration::from_secs(limit);
        while Instant::now() < deadline {
            match events.try_recv() {
                Ok(event) if wanted(&event) => return Some(event),
                Ok(_) => {}
                Err(_) => std::thread::sleep(Duration::from_millis(5)),
            }
        }
        None
    }

    fn start(item: &MediaPlaybackItem) -> Result<(Engine, UnboundedReceiver<EngineEvent>, String)> {
        let (sender, mut events) = unbounded();
        let mut engine = Engine::new(sender)?;
        engine.set_volume(0.02, false);
        let began = Instant::now();
        engine.load(item)?;
        let opened = wait(&mut events, 8, |event| matches!(event, EngineEvent::Opened(_) | EngineEvent::Failed { .. }));
        let report = match opened {
            Some(EngineEvent::Opened(_)) => format!("opened in {} ms", began.elapsed().as_millis()),
            other => format!("{other:?}"),
        };
        Ok((engine, events, report))
    }

    #[test]
    #[ignore]
    fn engine_plays_every_format_and_hls() {
        let server = std::env::var("PRIVSONG_TEST_SERVER").expect("PRIVSONG_TEST_SERVER");
        let checks: Vec<_> = (0..10)
            .map(|at| {
                let url = match at {
                    9 => format!("{server}/Audio/s6/universal?api_key=tok&AudioBitRate=320000"),
                    at => format!("{server}/Audio/s{at}/stream?Static=true&api_key=tok"),
                };
                std::thread::spawn(move || {
                    let item = if at == 9 { hls_item(&url, None) } else { file_item(&url, None) }.map_err(|trouble| trouble.reason)?;
                    let (engine, _events, opened) = start(&item).map_err(|error| error.to_string())?;
                    engine.play();
                    std::thread::sleep(Duration::from_millis(1500));
                    let (played, duration) = (engine.position(), engine.duration());
                    engine.seek(30_000);
                    std::thread::sleep(Duration::from_millis(1500));
                    Ok::<_, String>(format!("{opened}; {played} of {duration} ms; after seeking to 30000: {}", engine.position()))
                })
            })
            .collect();
        let names = ["flac", "alac", "mp3", "aac", "opus", "wma", "wavpack", "flac 96/24", "vorbis", "hls"];
        for (name, check) in names.iter().zip(checks) {
            println!("{name:>10}: {:?}", check.join().unwrap());
        }
    }

    /// From asking for a stream to its position moving, one player at a time.
    #[test]
    #[ignore]
    fn engine_starts_quickly() {
        let server = std::env::var("PRIVSONG_TEST_SERVER").expect("PRIVSONG_TEST_SERVER");
        let (sender, mut events) = unbounded();
        let mut engine = Engine::new(sender).unwrap();
        engine.set_volume(0.02, false);
        for at in [0, 1, 2, 3, 0, 6] {
            let began = Instant::now();
            let item = if at == 6 {
                hls_item(&format!("{server}/Audio/s6/universal?api_key=tok&AudioBitRate=320000"), None).unwrap()
            } else {
                file_item(&format!("{server}/Audio/s{at}/stream?Static=true&api_key=tok"), None).unwrap()
            };
            engine.load(&item).unwrap();
            engine.play();
            let opened = wait(&mut events, 8, |event| matches!(event, EngineEvent::Opened(_) | EngineEvent::Failed { .. }));
            let ready = began.elapsed().as_millis();
            while engine.position() == 0 && began.elapsed().as_secs() < 8 {
                std::thread::sleep(Duration::from_millis(2));
            }
            println!("s{at}: opened {} in {ready} ms, moving in {} ms", matches!(opened, Some(EngineEvent::Opened(_))), began.elapsed().as_millis());
            std::thread::sleep(Duration::from_millis(300));
        }
    }

    /// Against the server in tests/media-server: fnOS' FLAC in fragments, each of which takes the cookie.
    #[test]
    #[ignore]
    fn engine_plays_a_transcode_behind_a_cookie() {
        use crate::data::models::SourceKind;
        use crate::data::source::MusicClient;
        let server = std::env::var("PRIVSONG_TEST_SERVER").expect("PRIVSONG_TEST_SERVER");
        let client = MusicClient::new("0f8fad5bd9cb469fa16570867728950e");
        let session = client.authenticate(SourceKind::Fnos, &server, "demo", "demo-pass").unwrap();
        let songs = client.library_content(&session).unwrap().songs;
        let song = songs.iter().find(|song| song.name == "母带").unwrap();
        let stream = client.stream_candidates(&session, song, None, "", None).remove(0);
        let _lease = client.start_transcode(&session, &song.id, &stream.transcode.unwrap()).unwrap();
        let item = hls_item(&stream.url, stream.credential.as_ref()).unwrap_or_else(|trouble| panic!("{}", trouble.reason));
        let (engine, mut events, opened) = start(&item).unwrap();
        assert_eq!(engine.duration(), 20_000, "{opened}");
        engine.play();
        std::thread::sleep(Duration::from_millis(1500));
        assert!((500..3_000).contains(&engine.position()));
        engine.seek(17_000);
        assert!(wait(&mut events, 6, |event| matches!(event, EngineEvent::Ended)).is_some());
    }

    #[test]
    #[ignore]
    fn engine_runs_queued_items_together() {
        let server = std::env::var("PRIVSONG_TEST_SERVER").expect("PRIVSONG_TEST_SERVER");
        let item = |at: usize| file_item(&format!("{server}/Audio/gap{at}/stream?Static=true&api_key=tok"), None).unwrap();
        let (first, second) = (item(0), item(1));
        let (engine, mut events, opened) = start(&first).unwrap();
        engine.seek(8_000);
        engine.play();
        let began = Instant::now();
        // Not before the seek has landed: in songs this short Windows would take it back.
        while engine.position() < 8_300 && began.elapsed().as_secs() < 5 {
            std::thread::sleep(Duration::from_millis(5));
        }
        engine.append(&second).unwrap();
        let advanced = wait(&mut events, 10, |event| matches!(event, EngineEvent::Advanced(_)));
        println!("{opened}; advanced after {} ms: {advanced:?}", began.elapsed().as_millis());
        assert!(matches!(advanced, Some(EngineEvent::Advanced(item)) if item == second));
        std::thread::sleep(Duration::from_millis(1000));
        println!("second at {} ms, one second later", engine.position());
        engine.seek(11_000);
        assert!(wait(&mut events, 5, |event| matches!(event, EngineEvent::Ended)).is_some());
    }
}
