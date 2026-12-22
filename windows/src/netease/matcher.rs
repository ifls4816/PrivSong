//! 「VIP 歌曲用 Emby 音源」: finds NetEase songs in the Emby library.

use crate::data::models::{EmbyAudioItem, Song};
use crate::platform::text::simplified;
use std::collections::{HashMap, HashSet};
use unicode_normalization::{UnicodeNormalization, char::is_combining_mark};

/// A NetEase list ready to show.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct NeteaseSongList {
    pub songs: Vec<Song>,
    /// Rows that can't be played.
    pub unavailable: HashSet<String>,
    /// Songs swapped in from the Emby library.
    pub from_library: HashSet<String>,
}

impl NeteaseSongList {
    pub fn plain(songs: Vec<Song>) -> Self {
        Self { songs, ..Default::default() }
    }

    /// What plays when the list is played: everything but the unavailable songs.
    pub fn playable(&self) -> Vec<Song> {
        self.songs.iter().filter(|song| !self.unavailable.contains(&song.id)).cloned().collect()
    }

    /// VIP songs are swapped for their library song, or kept and marked unavailable when there is
    /// none. A library song two NetEase songs match is listed once.
    pub fn resolving(songs: &[Song], library_song: impl Fn(&EmbyAudioItem) -> Option<Song>) -> Self {
        let mut list = Self::default();
        let mut listed = HashSet::new();
        for song in songs {
            if !song.netease.as_ref().is_some_and(|track| track.is_vip) {
                if listed.insert(song.id.clone()) {
                    list.songs.push(song.clone());
                }
            } else if let Some(found) = library_song(song) {
                if listed.insert(found.id.clone()) {
                    list.from_library.insert(found.id.clone());
                    list.songs.push(found);
                }
            } else if listed.insert(song.id.clone()) {
                list.unavailable.insert(song.id.clone());
                list.songs.push(song.clone());
            }
        }
        list
    }
}

struct SongKeys {
    title: String,
    base_title: String,
    artists: HashSet<String>,
}

impl SongKeys {
    fn new(song: &EmbyAudioItem) -> Self {
        let names = song.artists.iter().flatten().chain(&song.album_artist);
        Self { title: key(&song.name), base_title: key(&without_brackets(&song.name)), artists: artist_keys(names.map(String::as_str)) }
    }
}

struct Candidate {
    song: Song,
    artists: HashSet<String>,
}

/// Matches on the same title (ignoring case, width, spaces, punctuation and Traditional versus
/// Simplified Chinese; then also without bracketed parts such as 「(Live)」) and at least one
/// shared artist.
#[derive(Default)]
pub struct LibraryMatcher {
    candidates: Vec<Candidate>,
    by_title: HashMap<String, Vec<usize>>,
    by_base_title: HashMap<String, Vec<usize>>,
}

impl LibraryMatcher {
    pub fn new(library: &[Song]) -> Self {
        let mut matcher = Self::default();
        for song in library.iter().filter(|song| song.netease.is_none() && !song.is_audiobook_audio()) {
            let keys = SongKeys::new(song);
            if keys.title.is_empty() {
                continue;
            }
            let at = matcher.candidates.len();
            matcher.candidates.push(Candidate { song: song.clone(), artists: keys.artists });
            matcher.by_title.entry(keys.title).or_default().push(at);
            if !keys.base_title.is_empty() {
                matcher.by_base_title.entry(keys.base_title).or_default().push(at);
            }
        }
        matcher
    }

    pub fn resolve(&self, songs: &[Song]) -> NeteaseSongList {
        NeteaseSongList::resolving(songs, |song| {
            let keys = SongKeys::new(song);
            self.find(self.by_title.get(&keys.title), &keys).or_else(|| self.find(self.by_base_title.get(&keys.base_title), &keys))
        })
    }

    fn find(&self, places: Option<&Vec<usize>>, keys: &SongKeys) -> Option<Song> {
        let places = places?;
        let shared = places.iter().map(|at| &self.candidates[*at]).find(|candidate| shares_artist(&candidate.artists, &keys.artists));
        // Without artists to compare, only a title the library has once is trusted.
        let only = || (keys.artists.is_empty() && places.len() == 1).then(|| &self.candidates[places[0]]);
        shared.or_else(only).map(|candidate| candidate.song.clone())
    }
}

