//! The play queue as a value: songs in play order, each place with a key of its own so a row that
//! moves stays itself, and the order from before shuffling. The rules here don't need a player.
//! Same behaviour as the iOS PlaybackQueue.

use crate::data::models::Song;
use serde::{Deserialize, Serialize};
use std::collections::{HashMap, HashSet};
use std::sync::atomic::{AtomicU64, Ordering};

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum RepeatMode {
    #[default]
    None,
    All,
    One,
}

impl RepeatMode {
    pub fn next(self) -> Self {
        match self {
            Self::None => Self::All,
            Self::All => Self::One,
            Self::One => Self::None,
        }
    }

    pub fn title(self) -> &'static str {
        match self {
            Self::None => "循环：关",
            Self::All => "列表循环",
            Self::One => "单曲循环",
        }
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct Entry {
    pub key: u64,
    pub song: Song,
}

fn entry(song: Song) -> Entry {
    static NEXT: AtomicU64 = AtomicU64::new(1);
    Entry { key: NEXT.fetch_add(1, Ordering::Relaxed), song }
}

#[derive(Clone, Debug, Default)]
pub struct Queue {
    pub entries: Vec<Entry>,
    pub current: Option<usize>,
    pub repeat: RepeatMode,
    /// The songs in the order from before shuffling; Some while shuffled.
    unshuffled: Option<Vec<Song>>,
}

/// What's saved between runs.
#[derive(Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct SavedQueue {
    pub songs: Vec<Song>,
    pub index: usize,
    pub position_ms: i64,
    pub repeat: RepeatMode,
    pub unshuffled: Option<Vec<Song>>,
}

fn shuffle<T>(items: &mut [T]) {
    for at in (1..items.len()).rev() {
        let random = u64::from_le_bytes(crate::netease::crypto::random_bytes());
        items.swap(at, (random % (at as u64 + 1)) as usize);
    }
}

impl Queue {
    pub fn is_shuffled(&self) -> bool {
        self.unshuffled.is_some()
    }

    pub fn current_entry(&self) -> Option<&Entry> {
        self.entries.get(self.current?)
    }

    pub fn current_song(&self) -> Option<&Song> {
        self.current_entry().map(|entry| &entry.song)
    }

    /// Replaces the queue. Shuffled, `start` (or a random song) comes first and the rest follow in
    /// a random order; the list's own order is kept for when shuffling is turned off.
    pub fn set(&mut self, songs: Vec<Song>, start: Option<usize>, shuffled: bool) {
        self.unshuffled = shuffled.then(|| songs.clone());
        self.entries = songs.into_iter().map(entry).collect();
        if self.entries.is_empty() {
            self.current = None;
        } else if shuffled {
            shuffle(&mut self.entries);
            if let Some(song) = start.and_then(|at| self.unshuffled.as_ref()?.get(at)) {
                let at = self.entries.iter().position(|entry| entry.song.id == song.id).unwrap_or(0);
                self.entries[..=at].rotate_right(1);
            }
            self.current = Some(0);
        } else {
            self.current = Some(start.unwrap_or(0).min(self.entries.len() - 1));
        }
    }

    pub fn set_shuffled(&mut self, shuffled: bool) {
        if shuffled == self.is_shuffled() {
            return;
        }
        if shuffled {
            self.unshuffled = Some(self.entries.iter().map(|entry| entry.song.clone()).collect());
            // Everything goes back into the draw, with the current song first.
            if let Some(at) = self.current {
                self.entries[..=at].rotate_right(1);
                shuffle(&mut self.entries[1..]);
                self.current = Some(0);
            } else {
                shuffle(&mut self.entries);
            }
        } else if let Some(original) = self.unshuffled.take() {
            let playing = self.current_entry().map(|entry| entry.key);
            // Each song takes back the entry it has now.
            let mut by_id: HashMap<String, Vec<Entry>> = HashMap::new();
            for entry in self.entries.drain(..).rev() {
                by_id.entry(entry.song.id.clone()).or_default().push(entry);
            }
            self.entries = original.iter().filter_map(|song| by_id.get_mut(&song.id)?.pop()).collect();
            self.current = playing.and_then(|key| self.place_of(key));
        }
    }

    pub fn place_of(&self, key: u64) -> Option<usize> {
        self.entries.iter().position(|entry| entry.key == key)
    }

    /// `offset` steps from the current entry, as 下一首 and 上一首 move: past either end it wraps
    /// round on repeat, else there is none.
    pub fn step(&self, offset: isize) -> Option<usize> {
        let target = self.current? as isize + offset;
        if (0..self.entries.len() as isize).contains(&target) {
            return Some(target as usize);
        }
        (self.repeat != RepeatMode::None).then(|| if offset > 0 { 0 } else { self.entries.len() - 1 })
    }

