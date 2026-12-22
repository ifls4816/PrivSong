//! Pages that are one list of songs: the library, favorites, what was played, what was added and
//! today's picks.

use super::header;
use crate::data::models::{Song, clock_text};
use crate::state::app;
use crate::ui::icons;
use crate::ui::menus::play;
use crate::ui::song_table::SongTable;
use crate::ui::widgets::{empty_state, loading, text_button};
use gpui_kit::prelude::*;
use gpui_kit::*;

#[derive(Clone, PartialEq)]
pub enum Source {
    Library,
    Favorites,
    RecentlyPlayed,
    RecentlyAdded,
    Daily,
    Search(String),
}

pub struct SongList {
    source: Source,
    table: Entity<SongTable>,
    /// Favorites come from the server, which may know of some made elsewhere.
    favorites: Option<Vec<Song>>,
    fetching: bool,
    _subscriptions: [Subscription; 2],
}

impl SongList {
    pub fn new(source: Source, cx: &mut Context<Self>) -> Self {
        let table = cx.new(|cx| SongTable::new(Vec::new(), cx));
        let library = app(cx).library.clone();
        let mut page = Self {
            fetching: source == Source::Favorites,
            _subscriptions: [cx.observe(&library, |this, _, cx| this.update_songs(cx)), cx.observe(&table, |_, _, cx| cx.notify())],
            source,
            table,
            favorites: None,
        };
        page.update_songs(cx);
        page.fetch(cx);
        page
    }

    fn fetch(&mut self, cx: &mut Context<Self>) {
        let library = app(cx).library.clone();
        let request = match self.source.clone() {
            Source::Favorites => library.update(cx, |library, cx| library.request(cx, |client, session| client.favorite_songs(session))),
            _ => return,
        };
        cx.spawn(async move |this, cx| {
            let songs = request.await;
            let _ = this.update(cx, |this, cx| {
                this.favorites = songs.ok();
                this.fetching = false;
                this.update_songs(cx);
            });
        })
        .detach();
    }

    fn update_songs(&mut self, cx: &mut Context<Self>) {
        let library = app(cx).library.read(cx);
        let songs: Vec<Song> = match &self.source {
            Source::Library => library.songs().clone(),
            Source::RecentlyPlayed => library.recently_played(),
            Source::RecentlyAdded => library.snapshot().recently_added.clone(),
            Source::Daily => library.snapshot().random_songs.clone(),
            Source::Search(term) => {
                crate::data::search::search_library(library.songs(), library.albums(), library.artists(), term).songs
            }
            // The library's own hearts, plus any the server alone knew about.
            Source::Favorites => {
                let listed: Vec<Song> = library.songs().iter().filter(|song| song.is_favorite()).cloned().collect();
                let others = self.favorites.iter().flatten().filter(|song| library.song(&song.id).is_none() && library.is_favorite(song)).cloned();
                listed.iter().cloned().chain(others).collect()
            }
        };
        let current = self.table.read(cx).songs().clone();
        if *current != songs {
            self.table.update(cx, |table, cx| table.set_songs(songs, cx));
        }
        cx.notify();
    }
}

impl Render for SongList {
    fn render(&mut self, _: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let library = app(cx).library.read(cx);
        let (refreshing, error) = (library.refreshing, library.error.clone());
        let songs = self.table.read(cx).songs().clone();
        let name: SharedString = match &self.source {
            Source::Library => "歌曲".into(),
            Source::Favorites => "我喜欢的".into(),
            Source::RecentlyPlayed => "最近播放".into(),
            Source::RecentlyAdded => "最近添加".into(),
            Source::Daily => "每日推荐".into(),
            Source::Search(term) => format!("歌曲 · {term}").into(),
        };
        let detail = (!songs.is_empty()).then(|| format!("{} 首 · {}", songs.len(), clock_text(songs.iter().map(|song| song.duration_ms()).sum())));
        let (all, shuffled) = (songs.clone(), songs.clone());
        let actions = div().flex().gap(px(8.)).when(!songs.is_empty(), |actions| {
            actions
                .child(text_button("play-all", "播放").glyph(icons::PLAY).accent().on_click(move |_, _, cx| play(all.to_vec(), Some(0), false, cx)))
                .child(text_button("shuffle-all", "随机播放").glyph(icons::SHUFFLE).on_click(move |_, _, cx| play(shuffled.to_vec(), None, true, cx)))
        });
        let page = div().flex().flex_col().size_full().child(header(name, detail, actions, cx));
        if !songs.is_empty() {
            return page.child(self.table.clone());
        }
        if self.fetching || refreshing && matches!(self.source, Source::Library | Source::RecentlyAdded | Source::Daily) {
            return page.child(loading("正在载入…", cx));
        }
        let message = match (&self.source, error) {
            (Source::Library, Some(error)) => format!("载入失败：{error}"),
            (Source::Favorites, _) => "还没有喜欢的歌曲。点歌曲旁的心形就能加进来。".into(),
            (Source::RecentlyPlayed, _) => "播放过的歌曲会出现在这里。".into(),
            _ => "资料库里还没有歌曲".into(),
        };
        page.child(empty_state(icons::SONG, message, cx))
    }
}
