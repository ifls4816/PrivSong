//! Home: shelves of what was played, today's picks, what's new, playlists and audiobooks. A shelf
//! shows as many cards as fit and turns pages, so the wheel only ever scrolls the page.

use super::grids::{CARD_GAP, Card, card_columns};
use super::header;
use crate::data::models::{Song, music_albums, MusicAlbum};
use crate::state::app;
use crate::ui::icons;
use crate::ui::motion;
use crate::ui::root::{Route, content_width, navigate};
use crate::ui::theme::palette;
use crate::ui::widgets::{Pressable, cover_pixels, empty_state, icon_button, subtitle};
use gpui_kit::component::scroll::ScrollableElement;
use gpui_kit::prelude::*;
use gpui_kit::*;
use std::collections::HashMap;
use std::rc::Rc;
use std::sync::Arc;
use std::time::Instant;

/// What a shelf's link does.
type Action = Rc<dyn Fn(&mut App)>;

pub struct Home {
    scroll: ScrollHandle,
    /// The page each shelf is turned to, when it was, and which way: 1 on, -1 back.
    pages: HashMap<&'static str, (usize, Instant, f32)>,
    recent: Rc<Vec<Song>>,
    daily: Rc<Vec<Song>>,
    added: Vec<Arc<MusicAlbum>>,
    _subscription: Subscription,
}

impl Home {
    pub fn new(cx: &mut Context<Self>) -> Self {
        let library = app(cx).library.clone();
        let mut home = Self {
            scroll: ScrollHandle::new(),
            pages: HashMap::new(),
            recent: Rc::default(),
            daily: Rc::default(),
            added: Vec::new(),
            _subscription: cx.observe(&library, |this, _, cx| this.gather(cx)),
        };
        home.gather(cx);
        home
    }

    /// Worked out when the library changes, not each time the page is drawn.
    fn gather(&mut self, cx: &mut Context<Self>) {
        let library = app(cx).library.read(cx);
        self.recent = Rc::new(library.recently_played());
        self.daily = Rc::new(library.snapshot().random_songs.clone());
        // Newest first, unlike the library's own order by title.
        let mut added = Vec::new();
        for song in &library.snapshot().recently_added {
            let id = song.album_group_id();
            if !added.contains(&id) {
                added.push(id);
            }
        }
        let known: HashMap<String, Arc<MusicAlbum>> =
            music_albums(&library.snapshot().recently_added).into_iter().map(|album| (album.id.clone(), album)).collect();
        self.added = added.into_iter().take(24).filter_map(|id| library.album(&id).or_else(|| known.get(&id).cloned())).collect();
        cx.notify();
    }

    #[allow(clippy::too_many_arguments)]
    fn shelf(
        &self,
        name: &'static str,
        (label, action): (&'static str, Action),
        count: usize,
        columns: usize,
        width: f32,
        card: impl Fn(usize) -> Card,
        window: &Window,
        cx: &mut Context<Self>,
    ) -> AnyElement {
        if count == 0 {
            return div().into_any_element();
        }
        let p = palette(cx);
        let last = (count - 1) / columns;
        let turned = self.pages.get(name).copied();
        let page = turned.map_or(0, |(page, ..)| page).min(last);
        // The next cards come in from the side they were on.
        let (arrived, way) = turned.map_or((1., 0.), |(_, since, way)| (motion::arriving(since, motion::PAGE, window, cx), way));
        let home = cx.weak_entity();
        let turn = |to: usize| {
            let home = home.clone();
            move |_: &ClickEvent, _: &mut Window, cx: &mut App| {
                let _ = home.update(cx, |this, cx| {
                    this.pages.insert(name, (to, Instant::now(), if to > page { 1. } else { -1. }));
                    cx.notify();
                });
            }
        };
        let first = page * columns;
        div()
            .flex()
            .flex_col()
            .pt(px(12.))
            .child(
                div()
                    .flex()
                    .items_center()
                    .gap(px(4.))
                    .pl(px(24.))
                    .pr(px(20.))
                    .pb(px(4.))
                    .child(subtitle(name).flex_1())
                    .child(
                            div()
                                .id(SharedString::from(format!("{name}-{label}")))
                                .px(px(10.))
                                .h(px(32.))
                                .flex()
                                .items_center()
                                .rounded(px(4.))
                                .text_color(p.accent_text)
                                .pressable(format!("{name}：{label}"), cx)
                                .child(label)
                                .on_click(move |_, _, cx| action(cx)),
                    )
                    .when(last > 0, |line| {
                        line.child(
                            icon_button(SharedString::from(format!("{name}-back")), icons::CHEVRON_LEFT, "上一页")
                                .sized(32., 12.)
                                .disabled(page == 0)
                                .on_click(turn(page.saturating_sub(1))),
                        )
                        .child(
                            icon_button(SharedString::from(format!("{name}-on")), icons::CHEVRON_RIGHT, "下一页")
                                .sized(32., 12.)
                                .disabled(page == last)
                                .on_click(turn(page + 1)),
                        )
                    }),
            )
            .child(
                div().relative().left(px(56. * way * (1. - arrived))).opacity(arrived).flex().px(px(16.)).gap(px(CARD_GAP)).children(
                    (first..(first + columns).min(count)).map(|at| card(at).render(SharedString::from(format!("{name}-{at}")), width, cx)),
                ),
            )
            .into_any_element()
    }

    fn skeleton(&self, columns: usize, width: f32, cx: &App) -> impl IntoElement {
        let p = palette(cx);
        let block = move |width: f32, height: f32, radius: f32| div().w(px(width)).h(px(height)).rounded(px(radius)).bg(p.hover);
        div()
            .flex()
            .flex_col()
            .gap(px(24.))
            .pt(px(16.))
            .children((0..3).map(|_| {
                div().flex().flex_col().gap(px(12.)).px(px(24.)).child(block(96., 20., 4.)).child(div().flex().gap(px(CARD_GAP + 16.)).children((0..columns).map(|_| {
                    let size = width - 16.;
                    div().flex().flex_col().gap(px(8.)).child(block(size, size, 6.)).child(block(size * 0.7, 12., 4.)).child(block(size * 0.45, 10., 4.))
                })))
            }))
            .with_animation("loading", Animation::new(std::time::Duration::from_millis(1600)).repeat().with_max_fps(30.), |skeleton, progress| {
                skeleton.opacity(0.65 + 0.35 * (progress * std::f32::consts::TAU).cos())
            })
    }
}

fn greeting() -> &'static str {
    use chrono::Timelike;
    match chrono::Local::now().hour() {
        5..=10 => "早上好",
        11..=12 => "中午好",
        13..=17 => "下午好",
        _ => "晚上好",
    }
}