    /// What plays when the current song ends by itself. None on repeat-one, which replays it.
    pub fn following(&self) -> Option<usize> {
        if self.repeat == RepeatMode::One { None } else { self.step(1) }
    }

    /// Queues songs right after the current one, or at the end. A song already waiting moves
    /// there instead of being listed twice.
    pub fn insert(&mut self, songs: &[Song], next: bool) {
        let playing = self.current_entry().map(|entry| entry.key);
        let ids: HashSet<&str> = songs.iter().map(|song| song.id.as_str()).collect();
        self.entries.retain(|entry| Some(entry.key) == playing || !ids.contains(entry.song.id.as_str()));
        self.current = playing.and_then(|key| self.place_of(key));
        let playing_id = self.current_song().map(|song| song.id.clone());
        let new: Vec<Entry> = songs.iter().filter(|song| Some(&song.id) != playing_id.as_ref()).cloned().map(entry).collect();
        let at = if next { self.current.map_or(0, |at| at + 1) } else { self.entries.len() };
        self.entries.splice(at..at, new);
        self.current = self.current.or((!self.entries.is_empty()).then_some(0));
        self.reconcile();
    }

    /// Takes out an entry that isn't playing.
    pub fn remove(&mut self, key: u64) {
        let Some(at) = self.place_of(key).filter(|at| Some(*at) != self.current) else { return };
        self.entries.remove(at);
        if let Some(current) = &mut self.current
            && at < *current
        {
            *current -= 1;
        }
        self.reconcile();
    }

    /// Moves an upcoming entry to just before the one at `before` (the end when that's the
    /// length). What has played and the current entry stay put.
    pub fn move_upcoming(&mut self, key: u64, before: usize) {
        let first = self.current.map_or(0, |at| at + 1);
        let Some(from) = self.place_of(key).filter(|at| *at >= first) else { return };
        let before = before.clamp(first, self.entries.len());
        let moved = self.entries.remove(from);
        self.entries.insert(if from < before { before - 1 } else { before }, moved);
    }

    pub fn clear_upcoming(&mut self) {
        let Some(current) = self.current else { return };
        self.entries.truncate(current + 1);
        self.repeat = RepeatMode::None;
        self.unshuffled = None;
    }

    /// Shows changed songs (a favorite flipped, a refreshed library) without touching the order.
    pub fn refresh_songs(&mut self, latest: impl Fn(&str) -> Option<Song>) -> bool {
        let mut changed = false;
        for song in self.entries.iter_mut().map(|entry| &mut entry.song).chain(self.unshuffled.iter_mut().flatten()) {
            if let Some(latest) = latest(&song.id).filter(|latest| latest != song) {
                *song = latest;
                changed = true;
            }
        }
        changed
    }

    /// Keeps the order from before shuffling in step: songs taken out leave it, new ones join its end.
    fn reconcile(&mut self) {
        let Some(original) = &mut self.unshuffled else { return };
        let queued: HashSet<&str> = self.entries.iter().map(|entry| entry.song.id.as_str()).collect();
        original.retain(|song| queued.contains(song.id.as_str()));
        let known: HashSet<String> = original.iter().map(|song| song.id.clone()).collect();
        original.extend(self.entries.iter().filter(|entry| !known.contains(&entry.song.id)).map(|entry| entry.song.clone()));
    }

    pub fn save(&self, position_ms: i64) -> SavedQueue {
        SavedQueue {
            songs: self.entries.iter().map(|entry| entry.song.clone()).collect(),
            index: self.current.unwrap_or(0),
            position_ms,
            repeat: self.repeat,
            unshuffled: self.unshuffled.clone(),
        }
    }

