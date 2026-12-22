//! Local library search, ranked like the Android app's LibrarySearch.

use super::models::*;
use std::collections::HashSet;
use std::sync::Arc;

#[derive(Clone, Debug, PartialEq)]
pub enum SearchMatch {
    Song(Song),
    Album(Arc<MusicAlbum>),
    Artist(Arc<MusicArtist>),
}

#[derive(Clone, Debug, Default, PartialEq)]
pub struct SearchResults {
    pub songs: Vec<Song>,
    pub albums: Vec<Arc<MusicAlbum>>,
    pub artists: Vec<Arc<MusicArtist>>,
    pub suggestions: Vec<String>,
    pub best: Option<SearchMatch>,
}

pub fn search_library(songs: &[Song], albums: &[Arc<MusicAlbum>], artists: &[Arc<MusicArtist>], raw: &str) -> SearchResults {
    let term = raw.trim().to_lowercase();
    if term.is_empty() {
        return SearchResults::default();
    }
    let tokens: Vec<&str> = term.split_whitespace().collect();
    // 0 the name itself, 1 a prefix, 2 inside it, 3 every word somewhere in the row.
    let rank = |title: &str, secondary: &dyn Fn() -> String| -> Option<u8> {
        let name = title.to_lowercase();
        if name == term {
            Some(0)
        } else if name.starts_with(&term) {
            Some(1)
        } else if name.contains(&term) {
            Some(2)
        } else {
            let fields = format!("{name} {}", secondary().to_lowercase());
            tokens.iter().all(|token| fields.contains(token)).then_some(3)
        }
    };
    fn ranked<T: Clone>(items: &[T], rank: impl Fn(&T) -> Option<u8>) -> Vec<(T, u8)> {
        let mut found: Vec<(T, u8)> = items.iter().filter_map(|item| Some((item.clone(), rank(item)?))).collect();
        found.sort_by_key(|(_, rank)| *rank);
        found
    }
    let songs = ranked(songs, |song| {
        rank(&song.name, &|| format!("{} {}", song.album.as_deref().unwrap_or(""), song.artist_line()))
    });
    let albums = ranked(albums, |album| rank(&album.title, &|| album.artist.clone()));
    let artists = ranked(artists, |artist| rank(&artist.name, &String::new));

    let best = [
        songs.first().map(|(song, rank)| (SearchMatch::Song(song.clone()), *rank)),
        artists.first().map(|(artist, rank)| (SearchMatch::Artist(artist.clone()), *rank)),
        albums.first().map(|(album, rank)| (SearchMatch::Album(album.clone()), *rank)),
    ]
    .into_iter()
    .flatten()
    .min_by_key(|(_, rank)| *rank)
    .filter(|(_, rank)| *rank <= 1)
    .map(|(found, _)| found);

    let mut seen = HashSet::new();
    let suggestions = (artists.iter().filter(|(_, rank)| *rank == 1).map(|(artist, _)| &artist.name))
        .chain(albums.iter().filter(|(_, rank)| *rank == 1).map(|(album, _)| &album.title))
        .chain(songs.iter().filter(|(_, rank)| *rank == 1).map(|(song, _)| &song.name))
        .filter(|name| seen.insert(name.to_lowercase()))
        .take(4)
        .cloned()
        .collect();

    fn top<T>(items: Vec<(T, u8)>, count: usize) -> Vec<T> {
        items.into_iter().take(count).map(|(item, _)| item).collect()
    }
    SearchResults { songs: top(songs, 200), albums: top(albums, 30), artists: top(artists, 30), suggestions, best }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn exact_match_beats_prefix_and_suggestions_do_not_duplicate_names() {
        let song = |id: &str, name: &str| {
            Arc::new(EmbyAudioItem { id: id.into(), name: name.into(), album: Some("Live".into()), ..Default::default() })
        };
        let (first, duplicate, exact) = (song("1", "Love Again"), song("3", "LOVE AGAIN"), song("2", "Love"));
        let songs = vec![first, duplicate, exact.clone()];
        let result = search_library(&songs, &music_albums(&songs), &music_artists(&songs), " LOVE ");
        assert_eq!(result.best, Some(SearchMatch::Song(exact.clone())));
        assert_eq!(result.songs[0], exact);
        assert_eq!(result.suggestions, ["Love Again"]);
    }
}
