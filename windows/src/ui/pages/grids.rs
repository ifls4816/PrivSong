//! Cards: albums, artists, audiobooks and playlists, in a grid that builds only the rows in view.

use super::header;
use crate::data::models::Song;
use crate::state::app;
use crate::ui::icons::{self, icon};
use crate::ui::menus::{DraggedSongs, play, play_playlist, playlist_menu, song_menu};
use crate::ui::root::{Route, content_width, navigate};
use crate::ui::theme::palette;
use crate::ui::widgets::{Pressable, cover, cover_pixels, empty_state, loading, text_button};
use crate::ui::dialogs;
use gpui_kit::component::scroll::Scrollbar;
use gpui_kit::component::menu::ContextMenuExt;
use gpui_kit::prelude::*;
use gpui_kit::*;
use std::rc::Rc;

/// What a card opens, plays and offers on a right click.
#[derive(Clone)]
pub struct Card {
    pub title: SharedString,
    pub subtitle: SharedString,
    pub url: Option<String>,
    pub glyph: char,
    pub circle: bool,
    /// None plays instead: a card that is a song.
    pub route: Option<Route>,
    pub play: Rc<dyn Fn(&mut App)>,
    pub songs: Vec<Song>,
}

pub const CARD_GAP: f32 = 12.;

/// How many cards fit in `width`, and how wide each is then.
pub fn card_columns(width: f32) -> (usize, f32) {
    let columns = (((width + CARD_GAP) / (168. + CARD_GAP)).floor() as usize).max(2);
    (columns, ((width - CARD_GAP * (columns as f32 - 1.)) / columns as f32).floor())
}

pub fn card_height(width: f32) -> f32 {
    width + 52.
}

fn songs_card(songs: &[Song]) -> Rc<dyn Fn(&mut App)> {
    let songs = songs.to_vec();
    Rc::new(move |cx| play(songs.clone(), Some(0), false, cx))
}

impl Card {
    pub fn album(album: &crate::data::models::MusicAlbum, pixels: u32, cx: &App) -> Self {
        Self {
            title: album.title.clone().into(),
            subtitle: album.artist.clone().into(),
            url: album.songs.first().and_then(|song| app(cx).library.read(cx).image_url(song, pixels)),
            glyph: icons::ALBUM,
            circle: false,
            route: Some(Route::Album(album.id.clone())),
            play: songs_card(&album.songs),
            songs: album.songs.clone(),
        }
    }

    pub fn artist(artist: &crate::data::models::MusicArtist, pixels: u32, cx: &App) -> Self {
        Self {
            title: artist.name.clone().into(),
            subtitle: format!("{} 首", artist.songs.len()).into(),
            url: artist.songs.first().and_then(|song| app(cx).library.read(cx).image_url(song, pixels)),
            glyph: icons::ARTIST,
            circle: true,
            route: Some(Route::Artist(artist.name.clone())),
            play: songs_card(&artist.songs),
            songs: artist.songs.clone(),
        }
    }

    pub fn audiobook(book: &crate::data::models::Audiobook, pixels: u32, cx: &App) -> Self {
        let id = book.id.clone();
        Self {
            title: book.title.clone().into(),
            subtitle: book.author.clone().into(),
            url: book.episodes.first().and_then(|song| app(cx).library.read(cx).image_url(song, pixels)),
            glyph: icons::BOOK,
            circle: false,
            route: Some(Route::Audiobook(book.id.clone())),
            play: Rc::new(move |cx| super::detail::resume_book(&id, cx)),
            songs: Vec::new(),
        }
    }

    pub fn playlist(playlist: &crate::data::models::MusicPlaylist, pixels: u32, cx: &App) -> Self {
        let id = playlist.id.clone();
        Self {
            title: playlist.name.clone().into(),
            subtitle: playlist.song_count.map(|count| format!("{count} 首")).unwrap_or_default().into(),
            url: app(cx).library.read(cx).playlist_image_url(playlist, pixels),
            glyph: icons::PLAYLIST,
            circle: false,
            route: Some(Route::Playlist(playlist.id.clone())),
            play: Rc::new(move |cx| play_playlist(id.clone(), false, cx)),
            songs: Vec::new(),
        }
    }