impl Render for Home {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let library = app(cx).library.clone();
        let (empty, refreshing, error) = {
            let library = library.read(cx);
            (library.is_empty(), library.refreshing, library.error.clone())
        };
        let (columns, width) = card_columns(content_width(window, cx) - 32. - 12.);
        let pixels = cover_pixels(width - 16., window.scale_factor());
        let refresh = icon_button("refresh", icons::REFRESH, "刷新资料库 (F5)").disabled(refreshing).on_click(|_, _, cx| {
            app(cx).library.clone().update(cx, |library, cx| library.refresh(cx))
        });
        let detail = (refreshing && !empty).then(|| "正在刷新…".to_string());
        let page = div()
            .id("home")
            .flex()
            .flex_col()
            .size_full()
            .overflow_y_scroll()
            .track_scroll(&self.scroll)
            .vertical_scrollbar(&self.scroll)
            .child(header(greeting(), detail, refresh, cx))
            .when_some(error, |page, error| page.child(div().px(px(24.)).pb(px(8.)).text_color(palette(cx).danger).child(format!("刷新失败：{error}"))));
        if empty {
            return if refreshing {
                page.child(self.skeleton(columns, width, cx))
            } else {
                page.child(empty_state(icons::SONG, "资料库里还没有歌曲", cx))
            };
        }
        let (recent, daily, added) = (self.recent.clone(), self.daily.clone(), self.added.clone());
        let playlists = library.read(cx).playlists();
        let books = library.read(cx).audiobooks().clone();
        let to = |route: Route| -> Rc<dyn Fn(&mut App)> { Rc::new(move |cx| navigate(route.clone(), cx)) };
        // Collected first: building a shelf borrows the page's context.
        let shelves = [
            {
                let cards: Vec<Card> = (0..recent.len().min(columns * 4)).map(|at| Card::song(&recent, at, pixels, cx)).collect();
                self.shelf("最近播放", ("查看全部", to(Route::RecentlyPlayed)), cards.len(), columns, width, |at| cards[at].clone(), window, cx)
            },
            {
                let cards: Vec<Card> = (0..daily.len()).map(|at| Card::song(&daily, at, pixels, cx)).collect();
                self.shelf("每日推荐", ("查看全部", to(Route::Daily)), cards.len(), columns, width, |at| cards[at].clone(), window, cx)
            },
            {
                let cards: Vec<Card> = added.iter().map(|album| Card::album(album, pixels, cx)).collect();
                self.shelf("最近添加", ("查看全部", to(Route::RecentlyAdded)), cards.len(), columns, width, |at| cards[at].clone(), window, cx)
            },
            {
                let cards: Vec<Card> = playlists.iter().map(|playlist| Card::playlist(playlist, pixels, cx)).collect();
                self.shelf("我的歌单", ("管理", to(Route::Playlists)), cards.len(), columns, width, |at| cards[at].clone(), window, cx)
            },
            {
                let cards: Vec<Card> = books.iter().map(|book| Card::audiobook(book, pixels, cx)).collect();
                self.shelf("有声书", ("查看全部", to(Route::Audiobooks)), cards.len(), columns, width, |at| cards[at].clone(), window, cx)
            },
        ];
        page.children(shelves).child(div().flex_none().h(px(24.)))
    }
}
