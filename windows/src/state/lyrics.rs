//! Lyrics for the song now playing: NetEase and fnOS serve them; an Emby song carries them in its
//! file's tags.

use super::app;
use crate::data::http::run;
use crate::data::models::Song;
use crate::lyrics::lrc::{self, LyricLine};
use gpui_kit::*;
use std::collections::VecDeque;
use std::sync::Arc;

#[derive(Default)]
pub struct Lyrics {
    pub song_id: Option<String>,
    pub lines: Arc<Vec<LyricLine>>,
    pub loading: bool,
    /// The last load failed, rather than finding none; asking again retries.
    pub failed: bool,
    cache: VecDeque<(String, Arc<Vec<LyricLine>>)>,
    task: Option<Task<()>>,
}

impl Lyrics {
    pub fn is_timed(&self) -> bool {
        self.lines.first().is_some_and(|line| line.time_ms.is_some())
    }

    pub fn load_if_needed(&mut self, song: &Song, cx: &mut Context<Self>) {
        if self.song_id.as_deref() == Some(&song.id) && (self.loading || !self.failed) {
            return;
        }
        self.task = None;
        self.song_id = Some(song.id.clone());
        self.failed = false;
        let cached = self.cache.iter().find(|(id, _)| *id == song.id).map(|(_, lines)| lines.clone());
        self.loading = cached.is_none();
        self.lines = cached.unwrap_or_default();
        cx.notify();
        if !self.loading {
            return;
        }
        let state = app(cx);
        let library = state.library.read(cx);
        let (client, session) = (library.client.clone(), library.session.clone());
        let netease = state.netease.read(cx).context();
        let song = song.clone();
        self.task = Some(cx.spawn(async move |this, cx| {
            let id = song.id.clone();
            let found = run(move || -> Result<Vec<LyricLine>, String> {
                match &song.netease {
                    Some(track) => {
                        let text = netease.ok_or("未登录")?.lyrics(&track.song_id).map_err(|error| error.to_string())?;
                        Ok(text.map(|text| lrc::parse(&text)).unwrap_or_default())
                    }
                    None => client.lyrics(&session.ok_or("未登录")?, &song),
                }
            })
            .await;
            let _ = this.update(cx, |this, cx| {
                this.loading = false;
                match found {
                    Ok(lines) => {
                        this.lines = Arc::new(lines);
                        this.cache.push_front((id, this.lines.clone()));
                        this.cache.truncate(24);
                    }
                    Err(error) => {
                        log::warn!("lyrics failed: {error}");
                        this.failed = true;
                    }
                }
                cx.notify();
            });
        }));
    }
}