    /// A song that plays its list from here.
    pub fn song(songs: &Rc<Vec<Song>>, at: usize, pixels: u32, cx: &App) -> Self {
        let song = &songs[at];
        let list = songs.clone();
        Self {
            title: song.name.clone().into(),
            subtitle: song.artist_line().into(),
            url: app(cx).library.read(cx).image_url(song, pixels),
            glyph: icons::SONG,
            circle: false,
            route: None,
            play: Rc::new(move |cx| play(list.to_vec(), Some(at), false, cx)),
            songs: vec![song.clone()],
        }
    }

    pub fn render(self, id: impl Into<ElementId>, width: f32, cx: &App) -> AnyElement {
        let p = palette(cx);
        let id = id.into();
        let group = SharedString::from(format!("card-{id:?}"));
        let size = width - 16.;
        let (start, open, start_open) = (self.play.clone(), self.route.clone(), self.play.clone());
        let songs = self.songs;
        let playlist = match &self.route {
            Some(Route::Playlist(id)) => app(cx).library.read(cx).playlist(id).cloned(),
            _ => None,
        };
        let card = div()
            .id(id)
            .group(group.clone())
            .flex()
            .flex_col()
            .flex_none()
            .w(px(width))
            .h(px(card_height(width)))
            .p(px(8.))
            .gap(px(8.))
            .rounded(px(8.))
            .cursor_pointer()
            .pressable(self.title.clone(), cx)
            .on_click(move |_, _, cx| match &open {
                Some(route) => navigate(route.clone(), cx),
                None => start_open(cx),
            })
            .child(
                div()
                    .relative()
                    .child({
                        let cover = cover(self.url, size).glyph(self.glyph).radius(6.);
                        if self.circle { cover.circle() } else { cover }
                    })
                    .child(
                        div()
                            .id("play")
                            .absolute()
                            .right(px(8.))
                            .bottom(px(8.))
                            .size(px(40.))
                            .flex()
                            .items_center()
                            .justify_center()
                            .rounded_full()
                            .bg(p.accent)
                            .text_color(p.on_accent)
                            .shadow_md()
                            .invisible()
                            .group_hover(group, |style| style.visible())
                            .hover(|style| style.opacity(0.9))
                            .role(Role::Button)
                            .aria_label(format!("播放 {}", self.title))
                            .child(icon(icons::PLAY, 16.))
                            .on_click(move |_, _, cx| {
                                cx.stop_propagation();
                                start(cx);
                            }),
                    ),
            )
            .child(
                div()
                    .flex()
                    .flex_col()
                    .min_w_0()
                    .when(self.circle, |text| text.text_center())
                    .child(div().truncate().child(self.title))
                    .child(div().truncate().text_size(px(12.)).line_height(px(16.)).text_color(p.text_secondary).child(self.subtitle)),
            );
        if let Some(playlist) = playlist {
            let menu = playlist.clone();
            return card
                .drag_over::<DraggedSongs>(move |style, _, _, _| style.bg(p.accent.opacity(0.2)))
                .on_drop(move |songs: &DraggedSongs, _, cx| crate::ui::menus::add_to_playlist(playlist.clone(), &songs.0, cx))
                .context_menu(move |popup, _, _| playlist_menu(popup, menu.clone()))
                .into_any_element();
        }
        if songs.is_empty() {
            return card.into_any_element();
        }
        let dragged = DraggedSongs(Rc::new(songs.clone()));
        card.on_drag(dragged, |dragged, _, _, cx| cx.new(|_| dragged.clone()))
            .context_menu(move |popup, window, cx| song_menu(popup, songs.clone(), None, window, cx))
            .into_any_element()
    }
}