    pub fn restore(saved: SavedQueue) -> Self {
        let entries: Vec<Entry> = saved.songs.into_iter().map(entry).collect();
        let current = (!entries.is_empty()).then(|| saved.index.min(entries.len() - 1));
        Self { entries, current, repeat: saved.repeat, unshuffled: saved.unshuffled }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::data::models::EmbyAudioItem;
    use std::sync::Arc;

    fn songs(ids: &str) -> Vec<Song> {
        ids.chars().map(|id| Arc::new(EmbyAudioItem { id: id.into(), ..Default::default() })).collect()
    }

    fn ids(queue: &Queue) -> String {
        queue.entries.iter().map(|entry| entry.song.id.as_str()).collect()
    }

    fn queue(ids: &str, at: usize) -> Queue {
        let mut queue = Queue::default();
        queue.set(songs(ids), Some(at), false);
        queue
    }

    fn playing(queue: &Queue) -> &str {
        &queue.current_song().unwrap().id
    }

    #[test]
    fn steps_stop_at_the_ends_unless_repeating() {
        let mut queue = queue("abc", 2);
        assert_eq!((queue.step(1), queue.step(-1), queue.following()), (None, Some(1), None));
        queue.repeat = RepeatMode::All;
        assert_eq!((queue.step(1), queue.following()), (Some(0), Some(0)));
        queue.current = Some(0);
        assert_eq!(queue.step(-1), Some(2));
        // 下一首 still moves on repeat-one; only the song's own end replays it.
        queue.repeat = RepeatMode::One;
        assert_eq!((queue.step(1), queue.following()), (Some(1), None));
    }

    #[test]
    fn shuffling_keeps_the_current_song_and_turning_it_off_restores_the_order() {
        let mut queue = queue("abcdefghij", 4);
        let key = queue.current_entry().unwrap().key;
        queue.set_shuffled(true);
        assert_eq!((playing(&queue), queue.current), ("e", Some(0)));
        let mut sorted: Vec<char> = ids(&queue).chars().collect();
        sorted.sort();
        assert_eq!(sorted.into_iter().collect::<String>(), "abcdefghij");
        queue.set_shuffled(false);
        assert_eq!((ids(&queue).as_str(), queue.current), ("abcdefghij", Some(4)));
        assert_eq!(queue.current_entry().unwrap().key, key);
    }

    #[test]
    fn starting_shuffled_puts_the_picked_song_first() {
        let mut queue = Queue::default();
        queue.set(songs("abcdef"), Some(3), true);
        assert_eq!(playing(&queue), "d");
        assert_eq!(queue.entries.len(), 6);
        queue.set(songs(""), None, true);
        assert_eq!(queue.current, None);
    }

    #[test]
    fn edits_while_shuffled_carry_over_to_the_original_order() {
        let mut queue = queue("abcd", 0);
        queue.set_shuffled(true);
        let c = queue.entries.iter().find(|entry| entry.song.id == "c").unwrap().key;
        queue.remove(c);
        queue.insert(&songs("x"), true);
        assert_eq!(queue.entries[1].song.id, "x");
        queue.set_shuffled(false);
        assert_eq!(ids(&queue), "abdx");
    }

    #[test]
    fn inserting_a_queued_song_moves_it() {
        let mut queue = queue("abcd", 1);
        queue.insert(&songs("ad"), true);
        assert_eq!((ids(&queue).as_str(), playing(&queue)), ("badc", "b"));
        queue.insert(&songs("b"), false);
        assert_eq!((ids(&queue).as_str(), queue.current), ("badc", Some(0)));
        let mut empty = Queue::default();
        empty.insert(&songs("z"), false);
        assert_eq!(empty.current, Some(0));
    }

    #[test]
    fn only_upcoming_entries_move() {
        let mut queue = queue("abcde", 1);
        let key = |queue: &Queue, id: &str| queue.entries.iter().find(|entry| entry.song.id == id).unwrap().key;
        queue.move_upcoming(key(&queue, "e"), 2);
        assert_eq!(ids(&queue), "abecd");
        queue.move_upcoming(key(&queue, "e"), 5);
        assert_eq!(ids(&queue), "abcde");
        queue.move_upcoming(key(&queue, "c"), 0);
        queue.move_upcoming(key(&queue, "a"), 5);
        queue.move_upcoming(key(&queue, "b"), 5);
        assert_eq!((ids(&queue).as_str(), queue.current), ("abcde", Some(1)));
    }

    #[test]
    fn removing_keeps_the_current_entry() {
        let mut queue = queue("abc", 1);
        let keys: Vec<u64> = queue.entries.iter().map(|entry| entry.key).collect();
        queue.remove(keys[1]);
        queue.remove(keys[0]);
        assert_eq!((ids(&queue).as_str(), queue.current), ("bc", Some(0)));
        queue.clear_upcoming();
        assert_eq!(ids(&queue), "b");
    }

    #[test]
    fn a_queue_survives_saving() {
        let mut queue = queue("abc", 2);
        queue.repeat = RepeatMode::All;
        queue.set_shuffled(true);
        let text = serde_json::to_string(&queue.save(1_500)).unwrap();
        let saved: SavedQueue = serde_json::from_str(&text).unwrap();
        assert_eq!(saved.position_ms, 1_500);
        let mut restored = Queue::restore(saved);
        assert_eq!((playing(&restored), restored.repeat, restored.is_shuffled()), ("c", RepeatMode::All, true));
        restored.set_shuffled(false);
        assert_eq!(ids(&restored), "abc");
    }
}
