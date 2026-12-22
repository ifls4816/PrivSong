//! Where each audiobook was left: checkpoints saved here, weighed against what Emby knows.

use super::models::{Audiobook, EmbyAudioItem, Song, clock_text};
use super::storage;
use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::path::PathBuf;

const MINIMUM_RESUME_MS: i64 = 5_000;

#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct EpisodeProgress {
    pub position_ms: i64,
    pub duration_ms: i64,
    pub updated_at: i64,
    pub finished: bool,
}

impl EpisodeProgress {
    pub fn from_playback(position_ms: i64, duration_ms: i64, ended: bool, now: i64) -> Self {
        let position = position_ms.clamp(0, if duration_ms > 0 { duration_ms } else { i64::MAX });
        let finished = ended || (duration_ms > 0 && position >= (duration_ms - 10_000).max(duration_ms * 98 / 100));
        let position_ms = if finished && duration_ms > 0 { duration_ms } else { position };
        Self { position_ms, duration_ms, updated_at: now, finished }
    }

    pub fn from_server(episode: &EmbyAudioItem) -> Option<Self> {
        let data = episode.user_data.as_ref()?;
        let position = data.playback_position_ticks.unwrap_or(0) / 10_000;
        let finished = data.played == Some(true);
        if !finished && position <= 1_000 {
            return None;
        }
        let duration_ms = episode.duration_ms();
        let position_ms = if finished && duration_ms > 0 { duration_ms } else { position };
        Some(Self { position_ms, duration_ms, updated_at: data.last_played_millis(), finished })
    }

    pub fn resume_position(&self, episode: &EmbyAudioItem) -> i64 {
        let duration = self.duration_ms.max(episode.duration_ms());
        let near_end = duration > 0 && self.position_ms >= (duration - 30_000).max(duration * 98 / 100);
        if self.finished || self.position_ms <= MINIMUM_RESUME_MS || near_end { 0 } else { self.position_ms }
    }

    pub fn label(&self) -> Option<String> {
        if self.finished {
            Some("已听完".into())
        } else if self.position_ms > MINIMUM_RESUME_MS {
            Some(format!("上次 {}", clock_text(self.position_ms)))
        } else {
            None
        }
    }
}

/// A book's chapters with the progress that counts for each: resuming the book and resuming a
/// chapter go by the same one.
#[derive(Clone, Debug, PartialEq)]
pub struct ListeningState {
    progress: Vec<Option<EpisodeProgress>>,
    pub finished: bool,
    pub listened_index: Option<usize>,
    pub resume_index: usize,
}

impl ListeningState {
    pub fn new(
        book: &Audiobook,
        local: &HashMap<String, EpisodeProgress>,
        refreshed: &HashMap<String, Song>,
        playing: Option<&str>,
    ) -> Self {
        let progress: Vec<Option<EpisodeProgress>> = book
            .episodes
            .iter()
            .map(|episode| {
                let saved = local.get(&episode.id).copied();
                let server = EpisodeProgress::from_server(refreshed.get(&episode.id).unwrap_or(episode));
                match (saved, server) {
                    (Some(saved), Some(server)) if playing != Some(&episode.id) && saved.updated_at < server.updated_at => {
                        Some(server)
                    }
                    (Some(saved), _) => Some(saved),
                    (None, server) => server,
                }
            })
            .collect();
        let last = book.episodes.len().saturating_sub(1);
        // The first of equals, like Kotlin's maxBy.
        let mut unfinished: Option<(usize, i64)> = None;
        for (at, entry) in progress.iter().enumerate() {
            if let Some(entry) = entry.filter(|entry| !entry.finished)
                && unfinished.is_none_or(|(_, latest)| entry.updated_at > latest)
            {
                unfinished = Some((at, entry.updated_at));
            }
        }
        let unfinished = unfinished.map(|(at, _)| at);
        let last_finished = progress.iter().rposition(|entry| entry.is_some_and(|entry| entry.finished));
        let finished = unfinished.is_none() && last_finished == Some(last);
        let listened_index = unfinished.or(last_finished.map(|at| (at + 1).min(last)));
        Self { progress, finished, listened_index, resume_index: if finished { 0 } else { listened_index.unwrap_or(0) } }
    }

    pub fn action_label(&self) -> &'static str {
        if self.finished {
            "从头播放"
        } else if self.listened_index.is_some() {
            "继续收听"
        } else {
            "开始收听"
        }
    }

    pub fn resume_position(&self, book: &Audiobook, index: usize) -> i64 {
        self.progress.get(index).copied().flatten().map(|entry| entry.resume_position(&book.episodes[index])).unwrap_or(0)
    }

    pub fn label(&self, index: usize) -> Option<String> {
        self.progress.get(index)?.as_ref()?.label()
    }
}

