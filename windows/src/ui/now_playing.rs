//! The player page, over the whole window: the cover on its own colours, with the lyrics or the
//! queue beside it.

use super::icons::{self, icon};
use super::menus::DraggedSongs;
use super::motion;
use super::root::{PLAYER_BAR_HEIGHT, Route, TITLE_BAR_HEIGHT, navigate};
use super::theme::on_cover;
use super::widgets::{Pressable, artist_links, cover, cover_pixels, icon_button, spinner, tag};
use super::{dialogs, song_table};
use crate::lyrics::lrc;
use crate::player::queue::Entry;
use crate::state::app;
use gpui_kit::component::scroll::Scrollbar;
use gpui_kit::prelude::*;
use gpui_kit::*;
use std::rc::Rc;
use std::sync::Arc;
use std::time::{Duration, Instant};

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Panel {
    Lyrics,
    Queue,
}

/// A queue row on its way to another place.
#[derive(Clone)]
struct DraggedEntry(Entry);

const QUEUE_ROW: f32 = 56.;
/// The lyrics follow the song again this long after the wheel was last turned.
const HANDS_OFF: Duration = Duration::from_secs(3);
/// One song's colours turn into the next one's in this time.
const BLEND: Duration = Duration::from_millis(700);

/// The cover's colours behind everything, changing softly from song to song.
struct Backdrop {
    image: Option<Arc<RenderImage>>,
    before: Option<Arc<RenderImage>>,
    since: Instant,
}

impl Backdrop {
    fn show(&mut self, image: Option<Arc<RenderImage>>) {
        if self.image.as_ref().map(|image| image.id) != image.as_ref().map(|image| image.id) {
            self.before = std::mem::replace(&mut self.image, image);
            self.since = Instant::now();
        }
    }
}

pub struct NowPlaying {
    panel: Panel,
    panel_since: Option<Instant>,
    /// The song showing, and since when if it isn't the first.
    song: Option<(String, Option<Instant>)>,
    backdrop: Backdrop,
    lyrics: Entity<LyricsView>,
    queue_scroll: UniformListScrollHandle,
    _subscriptions: Vec<Subscription>,
}

impl NowPlaying {
    pub fn new(panel: Panel, _: &mut Window, cx: &mut Context<Self>) -> Self {
        let state = app(cx).clone();
        let mut playing = state.player.read(cx).queue.current;
        let subscriptions = vec![
            cx.observe(&state.player, move |this, player, cx| {
                let now = player.read(cx).queue.current;
                if std::mem::replace(&mut playing, now) != now {
                    this.reveal_current(cx);
                }
                cx.notify();
            }),
            cx.observe(&state.netease, |_, _, cx| cx.notify()),
        ];
        let backdrop = Backdrop { image: None, before: None, since: Instant::now() };
        let page = Self { panel, panel_since: None, song: None, backdrop, lyrics: cx.new(LyricsView::new), queue_scroll: UniformListScrollHandle::new(), _subscriptions: subscriptions };
        page.reveal_current(cx);
        page
    }

    pub fn panel(&self) -> Panel {
        self.panel
    }

    pub fn show(&mut self, panel: Panel, cx: &mut Context<Self>) {
        if self.panel != panel {
            (self.panel, self.panel_since) = (panel, Some(Instant::now()));
        }
        cx.notify();
    }

    fn reveal_current(&self, cx: &App) {
        let current = app(cx).player.read(cx).queue.current.unwrap_or(0);
        self.queue_scroll.scroll_to_item(current.saturating_sub(1), ScrollStrategy::Top);
    }