fn shares_artist(library: &HashSet<String>, artists: &HashSet<String>) -> bool {
    library.iter().any(|a| {
        artists.iter().any(|b| a == b || (a.chars().count().min(b.chars().count()) >= 2 && (a.contains(b.as_str()) || b.contains(a.as_str()))))
    })
}

/// Emby often keeps several artists in one string: 「周杰伦/费玉清」, 「A & B」.
fn artist_keys<'a>(names: impl Iterator<Item = &'a str>) -> HashSet<String> {
    const SEPARATORS: &[char] = &['/', '&', ',', '，', '、', ';', '；'];
    names.flat_map(|name| std::iter::once(name).chain(name.split(SEPARATORS))).map(key).filter(|key| !key.is_empty()).collect()
}

/// Lower-cased, half-width letters and digits only, with Traditional Chinese made Simplified.
fn key(text: &str) -> String {
    let folded: String = text.nfkd().filter(|c| !is_combining_mark(*c)).flat_map(char::to_lowercase).collect();
    let folded = if folded.is_ascii() { folded } else { simplified(&folded) };
    folded.chars().filter(|c| c.is_alphanumeric()).collect()
}

/// The title with each bracketed part, such as 「(Live)」 or 「【伴奏】」, taken out.
fn without_brackets(title: &str) -> String {
    let mut result = String::new();
    let mut rest = title;
    while let Some(open) = rest.find(['(', '[', '（', '【'])
        && let Some(close) = rest[open..].find([')', ']', '）', '】'])
    {
        result.push_str(&rest[..open]);
        let after = &rest[open + close..];
        rest = &after[after.chars().next().map_or(0, char::len_utf8)..];
    }
    result + rest
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::netease::models::{NeteaseSource, parse_songs};
    use serde_json::json;

    fn ids(songs: &[Song]) -> Vec<&str> {
        songs.iter().map(|song| song.id.as_str()).collect()
    }

    #[test]
    fn vip_likes_play_from_the_library_or_are_unavailable() {
        let library: Vec<Song> = serde_json::from_value(json!([
            {"Id": "a1", "Name": "晴天", "Artists": ["周杰伦"]},
            {"Id": "a2", "Name": "七里香", "Artists": ["周杰伦/费玉清"]},
            {"Id": "a3", "Name": "稻香", "Artists": ["别的歌手"]},
            {"Id": "a4", "Name": "Hello World", "AlbumArtist": "Adele"},
            {"Id": "a5", "Name": "说好的幸福呢", "Artists": ["周杰倫"]},
            {"Id": "a6", "Name": "Hello", "Artists": ["Adele"]},
        ]))
        .unwrap();
        let like = |id: i32, name: &str, artist: &str, fee: i32| json!({"id": id, "name": name, "ar": [{"name": artist}], "fee": fee});
        let likes = parse_songs(
            &json!([
                like(1, "晴天", "周杰伦", 1),
                like(2, "七里香 (Live)", "周杰伦", 1),
                like(3, "稻香", "周杰伦", 1),
                like(4, "免费歌", "某人", 8),
                like(5, "ＨＥＬＬＯ ｗｏｒｌｄ!", "ADELE", 1),
                like(6, "晴天", "周杰伦", 1),
                like(7, "說好的幸福呢", "周杰伦", 1),
                like(8, "Hello", "Lionel Richie", 1),
            ]),
            NeteaseSource::Likes,
        )
        .unwrap();
        let list = LibraryMatcher::new(&library).resolve(&likes);
        assert_eq!(ids(&list.songs), ["a1", "a2", "netease:3", "netease:4", "a4", "a5", "netease:8"]);
        assert_eq!(list.unavailable, HashSet::from(["netease:3".to_string(), "netease:8".into()]));
        assert_eq!(ids(&list.playable()), ["a1", "a2", "netease:4", "a4", "a5"]);
        assert_eq!(list.from_library.len(), 4);
    }

    #[test]
    fn match_keys() {
        assert_eq!(key("ＨＥＬＬＯ ｗｏｒｌｄ!"), "helloworld");
        assert_eq!(without_brackets("七里香 (Live)【伴奏】"), "七里香 ");
        assert_eq!(without_brackets("Intro (unfinished"), "Intro (unfinished");
        assert_eq!(artist_keys(["周杰伦/费玉清"].into_iter()), HashSet::from(["周杰伦费玉清".to_string(), "周杰伦".into(), "费玉清".into()]));
    }
}
