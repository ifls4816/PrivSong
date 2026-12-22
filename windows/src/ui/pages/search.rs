//! Search results as they're typed: the library first, and the server when the library has none.

use super::grids::{CARD_GAP, Card, card_columns};
use super::header;
use crate::data::models::Song;
use crate::data::search::{SearchMatch, SearchResults, search_library};
use crate::state::app;
use crate::ui::icons;
use crate::ui::menus::play;
use crate::ui::root::{Route, content_width, navigate};
use crate::ui::song_table::{ROW_HEIGHT, SongTable};
use crate::ui::theme::palette;
use crate::ui::widgets::{Pressable, cover, cover_pixels, empty_state, loading, subtitle};
use gpui_kit::component::scroll::ScrollableElement;
use gpui_kit::component::input::{InputEvent, InputState};
use gpui_kit::prelude::*;
use gpui_kit::*;
use std::time::Duration;

const SONGS_SHOWN: usize = 6;

pub struct SearchPage {
    input: Entity<InputState>,
    /// The term the results are for.
    term: String,
    results: SearchResults,
    server_songs: Vec<Song>,
    asking_server: bool,
    server_failed: bool,
    songs: Entity<SongTable>,
    scroll: ScrollHandle,
    task: Option<Task<()>>,
    _subscriptions: [Subscription; 2],
}

impl SearchPage {
    pub fn new(input: Entity<InputState>, cx: &mut Context<Self>) -> Self {
        let library = app(cx).library.clone();
        let subscriptions = [
            cx.subscribe(&input, |this, _, event, cx| {
                if matches!(event, InputEvent::Change) {
                    this.search(Duration::from_millis(150), cx);
                }
            }),
            cx.observe(&library, |this, _, cx| this.search(Duration::from_millis(150), cx)),
        ];
        let mut page = Self {
            input,
            term: String::new(),
            results: SearchResults::default(),
            server_songs: Vec::new(),
            asking_server: false,
            server_failed: false,
            songs: cx.new(|cx| SongTable::new(Vec::new(), cx)),
            scroll: ScrollHandle::new(),
            task: None,
            _subscriptions: subscriptions,
        };
        page.search(Duration::ZERO, cx);
        page
    }

    fn typed(&self, cx: &App) -> String {
        self.input.read(cx).value().trim().to_string()
    }

    fn all_songs(&self) -> &Vec<Song> {
        if self.results.songs.is_empty() { &self.server_songs } else { &self.results.songs }
    }

    fn search(&mut self, delay: Duration, cx: &mut Context<Self>) {
        let term = self.typed(cx);
        if term.is_empty() {
            self.task = None;
            self.term.clear();
            return cx.notify();
        }
        self.task = Some(cx.spawn(async move |this, cx| {
            cx.background_executor().timer(delay).await;
            let Ok((songs, albums, artists)) = this.read_with(cx, |_, cx| {
                let library = app(cx).library.read(cx);
                (library.songs().clone(), library.albums().clone(), library.artists().clone())
            }) else {
                return;
            };
            let wanted = term.clone();
            let results = crate::data::http::run(move || search_library(&songs, &albums, &artists, &wanted)).await;
            let asked = this.update(cx, |this, cx| {
                let same_term = this.term == term;
                this.term = term.clone();
                if this.results == results && same_term {
                    return None;
                }
                let ask = results.songs.is_empty();
                this.results = results;
                this.server_songs.clear();
                this.server_failed = false;
                this.asking_server = ask;
                this.show_songs(cx);
                let term = term.clone();
                ask.then(|| app(cx).library.clone().update(cx, |library, cx| library.request(cx, move |client, session| client.search_songs(session, &term))))
            });
            let Ok(Some(request)) = asked else { return };
            let found = request.await;
            let _ = this.update(cx, |this, cx| {
                this.asking_server = false;
                this.server_failed = found.is_err();
                this.server_songs = found.unwrap_or_default();
                this.show_songs(cx);
            });
        }));
    }

    fn show_songs(&mut self, cx: &mut Context<Self>) {
        let shown = self.all_songs().iter().take(SONGS_SHOWN).cloned().collect();
        // A result plays with all the others behind it, not just the few shown.
        let all = self.all_songs().clone();
        self.songs.update(cx, |table, cx| {
            table.set_play(move |songs, row, _, cx| {
                remember(cx);
                let start = all.iter().position(|song| song.id == songs[row].id).unwrap_or(0);
                play(all.clone(), Some(start), false, cx);
            });
            table.set_songs(shown, cx);
        });
        cx.notify();
    }