    fn tabs(&self, cx: &mut Context<Self>) -> impl IntoElement {
        let queue = &app(cx).player.read(cx).queue;
        let count = queue.entries.len();
        let has_upcoming = queue.current.is_some_and(|at| at + 1 < count);
        let tab = |panel: Panel, label: String, cx: &mut Context<Self>| {
            let selected = self.panel == panel;
            div()
                .id(SharedString::from(label.clone()))
                .px(px(14.))
                .h(px(32.))
                .flex()
                .items_center()
                .rounded(px(4.))
                .text_color(on_cover(if selected { 1. } else { 0.65 }))
                .font_weight(if selected { FontWeight::SEMIBOLD } else { FontWeight::NORMAL })
                .pressable_on_cover(label.clone(), cx)
                .when(selected, |tab| tab.bg(white().opacity(0.14)))
                .child(label)
                .on_click(cx.listener(move |this, _, _, cx| this.show(panel, cx)))
        };
        let lyrics = tab(Panel::Lyrics, "歌词".into(), cx);
        let queued = tab(Panel::Queue, format!("播放队列 · {count}"), cx);
        let end = || div().flex().flex_1().flex_basis(px(0.)).justify_end();
        div().flex().flex_none().items_center().gap(px(8.)).h(px(40.)).child(end()).child(lyrics).child(queued).child(end().when(
            self.panel == Panel::Queue && has_upcoming,
            |end| {
                end.child(
                    div()
                        .id("clear")
                        .px(px(12.))
                        .h(px(32.))
                        .flex()
                        .items_center()
                        .rounded(px(4.))
                        .text_color(on_cover(0.8))
                        .pressable_on_cover("清空待播", cx)
                        .child("清空待播")
                        .on_click(|_, window, cx| {
                            dialogs::confirm("清空待播？", "当前曲目会继续播放，后面的待播曲目将从队列移除。", "清空", window, cx, |_, cx| {
                                app(cx).player.clone().update(cx, |player, cx| player.clear_upcoming(cx))
                            })
                        }),
                )
            },
        ))
    }