#[derive(Default)]
pub struct AudiobookProgressStore {
    pub entries: HashMap<String, EpisodeProgress>,
    file: Option<PathBuf>,
}

impl AudiobookProgressStore {
    pub fn load(account_id: Option<&str>) -> Self {
        let file = account_id.map(|id| storage::path(&format!("audiobook-{id}.json")));
        let entries = file.as_deref().and_then(storage::read_json).unwrap_or_default();
        Self { entries, file }
    }

    pub fn record(&mut self, episode_id: &str, entry: EpisodeProgress) {
        let Some(file) = &self.file else { return };
        let unchanged = self.entries.get(episode_id).is_some_and(|old| EpisodeProgress { updated_at: entry.updated_at, ..*old } == entry);
        if !unchanged {
            self.entries.insert(episode_id.to_string(), entry);
            storage::write_json(file.clone(), self.entries.clone());
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::data::models::EmbyUserData;
    use std::sync::Arc;

    const LENGTH: i64 = 600_000;

    fn episode(id: &str) -> EmbyAudioItem {
        EmbyAudioItem { id: id.into(), run_time_ticks: Some(LENGTH * 10_000), ..Default::default() }
    }

    fn book() -> Audiobook {
        let episodes = vec![Arc::new(episode("first")), Arc::new(episode("second"))];
        Audiobook { id: "book".into(), title: "Book".into(), author: "Author".into(), episodes }
    }

    fn state(local: &[(&str, EpisodeProgress)], refreshed: &[EmbyAudioItem], playing: Option<&str>) -> ListeningState {
        let local = local.iter().map(|(id, entry)| (id.to_string(), *entry)).collect();
        let refreshed = refreshed.iter().map(|item| (item.id.clone(), Arc::new(item.clone()))).collect();
        ListeningState::new(&book(), &local, &refreshed, playing)
    }

    #[test]
    fn resumes_last_listened_unfinished_chapter() {
        let earlier = EpisodeProgress { position_ms: 180_000, duration_ms: LENGTH, updated_at: 100, finished: false };
        let state = state(&[("first", earlier), ("second", EpisodeProgress::from_playback(81_000, LENGTH, false, 200))], &[], None);
        assert_eq!(state.resume_index, 1);
        assert_eq!(state.resume_position(&book(), 1), 81_000);
        assert_eq!(state.label(1).as_deref(), Some("上次 1:21"));
    }

    #[test]
    fn completed_chapter_advances_and_completed_book_starts_over() {
        let complete = EpisodeProgress::from_playback(LENGTH - 5_000, LENGTH, false, 100);
        let one = state(&[("first", complete)], &[], None);
        assert_eq!(one.label(0).as_deref(), Some("已听完"));
        assert_eq!((one.resume_index, one.resume_position(&book(), 1)), (1, 0));
        let done = state(&[("first", complete), ("second", complete)], &[], None);
        assert!(done.finished);
        assert_eq!((done.resume_index, done.resume_position(&book(), 0)), (0, 0));
    }

    #[test]
    fn newer_emby_position_wins_unless_the_chapter_is_playing_here() {
        let saved = EpisodeProgress { position_ms: 45_000, duration_ms: LENGTH, updated_at: 1_000, finished: false };
        let mut server = episode("first");
        server.user_data = Some(EmbyUserData {
            playback_position_ticks: Some(730_000_000),
            last_played_date: Some("2026-12-08T10:11:12.7654321".into()),
            ..Default::default()
        });
        let local = [("first", saved)];
        assert_eq!(state(&local, &[server.clone()], None).resume_position(&book(), 0), 73_000);
        assert_eq!(state(&local, &[server.clone()], Some("first")).resume_position(&book(), 0), 45_000);
        server.user_data.as_mut().unwrap().last_played_date = None;
        assert_eq!(state(&local, &[server], None).resume_position(&book(), 0), 45_000);
    }

    #[test]
    fn beginning_and_near_end_positions_do_not_resume() {
        let near_end = EpisodeProgress::from_playback(LENGTH - 11_000, LENGTH, false, 200);
        assert!(!near_end.finished);
        assert_eq!(near_end.resume_position(&episode("first")), 0);
        assert_eq!(EpisodeProgress::from_playback(5_000, LENGTH, false, 100).resume_position(&episode("first")), 0);
        assert!(EpisodeProgress::from_playback(100_000, 0, true, 100).finished);
    }
}