    fn best(&self, window: &Window, cx: &mut Context<Self>) -> Option<AnyElement> {
        let p = palette(cx);
        let library = app(cx).library.read(cx);
        let (name, detail, song, circle) = match self.results.best.clone()? {
            SearchMatch::Song(song) => (song.name.clone(), format!("歌曲 · {}", song.artist_line()), Some(song), false),
            SearchMatch::Album(album) => (album.title.clone(), format!("专辑 · {}", album.artist), album.songs.first().cloned(), false),
            SearchMatch::Artist(artist) => (artist.name.clone(), format!("艺人 · {} 首歌曲", artist.songs.len()), artist.songs.first().cloned(), true),
        };
        let url = song.and_then(|song| library.image_url(&song, cover_pixels(72., window.scale_factor())));
        let best = self.results.best.clone()?;
        let songs = self.all_songs().clone();
        let art = cover(url, 72.).radius(6.);
        Some(
            div()
                .id("best")
                .flex()
                .items_center()
                .gap(px(16.))
                .mx(px(24.))
                .p(px(12.))
                .max_w(px(560.))
                .rounded(px(8.))
                .border_1()
                .border_color(p.card_stroke)
                .bg(p.card)
                .pressable_as(name.clone(), p.card_hover, p.pressed, cx)
                .child(if circle { art.circle() } else { art })
                .child(
                    div()
                        .flex()
                        .flex_col()
                        .min_w_0()
                        .child(div().truncate().text_size(px(18.)).line_height(px(26.)).font_weight(FontWeight::SEMIBOLD).child(name))
                        .child(div().truncate().text_color(p.text_secondary).child(detail)),
                )
                .on_click(move |_, _, cx| {
                    remember(cx);
                    match &best {
                        SearchMatch::Song(song) => {
                            let start = songs.iter().position(|other| other.id == song.id).unwrap_or(0);
                            play(songs.clone(), Some(start), false, cx);
                        }
                        SearchMatch::Album(album) => navigate(Route::Album(album.id.clone()), cx),
                        SearchMatch::Artist(artist) => navigate(Route::Artist(artist.name.clone()), cx),
                    }
                })
                .into_any_element(),
        )
    }
}

/// A result was used, so the search was worth remembering.
fn remember(cx: &mut App) {
    crate::ui::root::remember_search(cx);
}

impl Render for SearchPage {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let p = palette(cx);
        let typed = self.typed(cx);
        if typed.is_empty() {
            return div().id("search").size_full().child(empty_state(icons::SEARCH, "输入关键字搜索资料库", cx));
        }
        if self.term.is_empty() {
            return div().id("search").size_full();
        }
        let songs = self.all_songs().clone();
        let page = div()
            .id("search")
            .flex()
            .flex_col()
            .size_full()
            .overflow_y_scroll()
            .track_scroll(&self.scroll)
            .vertical_scrollbar(&self.scroll)
            .child(header(format!("“{}”的搜索结果", self.term), None, div(), cx));
        if songs.is_empty() && self.results.albums.is_empty() && self.results.artists.is_empty() {
            return page.child(if self.asking_server {
                loading("资料库里没有，正在问服务器…", cx)
            } else if self.server_failed {
                empty_state(icons::WARNING, "搜索服务器失败，请稍后重试", cx)
            } else {
                empty_state(icons::SEARCH, format!("没有找到「{}」", self.term), cx)
            });
        }
        let input = self.input.clone();
        let suggestions = self.results.suggestions.clone();
        let section = |name: &'static str| subtitle(name).px(px(24.)).pt(px(20.)).pb(px(8.));
        let (columns, width) = card_columns(content_width(window, cx) - 32. - 12.);
        let pixels = cover_pixels(width - 16., window.scale_factor());
        let shown = songs.len().min(SONGS_SHOWN);
        let term = self.term.clone();
        let cards = |cards: Vec<Card>, id: &'static str| {
            let rows: Vec<AnyElement> = cards
                .into_iter()
                .enumerate()
                .map(|(at, card)| card.render(SharedString::from(format!("{id}-{at}")), width, cx))
                .collect();
            div().flex().flex_wrap().px(px(16.)).gap(px(CARD_GAP)).children(rows)
        };
        let artists = cards(self.results.artists.iter().take(columns).map(|artist| Card::artist(artist, pixels, cx)).collect(), "artist");
        let albums = cards(self.results.albums.iter().take(columns * 2).map(|album| Card::album(album, pixels, cx)).collect(), "album");
        page.when(!suggestions.is_empty(), |page| {
            page.child(div().flex().flex_wrap().gap(px(8.)).px(px(24.)).children(suggestions.into_iter().enumerate().map(|(at, suggestion)| {
                let (input, text) = (input.clone(), suggestion.clone());
                div()
                    .id(at)
                    .flex()
                    .items_center()
                    .h(px(30.))
                    .px(px(12.))
                    .max_w(px(245.))
                    .rounded_full()
                    .border_1()
                    .border_color(p.control_stroke)
                    .bg(p.control)
                    .pressable_as(suggestion.clone(), p.control_hover, p.pressed, cx)
                    .child(div().truncate().child(suggestion))
                    .on_click(move |_, window, cx| input.update(cx, |input, cx| input.set_value(text.clone(), window, cx)))
            })))
        })
        .when_some(self.best(window, cx), |page, best| page.child(section("最佳匹配")).child(best))
        .when(!songs.is_empty(), |page| {
            page.child(
                div().flex().items_center().pr(px(24.)).child(section("歌曲").flex_1()).when(songs.len() > SONGS_SHOWN, |line| {
                    line.child(
                        div()
                            .id("all-songs")
                            .mt(px(12.))
                            .px(px(10.))
                            .h(px(32.))
                            .flex()
                            .items_center()
                            .rounded(px(4.))
                            .text_color(p.accent_text)
                            .pressable("查看全部歌曲", cx)
                            .child(format!("查看全部 {} 首", songs.len()))
                            .on_click(move |_, _, cx| {
                                remember(cx);
                                navigate(Route::SearchSongs(term.clone()), cx);
                            }),
                    )
                }),
            )
            // Its header, the rows, and the space around them.
            .child(div().flex_none().h(px(32. + 4. + 16. + ROW_HEIGHT * shown as f32)).child(self.songs.clone()))
        })
        .when(!self.results.artists.is_empty(), |page| page.child(section("艺人")).child(artists))
        .when(!self.results.albums.is_empty(), |page| page.child(section("专辑")).child(albums))
        .child(div().flex_none().h(px(24.)))
    }
}