    fn queue_row(&self, at: usize, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement + use<> {
        let state = app(cx).clone();
        let player = state.player.read(cx);
        let entry = player.queue.entries[at].clone();
        let current = player.queue.current;
        let (is_current, upcoming) = (current == Some(at), current.is_none_or(|current| at > current));
        let playing = player.is_playing();
        let (key, song) = (entry.key, entry.song.clone());
        let url = state.library.read(cx).image_url(&song, cover_pixels(40., window.scale_factor()));
        let group = SharedString::from(format!("entry-{key}"));
        div().id(ElementId::Integer(key)).h(px(QUEUE_ROW)).w_full().px(px(2.)).child(
            div()
                .id("line")
                .group(group.clone())
                .flex()
                .items_center()
                .gap(px(12.))
                .h(px(QUEUE_ROW - 4.))
                .px(px(10.))
                .rounded(px(6.))
                .cursor_pointer()
                .when(is_current, |row| row.bg(white().opacity(0.14)))
                .when(!is_current && !upcoming, |row| row.opacity(0.55))
                .hover(|style| style.bg(white().opacity(0.1)))
                .child(
                    div().relative().flex_none().size(px(40.)).child(cover(url, 40.)).when(is_current, |frame| {
                        frame.child(div().absolute().inset_0().flex().items_center().justify_center().rounded(px(4.)).bg(black().opacity(0.5)).child(song_table::bars(playing, white())))
                    }),
                )
                .child(
                    div()
                        .flex()
                        .flex_col()
                        .flex_1()
                        .min_w_0()
                        .child(div().truncate().text_color(white()).when(is_current, |name| name.font_weight(FontWeight::SEMIBOLD)).child(song.name.clone()))
                        .child(div().truncate().text_size(px(12.)).text_color(on_cover(0.65)).child(song.artist_line())),
                )
                .child(div().text_size(px(12.)).text_color(on_cover(0.6)).child(crate::data::models::clock_text(song.duration_ms())))
                .when(!is_current, |row| {
                    row.child(
                        div().invisible().group_hover(group, |style| style.visible()).child(
                            icon_button("remove", icons::CLOSE, "移出队列")
                                .sized(28., 12.)
                                .on_cover(true)
                                .on_click(move |_, _, cx| app(cx).player.clone().update(cx, |player, cx| player.remove_entry(key, cx))),
                        ),
                    )
                })
                .when(upcoming && !is_current, |row| row.child(icon(icons::GRIPPER, 14.).text_color(on_cover(0.45))))
                .on_click(move |event, _, cx| {
                    if event.standard_click() {
                        app(cx).player.clone().update(cx, |player, cx| {
                            if is_current { player.toggle(cx) } else { player.play_entry(key, cx) }
                        })
                    }
                })
                .when(upcoming && !is_current, |row| {
                    row.on_drag(DraggedEntry(entry), |dragged, _, _, cx| {
                        let song = dragged.0.song.clone();
                        cx.new(|_| DraggedSongs(Rc::new(vec![song])))
                    })
                    // The line shows on the side the row will land.
                    .drag_over::<DraggedEntry>(move |style, dragged, _, cx| {
                        let from = app(cx).player.read(cx).queue.place_of(dragged.0.key);
                        if from.is_some_and(|from| from < at) { style.border_b_2().border_color(white()) } else { style.border_t_2().border_color(white()) }
                    })
                    .on_drop(move |dragged: &DraggedEntry, _, cx| {
                        app(cx).player.clone().update(cx, |player, cx| {
                            let after = player.queue.place_of(dragged.0.key).is_some_and(|from| from < at);
                            player.move_entry(dragged.0.key, if after { at + 1 } else { at }, cx)
                        })
                    })
                }),
        )
    }

    fn queue(&self, cx: &mut Context<Self>) -> impl IntoElement {
        let count = app(cx).player.read(cx).queue.entries.len();
        div()
            .relative()
            .flex_1()
            .min_h_0()
            .child(
                uniform_list(
                    "queue",
                    count,
                    cx.processor(|this: &mut Self, range: std::ops::Range<usize>, window, cx| {
                        range.map(|at| this.queue_row(at, window, cx).into_any_element()).collect::<Vec<_>>()
                    }),
                )
                .size_full()
                .track_scroll(&self.queue_scroll),
            )
            .child(div().absolute().inset_0().child(Scrollbar::vertical(&self.queue_scroll)))
    }
}

impl Render for NowPlaying {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let state = app(cx).clone();
        let Some(song) = state.player.read(cx).current().cloned() else { return div().into_any_element() };
        let viewport = window.viewport_size();
        let (width, height) = (f32::from(viewport.width), f32::from(viewport.height));
        let room = height - TITLE_BAR_HEIGHT - PLAYER_BAR_HEIGHT;
        let wide = width >= 820.;
        let size = if wide { (room - 150.).min(width * 0.36).clamp(160., 520.) } else { (room * 0.3).clamp(96., 240.) };
        // Less the tabs, and the cover above them in a narrow window.
        let lines = room - 52. - if wide { 16. } else { size + 12. };
        self.lyrics.update(cx, |lyrics, _| lyrics.height = lines.max(0.));
        let library = state.library.read(cx);
        let url = library.image_url(&song, cover_pixels(size, window.scale_factor()));
        // The same file as the cover, so its colours come in with it.
        let view = cx.entity_id();
        let colours = url.clone().and_then(|url| state.artwork.clone().update(cx, |artwork, cx| artwork.get(&url, 0, view, cx)));
        // While the next one loads the last one stays.
        if colours.is_some() || url.is_none() {
            self.backdrop.show(colours);
        }
        let blended = motion::arriving(self.backdrop.since, BLEND, window, cx);
        let after = self.backdrop.image.clone().map(|image| (image, blended));
        // Under the new colours, or fading by itself when there are none.
        let below = if after.is_some() { 1. } else { 1. - blended };
        let before = self.backdrop.before.clone().filter(|_| blended < 1.).map(|image| (image, below));
        if self.song.as_ref().is_none_or(|(id, _)| *id != song.id) {
            let since = self.song.is_some().then(Instant::now);
            self.song = Some((song.id.clone(), since));
        }
        let turned = self.song.as_ref().and_then(|(_, since)| *since).map_or(1., |since| motion::arriving(since, motion::PAGE, window, cx));
        let switched = self.panel_since.map_or(1., |since| motion::arriving(since, motion::PAGE, window, cx));
        let library = state.library.read(cx);
        let trial = state.netease.read(cx).is_trial(&song.id);
        let album = song.album_group_id();
        let has_album = song.netease.is_none() && library.album(&album).is_some();
        let link = |id: &'static str, text: String, route: Option<Route>| {
            div().id(id).min_w_0().truncate().child(text).when_some(route, |link, route| {
                link.cursor_pointer().hover(|style| style.underline()).on_click(move |_, _, cx| {
                    navigate(route.clone(), cx);
                })
            })
        };
        let about = div()
            .flex()
            .flex_col()
            .min_w_0()
            .gap(px(4.))
            .when(wide, |about| about.w(px(size)).pt(px(20.)))
            .child(
                div()
                    .flex()
                    .items_center()
                    .gap(px(8.))
                    .child(div().min_w_0().line_clamp(2).text_size(px(24.)).line_height(px(32.)).font_weight(FontWeight::SEMIBOLD).text_color(white()).child(song.name.clone()))
                    .when(trial, |line| line.child(tag("试听", white()))),
            )
            .child(artist_links("artist", &song, cx).text_size(px(16.)).line_height(px(22.)).text_color(on_cover(0.8)))
            .when_some(song.album.clone().filter(|album| !album.trim().is_empty()), |about, name| {
                about.child(link("album", name, has_album.then_some(Route::Album(album))).text_color(on_cover(0.6)))
            })
            .child(div().flex().flex_wrap().gap(px(6.)).pt(px(6.)).children(song.info_tags().into_iter().map(|text| tag(text, on_cover(0.75)))));
        let art = div().flex_none().rounded(px(8.)).shadow_xl().child(cover(url, size).radius(8.));
        let panel = div().relative().flex().flex_col().flex_1().min_h_0().left(px(32. * (1. - switched))).opacity(switched).child(match self.panel {
            Panel::Lyrics => self.lyrics.clone().into_any_element(),
            Panel::Queue => self.queue(cx).into_any_element(),
        });
        let side = div().flex().flex_col().flex_1().min_w_0().h_full().gap(px(12.)).child(self.tabs(cx)).child(panel);
        // The next song's cover and names come up where the last ones were.
        let come_up = |part: Div| part.relative().top(px(16. * (1. - turned))).opacity(turned);
        let (art, about) = (come_up(art), come_up(about));
        div()
            .id("player-page")
            .absolute()
            .inset_0()
            .size_full()
            .overflow_hidden()
            .bg(rgb(0x1C1C1E))
            .text_color(white())
            // A little larger than the window: stretched this far, the picture's last pixels fade out.
            .children([before, after].into_iter().flatten().map(|(image, shown)| {
                img(image).opacity(shown).absolute().left(relative(-0.05)).top(relative(-0.05)).w(relative(1.1)).h(relative(1.1)).object_fit(ObjectFit::Fill)
            }))
            .child(div().absolute().inset_0().size_full().bg(linear_gradient(180., linear_color_stop(black().opacity(0.05), 0.), linear_color_stop(black().opacity(0.45), 1.))))
            .child(
                div()
                    .size_full()
                    .pt(px(TITLE_BAR_HEIGHT))
                    .pb(px(PLAYER_BAR_HEIGHT))
                    .px(px(if wide { 48. } else { 24. }))
                    .flex()
                    .gap(px(if wide { 56. } else { 12. }))
                    .map(|page| {
                        if wide {
                            page.child(div().flex().flex_col().flex_none().h_full().justify_center().child(art).child(about)).child(side.py(px(8.)))
                        } else {
                            page.flex_col().child(div().flex().flex_none().items_center().gap(px(16.)).child(art).child(about.flex_1()))
.child(side.min_h_0())
                        }
                    }),
            )
            .into_any_element()
    }
}