#[derive(Clone, Copy, PartialEq)]
pub enum Kind {
    Albums,
    Artists,
    Audiobooks,
    Playlists,
}

pub struct Grid {
    kind: Kind,
    scroll: UniformListScrollHandle,
    _subscription: Subscription,
}

impl Grid {
    pub fn new(kind: Kind, cx: &mut Context<Self>) -> Self {
        let library = app(cx).library.clone();
        Self { kind, scroll: UniformListScrollHandle::new(), _subscription: cx.observe(&library, |_, _, cx| cx.notify()) }
    }

    fn count(&self, cx: &App) -> usize {
        let library = app(cx).library.read(cx);
        match self.kind {
            Kind::Albums => library.albums().len(),
            Kind::Artists => library.artists().len(),
            Kind::Audiobooks => library.audiobooks().len(),
            Kind::Playlists => library.snapshot().playlists.len(),
        }
    }

    fn cards(&self, range: std::ops::Range<usize>, pixels: u32, cx: &App) -> Vec<Card> {
        let library = app(cx).library.read(cx);
        match self.kind {
            Kind::Albums => library.albums()[range].iter().map(|album| Card::album(album, pixels, cx)).collect(),
            Kind::Artists => library.artists()[range].iter().map(|artist| Card::artist(artist, pixels, cx)).collect(),
            Kind::Audiobooks => library.audiobooks()[range].iter().map(|book| Card::audiobook(book, pixels, cx)).collect(),
            Kind::Playlists => library.playlists()[range].iter().map(|playlist| Card::playlist(playlist, pixels, cx)).collect(),
        }
    }
}

impl Render for Grid {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let count = self.count(cx);
        let refreshing = app(cx).library.read(cx).refreshing;
        let (name, unit, nothing) = match self.kind {
            Kind::Albums => ("专辑", "张", "资料库里还没有专辑"),
            Kind::Artists => ("艺人", "位", "资料库里还没有艺人"),
            Kind::Audiobooks => ("有声书", "本", "资料库里还没有有声书"),
            Kind::Playlists => ("歌单", "个", "还没有歌单。新建一个，再把歌曲拖进去。"),
        };
        let actions = div().when(self.kind == Kind::Playlists, |actions| {
            actions.child(text_button("new", "新建歌单").glyph(icons::ADD).accent().on_click(|_, window, cx| dialogs::new_playlist(Vec::new(), window, cx)))
        });
        let page = div().flex().flex_col().size_full().child(header(name, (count > 0).then(|| format!("{count} {unit}")), actions, cx));
        if count == 0 {
            return page.child(if refreshing { loading("正在载入…", cx) } else { empty_state(icons::ALBUM, nothing, cx) });
        }
        let (columns, width) = card_columns(content_width(window, cx) - 32. - 12.);
        let pixels = cover_pixels(width - 16., window.scale_factor());
        page.child(
            div()
                .relative()
                .flex_1()
                .min_h_0()
                .child(
                    uniform_list(
                        "grid",
                        count.div_ceil(columns),
                        cx.processor(move |this: &mut Self, rows: std::ops::Range<usize>, _, cx| {
                            // The list may have shrunk since the rows were counted.
                            let count = this.count(cx);
                            rows.map(|row| {
                                let first = (row * columns).min(count);
                                let cards = this.cards(first..(first + columns).min(count), pixels, cx);
                                div()
                                    .flex()
                                    .h(px(card_height(width) + CARD_GAP))
                                    .px(px(16.))
                                    .gap(px(CARD_GAP))
                                    .children(cards.into_iter().enumerate().map(|(at, card)| card.render(first + at, width, cx)))
                                    .into_any_element()
                            })
                            .collect::<Vec<_>>()
                        }),
                    )
                    .size_full()
                    .track_scroll(&self.scroll),
                )
                .child(div().absolute().inset_0().child(Scrollbar::vertical(&self.scroll))),
        )
    }
}