/// Synced lyrics: the line being sung is bright and kept in the middle, unless the list was just
/// scrolled by hand. Clicking a line goes there. Untimed lyrics are shown as they are.
struct LyricsView {
    /// The room it has.
    height: f32,
    scroll: ScrollHandle,
    song_id: Option<String>,
    current: Option<usize>,
    /// The line before it, which fades as the current one lights up.
    last: Option<usize>,
    turned: Instant,
    /// Where a glide to the current line began, and when.
    glide: Option<(Pixels, Instant)>,
    scrolled_at: Option<Instant>,
    _subscriptions: [Subscription; 3],
}

impl LyricsView {
    fn new(cx: &mut Context<Self>) -> Self {
        let state = app(cx).clone();
        let clock = state.player.read(cx).clock.clone();
        let subscriptions = [
            cx.observe(&state.lyrics, |_, _, cx| cx.notify()),
            cx.observe(&state.player, |this, _, cx| this.load(cx)),
            cx.observe(&clock, |this, clock, cx| {
                // A little ahead, so a line lights up as it starts rather than after the next tick.
                let position = clock.read(cx).position_ms + 250;
                let current = lrc::current_index(&app(cx).lyrics.read(cx).lines, position);
                if current != this.current {
                    this.last = std::mem::replace(&mut this.current, current);
                    this.turned = Instant::now();
                    if this.scrolled_at.is_none_or(|at| at.elapsed() > HANDS_OFF) {
                        this.glide = Some((this.scroll.offset().y, Instant::now()));
                    }
                    cx.notify();
                }
            }),
        ];
        let mut view =
            Self { height: 0., scroll: ScrollHandle::new(), song_id: None, current: None, last: None, turned: Instant::now(), glide: None, scrolled_at: None, _subscriptions: subscriptions };
        view.load(cx);
        view
    }

    fn load(&mut self, cx: &mut Context<Self>) {
        let state = app(cx).clone();
        let Some(song) = state.player.read(cx).current().cloned() else { return };
        if self.song_id.as_ref() != Some(&song.id) {
            self.song_id = Some(song.id.clone());
            (self.current, self.last) = (None, None);
            self.glide = None;
            self.scrolled_at = None;
            self.scroll.set_offset(point(px(0.), px(0.)));
        }
        state.lyrics.update(cx, |lyrics, cx| lyrics.load_if_needed(&song, cx));
    }

    /// One step of the glide that brings the current line to the middle.
    fn follow(&mut self, window: &mut Window) {
        let (Some((from, began)), Some(current)) = (self.glide, self.current) else { return };
        let Some(line) = self.scroll.bounds_for_item(current) else {
            return window.request_animation_frame();
        };
        let (offset, frame) = (self.scroll.offset(), self.scroll.bounds());
        // Where the line is laid out, before scrolling.
        let place = line.center().y - frame.origin.y;
        let target = (frame.size.height * 0.42 - place).clamp(-self.scroll.max_offset().y, px(0.));
        let progress = (began.elapsed().as_secs_f32() / 0.45).min(1.);
        let eased = 1. - (1. - progress).powi(3);
        self.scroll.set_offset(point(offset.x, from + (target - from) * eased));
        if progress < 1. { window.request_animation_frame() } else { self.glide = None }
    }
}

impl Render for LyricsView {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        self.follow(window);
        let lyrics = app(cx).lyrics.read(cx);
        let center = || div().flex().flex_1().size_full().items_center().justify_center().text_size(px(16.)).text_color(on_cover(0.55));
        if lyrics.loading {
            return center().child(spinner(28., white())).into_any_element();
        }
        if lyrics.lines.is_empty() {
            return center().child(if lyrics.failed { "歌词加载失败" } else { "暂无歌词" }).into_any_element();
        }
        let (lines, timed) = (lyrics.lines.clone(), lyrics.is_timed());
        let (current, last) = (self.current, self.last);
        let lit = motion::arriving(self.turned, motion::PAGE, window, cx);
        // More than the list's own height would stretch it.
        let half = px(self.height * 0.42);
        div()
            .relative()
            .flex_1()
            .min_h_0()
            .child(
                div()
                    .id("lyrics")
                    // Taken out of the layout, or the lines would stretch it to their own height.
                    .absolute()
                    .inset_0()
                    .flex()
                    .flex_col()
                    // Room for the first and last lines to reach the middle. Padding, not margins
                    // on them: those don't count as something to scroll.
                    .when(timed, |list| list.py(half))
                    .overflow_y_scroll()
                    .track_scroll(&self.scroll)
                    .on_scroll(cx.listener(|this, _, _, _| {
                        this.scrolled_at = Some(Instant::now());
                        this.glide = None;
                    }))
                    .children(lines.iter().enumerate().map(|(at, line)| {
                        let bright = if current == Some(at) { lit } else if last == Some(at) { 1. - lit } else { 0. };
                        let time = line.time_ms;
                        div()
                            .id(at)
                            .flex_none()
                            .px(px(12.))
                            .py(px(9.))
                            .rounded(px(6.))
                            .text_center()
                            .text_size(px(if timed { 24. } else { 18. }))
                            .line_height(px(if timed { 34. } else { 28. }))
                            .font_weight(if timed { FontWeight::SEMIBOLD } else { FontWeight::NORMAL })
                            .text_color(on_cover(if timed { 0.42 + 0.58 * bright } else { 0.85 }))
                            .child(line.text.clone())
                            .when_some(time, |line, time| {
                                line.cursor_pointer().hover(|style| style.bg(white().opacity(0.07))).on_click(cx.listener(move |this, _, _, cx| {
                                    this.scrolled_at = None;
                                    app(cx).player.clone().update(cx, |player, cx| {
                                        player.seek(time, cx);
                                        player.play(cx);
                                    });
                                }))
                            })
                    })),
            )
            .into_any_element()
    }
}

