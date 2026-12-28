//! The song list: columns that sort, rows that select, drag, and play on a double click, as in
//! any Windows list. Only the rows in view are built, so ten thousand songs scroll like ten.

use super::icons::{self, icon};
use super::menus::{self, DraggedSongs, is_liked, set_liked, song_menu};
use super::theme::palette;
use super::widgets::{cover, icon_button, tag};
use crate::data::models::{Song, clock_text, sort_by_title};
use crate::state::app;
use gpui_kit::component::scroll::Scrollbar;
use gpui_kit::component::menu::ContextMenuExt;
use gpui_kit::prelude::*;
use gpui_kit::*;
use std::collections::{BTreeSet, HashSet};
use std::rc::Rc;

pub const ROW_HEIGHT: f32 = 48.;

actions!(songs, [PlaySelected, SelectAll, SelectUp, SelectDown, ExtendUp, ExtendDown, PageUp, PageDown, SelectFirst, SelectLast, ClearSelection, RemoveSelected]);

pub fn bind_keys(cx: &mut App) {
    let context = Some("SongTable");
    cx.bind_keys([
        KeyBinding::new("enter", PlaySelected, context),
        KeyBinding::new("ctrl-a", SelectAll, context),
        KeyBinding::new("up", SelectUp, context),
        KeyBinding::new("down", SelectDown, context),
        KeyBinding::new("shift-up", ExtendUp, context),
        KeyBinding::new("shift-down", ExtendDown, context),
        KeyBinding::new("pageup", PageUp, context),
        KeyBinding::new("pagedown", PageDown, context),
        KeyBinding::new("home", SelectFirst, context),
        KeyBinding::new("end", SelectLast, context),
        KeyBinding::new("escape", ClearSelection, context),
        KeyBinding::new("delete", RemoveSelected, context),
    ]);
}

#[derive(Clone, Copy, Debug, PartialEq)]
enum SortBy {
    Title,
    Artist,
    Album,
    Duration,
}

type Play = Rc<dyn Fn(Vec<Song>, usize, &mut Window, &mut App)>;
type Edit = Rc<dyn Fn(Vec<Song>, &mut Window, &mut App)>;
type Note = Rc<dyn Fn(usize) -> Option<String>>;

/// A row being dragged within an editable list.
#[derive(Clone)]
struct DraggedRow(usize, DraggedSongs);

pub struct SongTable {
    songs: Rc<Vec<Song>>,
    /// The rows shown, as places in `songs`.
    order: Vec<usize>,
    sort: Option<(SortBy, bool)>,
    /// Selected rows, and where a range started and last reached.
    selected: BTreeSet<usize>,
    anchor: usize,
    cursor: usize,
    /// Rows greyed out: there is nothing to play for them.
    unavailable: HashSet<String>,
    from_library: HashSet<String>,
    /// The album's own numbers in place of covers.
    numbered: bool,
    play: Option<Play>,
    /// Set while a playlist is edited: rows then leave, move if they can, and don't sort.
    edit: Option<Edit>,
    /// While that is being saved nothing moves: it would be lost.
    locked: bool,
    /// Whether the playlist being edited keeps its songs in an order of one's own.
    ordered: bool,
    /// A line for a row in place of its artist, such as where a chapter was left.
    note: Option<Note>,
    scroll: UniformListScrollHandle,
    focus: FocusHandle,
    width: f32,
    _subscriptions: Vec<Subscription>,
}

impl Focusable for SongTable {
    fn focus_handle(&self, _: &App) -> FocusHandle {
        self.focus.clone()
    }
}

impl SongTable {
    pub fn new(songs: Vec<Song>, cx: &mut Context<Self>) -> Self {
        let state = app(cx).clone();
        let mut playing = None;
        let follow_player = cx.observe(&state.player, move |_, player, cx| {
            // Only what the rows show: which song is on, and whether it's playing.
            let player = player.read(cx);
            let now = (player.current().map(|song| song.id.clone()), player.is_playing());
            if playing.as_ref() != Some(&now) {
                playing = Some(now);
                cx.notify();
            }
        });
        let mut table = Self {
            songs: Rc::default(),
            order: Vec::new(),
            sort: None,
            selected: BTreeSet::new(),
            anchor: 0,
            cursor: 0,
            unavailable: HashSet::new(),
            from_library: HashSet::new(),
            numbered: false,
            play: None,
            edit: None,
            locked: false,
            ordered: false,
            note: None,
            scroll: UniformListScrollHandle::new(),
            focus: cx.focus_handle(),
            width: 0.,
            // The hearts are read from both as the rows are drawn.
            _subscriptions: vec![
                follow_player,
                cx.observe(&state.netease, |_, _, cx| cx.notify()),
                cx.observe(&state.library, |_, _, cx| cx.notify()),
            ],
        };
        table.set_songs(songs, cx);
        table
    }

    pub fn numbered(mut self) -> Self {
        self.numbered = true;
        self
    }

    /// Does something else than play the list from the row.
    pub fn set_play(&mut self, play: impl Fn(Vec<Song>, usize, &mut Window, &mut App) + 'static) {
        self.play = Some(Rc::new(play));
    }

    pub fn set_note(&mut self, note: impl Fn(usize) -> Option<String> + 'static) {
        self.note = Some(Rc::new(note));
    }

    pub fn set_marks(&mut self, unavailable: HashSet<String>, from_library: HashSet<String>) {
        self.unavailable = unavailable;
        self.from_library = from_library;
    }

    pub fn set_edit(&mut self, edit: Option<Edit>, ordered: bool, cx: &mut Context<Self>) {
        (self.edit, self.ordered) = (edit, ordered);
        self.locked = false;
        self.sort = None;
        self.resort();
        self.selected.clear();
        cx.notify();
    }

    pub fn set_locked(&mut self, locked: bool, cx: &mut Context<Self>) {
        self.locked = locked;
        cx.notify();
    }

    pub fn songs(&self) -> &Rc<Vec<Song>> {
        &self.songs
    }

    /// Shows other songs. The same songs in new versions (a favorite flipped) keep the selection.
    pub fn set_songs(&mut self, songs: Vec<Song>, cx: &mut Context<Self>) {
        let same = songs.len() == self.songs.len() && songs.iter().zip(self.songs.iter()).all(|(a, b)| a.id == b.id);
        self.songs = Rc::new(songs);
        if !same {
            self.selected.clear();
            self.cursor = self.cursor.min(self.songs.len().saturating_sub(1));
            self.resort();
        }
        cx.notify();
    }

    fn resort(&mut self) {
        let mut order: Vec<usize> = (0..self.songs.len()).collect();
        if let Some((by, descending)) = self.sort {
            let songs = &self.songs;
            match by {
                SortBy::Duration => order.sort_by_key(|at| songs[*at].duration_ms()),
                SortBy::Title => sort_by_title(&mut order, |_| (), |at| songs[*at].sort_title().to_string()),
                SortBy::Artist => sort_by_title(&mut order, |_| (), |at| songs[*at].artist_line()),
                SortBy::Album => sort_by_title(&mut order, |_| (), |at| {
                    let song = &songs[*at];
                    format!("{}\u{1}{:04}{:04}", song.album_title(), song.parent_index_number.unwrap_or(0), song.index_number.unwrap_or(0))
                }),
            }
            if descending {
                order.reverse();
            }
        }
        self.order = order;
    }

    /// Ascending, descending, then back to the list's own order.
    fn sort_by(&mut self, by: SortBy, cx: &mut Context<Self>) {
        self.sort = match self.sort {
            Some((current, false)) if current == by => Some((by, true)),
            Some((current, true)) if current == by => None,
            _ => Some((by, false)),
        };
        self.selected.clear();
        self.resort();
        self.scroll.scroll_to_item(0, ScrollStrategy::Top);
        cx.notify();
    }

    fn song_at(&self, row: usize) -> &Song {
        &self.songs[self.order[row]]
    }

    fn selection(&self) -> Vec<Song> {
        self.selected.iter().filter(|row| **row < self.order.len()).map(|row| self.song_at(*row).clone()).collect()
    }

    fn is_available(&self, song: &Song) -> bool {
        !song.is_missing && !self.unavailable.contains(&song.id)
    }

    /// Plays the list as it's shown, from `row`.
    fn play_row(&self, row: usize, window: &mut Window, cx: &mut App) {
        let song = self.song_at(row).clone();
        if !self.is_available(&song) {
            return;
        }
        let rows = self.order.iter().map(|at| &self.songs[*at]);
        let start = rows.clone().take(row).filter(|song| self.is_available(song)).count();
        let songs: Vec<Song> = rows.filter(|song| self.is_available(song)).cloned().collect();
        match &self.play {
            Some(play) => play(songs, start, window, cx),
            None => menus::play(songs, Some(start), false, cx),
        }
    }

    // ---- Selecting ----

    fn select(&mut self, row: usize, modifiers: Modifiers, cx: &mut Context<Self>) {
        if modifiers.shift {
            if !modifiers.control {
                self.selected.clear();
            }
            self.selected.extend(self.anchor.min(row)..=self.anchor.max(row));
        } else if modifiers.control {
            if !self.selected.remove(&row) {
                self.selected.insert(row);
            }
            self.anchor = row;
        } else {
            self.selected = BTreeSet::from([row]);
            self.anchor = row;
        }
        self.cursor = row;
        cx.notify();
    }

    fn move_cursor(&mut self, by: isize, extend: bool, cx: &mut Context<Self>) {
        if self.order.is_empty() {
            return;
        }
        let last = self.order.len() as isize - 1;
        let row = if self.selected.is_empty() && by.abs() == 1 { self.cursor as isize } else { self.cursor as isize + by };
        let row = row.clamp(0, last) as usize;
        self.select(row, Modifiers { shift: extend, ..Default::default() }, cx);
        self.scroll.scroll_to_item(row, ScrollStrategy::Nearest);
    }

    fn page(&self) -> isize {
        let height = f32::from(self.scroll.0.borrow().base_handle.bounds().size.height);
        ((height / ROW_HEIGHT) as isize - 1).max(1)
    }

    // ---- Editing a playlist ----

    fn edited(&mut self, songs: Vec<Song>, window: &mut Window, cx: &mut Context<Self>) {
        if let Some(edit) = self.edit.clone().filter(|_| !self.locked) {
            self.songs = Rc::new(songs.clone());
            self.resort();
            self.selected.clear();
            edit(songs, window, cx);
            cx.notify();
        }
    }

    fn remove_rows(&mut self, rows: &BTreeSet<usize>, window: &mut Window, cx: &mut Context<Self>) {
        if self.edit.is_some() && !rows.is_empty() {
            let kept = self.songs.iter().enumerate().filter(|(row, _)| !rows.contains(row)).map(|(_, song)| song.clone()).collect();
            self.edited(kept, window, cx);
        }
    }

    fn move_row(&mut self, from: usize, to: usize, window: &mut Window, cx: &mut Context<Self>) {
        if from != to && from < self.songs.len() && to < self.songs.len() {
            let mut songs = self.songs.to_vec();
            let song = songs.remove(from);
            songs.insert(to, song);
            self.edited(songs, window, cx);
        }
    }

    // ---- Drawing ----

    /// What fits: narrow windows put the artist under the title and drop columns from the right.
    fn columns(&self) -> Columns {
        // An album's own list needn't name it on every row.
        let album = self.width >= 880. && !self.numbered;
        Columns { artist: self.width >= 640., album, quality: self.width >= 540., heart: self.width >= 420. }
    }

    fn header(&self, cx: &mut Context<Self>) -> impl IntoElement {
        let p = palette(cx);
        let columns = self.columns();
        let sorts = self.edit.is_none();
        let heading = |by: SortBy, label: &'static str| {
            let direction = self.sort.filter(|(current, _)| *current == by).map(|(_, descending)| descending);
            div()
                .id(label)
                .flex()
                .items_center()
                .gap(px(6.))
                .h_full()
                .when(sorts, |heading| {
                    heading.cursor_pointer().hover(move |style| style.text_color(p.text)).on_click(cx.listener(move |this, _, _, cx| this.sort_by(by, cx)))
                })
                .child(label)
                .when_some(direction, |heading, descending| {
                    heading.child(icon(if descending { icons::CHEVRON_DOWN } else { icons::CHEVRON_UP }, 10.))
                })
        };
        div()
            .flex()
            .flex_none()
            .items_center()
            .h(px(32.))
            .pl(px(16.))
            .pr(px(24.))
            .gap(px(12.))
            .border_b_1()
            .border_color(p.divider)
            .text_size(px(12.))
            .text_color(p.text_secondary)
            .child(div().w(px(if self.numbered { 28. } else { 36. })).flex_none().when(self.numbered, |number| number.text_center().child("#")))
            .child(div().flex_basis(px(0.)).flex_grow(5.).min_w_0().h_full().child(heading(SortBy::Title, "标题")))
            .when(columns.artist, |row| row.child(div().flex_basis(px(0.)).flex_grow(3.).min_w_0().h_full().child(heading(SortBy::Artist, "艺人"))))
            .when(columns.album, |row| row.child(div().flex_basis(px(0.)).flex_grow(3.).min_w_0().h_full().child(heading(SortBy::Album, "专辑"))))
            .when(columns.quality, |row| row.child(div().w(px(QUALITY_WIDTH)).flex_none().child("音质")))
            .when(columns.heart, |row| row.child(div().w(px(32.)).flex_none()))
            .child(div().w(px(56.)).flex_none().h_full().flex().justify_end().child(heading(SortBy::Duration, "时长")))
            .child(div().w(px(32.)).flex_none())
    }

    fn row(&self, row: usize, columns: &Columns, focused: bool, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement + use<> {
        let p = palette(cx);
        let song = self.song_at(row).clone();
        let player = app(cx).player.read(cx);
        let current = player.current().is_some_and(|playing| playing.id == song.id);
        let playing = current && player.is_playing();
        let liked = is_liked(&song, cx);
        let available = self.is_available(&song);
        let selected = self.selected.contains(&row);
        let editing = self.edit.is_some() && !self.locked;
        let moves = editing && self.ordered;
        let note = self.note.as_ref().and_then(|note| note(self.order[row]));
        let url = app(cx).library.read(cx).image_url(&song, super::widgets::cover_pixels(36., window.scale_factor()));
        let group = SharedString::from(format!("song-{row}"));
        let name_color = if current { p.accent_text } else { p.text };
        let dragged: Vec<Song> = if selected { self.selection() } else { vec![song.clone()] };
        let dragged = DraggedSongs(Rc::new(dragged));

        // The number or cover, with a play button in its place under the pointer.
        let lead = {
            let size = if self.numbered { 28. } else { 36. };
            let button = div()
                .id("play")
                .absolute()
                .inset_0()
                .flex()
                .items_center()
                .justify_center()
                .rounded(px(4.))
                .cursor_pointer()
                .text_color(if self.numbered { p.text } else { white() })
                .when(!self.numbered, |button| button.bg(black().opacity(0.5)))
                .invisible()
                .when(available, |button| button.group_hover(group.clone(), |style| style.visible()))
                .child(icon(if playing { icons::PAUSE } else { icons::PLAY }, 14.))
                .on_click(cx.listener(move |this, _, window, cx| {
                    cx.stop_propagation();
                    if current { app(cx).player.clone().update(cx, |player, cx| player.toggle(cx)) } else { this.play_row(row, window, cx) }
                }));
            let mark = div().absolute().inset_0().flex().items_center().justify_center().rounded(px(4.)).child(bars(playing, if self.numbered { p.accent_text } else { white() }));
            div()
                .relative()
                .flex()
                .flex_none()
                .size(px(size))
                .items_center()
                .justify_center()
                .map(|lead| {
                    if self.numbered {
                        let number = song.index_number.unwrap_or(row as i64 + 1);
                        lead.when(!current, |lead| lead.child(div().text_color(p.text_secondary).group_hover(group.clone(), |style| style.invisible()).child(number.to_string())))
                    } else {
                        lead.child(cover(url, size))
                    }
                })
                .when(current, |lead| {
                    lead.child(mark.when(!self.numbered, |mark| mark.bg(black().opacity(0.5))).group_hover(group.clone(), |style| style.invisible()))
                })
                .child(button)
        };

        let under_title = note.clone().or_else(|| (!columns.artist).then(|| if columns.quality { song.artist_line() } else { song.subtitle() }));
        let (badge, source) = (self.from_library.contains(&song.id), app(cx).library.read(cx).source());
        let trial = app(cx).netease.read(cx).is_trial(&song.id);
        let title = div()
            .flex_basis(px(0.))
            .flex_grow(5.)
            .min_w_0()
            .flex()
            .flex_col()
            .justify_center()
            .child(
                div()
                    .flex()
                    .items_center()
                    .gap(px(6.))
                    .min_w_0()
                    .child(div().min_w_0().truncate().text_color(name_color).when(current, |name| name.font_weight(FontWeight::SEMIBOLD)).child(song.name.clone()))
                    .when(badge, |line| line.child(tag(source.tag(), p.accent_text)))
                    .when(trial, |line| line.child(tag("试听", p.accent_text))),
            )
            .when_some(under_title, |title, text| title.child(div().truncate().text_size(px(12.)).line_height(px(16.)).text_color(p.text_secondary).child(text)));
        let cell = |text: String| div().flex_basis(px(0.)).flex_grow(3.).min_w_0().truncate().text_color(p.text_secondary).child(text);
        let (heart, removing) = (song.clone(), row);

        div()
            .id(row)
            .group(group.clone())
            .flex()
            .items_center()
            .h(px(ROW_HEIGHT))
            .w_full()
            .px(px(4.))
            .child(
                div()
                    .relative()
                    .flex()
                    .items_center()
                    .size_full()
                    .my(px(1.))
                    .pl(px(12.))
                    .pr(px(20.))
                    .gap(px(12.))
                    .rounded(px(4.))
                    .when(row % 2 == 1 && !selected, |line| line.bg(p.pressed))
                    .when(selected, |line| line.bg(p.control_hover))
                    .hover(move |style| style.bg(p.hover))
                    .when(selected, |line| line.child(div().absolute().left_0().top(px(15.)).w(px(3.)).h(px(16.)).rounded(px(2.)).bg(p.accent)))
                    .when(focused && self.cursor == row, |line| line.border_1().border_color(p.text_tertiary))
                    .when(!available, |line| line.opacity(0.42))
                    .child(lead)
                    .child(title)
                    .when(columns.artist, |line| line.child(cell(song.artist_line())))
                    .when(columns.album, |line| line.child(cell(song.album.clone().unwrap_or_default())))
                    .when(columns.quality, |line| {
                        line.child(div().w(px(QUALITY_WIDTH)).flex_none().truncate().text_size(px(12.)).text_color(p.text_tertiary).child(song.info_tags().join(" · ")))
                    })
                    .when(columns.heart, |line| {
                        line.child(
                            div().when(!liked, |heart| heart.invisible().group_hover(group.clone(), |style| style.visible())).child(
                                icon_button("heart", if liked { icons::HEART_FILLED } else { icons::HEART }, if liked { "取消喜欢" } else { "喜欢" })
                                    .sized(32., 14.)
                                    .color(if liked { p.accent } else { p.text_secondary })
                                    .on_click(move |_, _, cx| set_liked(std::slice::from_ref(&heart), !liked, cx)),
                            ),
                        )
                    })
                    .child(div().w(px(56.)).flex_none().text_right().text_size(px(12.)).text_color(p.text_secondary).child(clock_text(song.duration_ms())))
                    .child(if editing {
                        icon_button("remove", icons::CLOSE, "移出歌单")
                            .sized(32., 12.)
                            .on_click(cx.listener(move |this, _, window, cx| this.remove_rows(&BTreeSet::from([removing]), window, cx)))
                            .into_any_element()
                    } else {
                        div().w(px(32.)).flex_none().into_any_element()
                    }),
            )
            .on_mouse_down(MouseButton::Left, cx.listener(|this, _, window, cx| this.focus.focus(window, cx)))
            .on_mouse_down(MouseButton::Right, cx.listener(move |this, _, window, cx| {
                this.focus.focus(window, cx);
                if !this.selected.contains(&row) {
                    this.select(row, Modifiers::default(), cx);
                }
            }))
            .on_click(cx.listener(move |this, event: &ClickEvent, window, cx| {
                if !event.standard_click() {
                    return;
                }
                if event.click_count() == 2 && !event.modifiers().modified() { this.play_row(row, window, cx) } else { this.select(row, event.modifiers(), cx) }
            }))
            .map(|line| {
                if moves {
                    line.on_drag(DraggedRow(row, dragged), |dragged, _, _, cx| cx.new(|_| dragged.1.clone()))
                        .drag_over::<DraggedRow>(move |style, dragged, _, _| {
                            if dragged.0 < row { style.border_b_2().border_color(p.accent) } else { style.border_t_2().border_color(p.accent) }
                        })
                        .on_drop(cx.listener(move |this, dragged: &DraggedRow, window, cx| this.move_row(dragged.0, row, window, cx)))
                } else {
                    line.on_drag(dragged, |dragged, _, _, cx| cx.new(|_| dragged.clone()))
                }
            })
    }
}

const QUALITY_WIDTH: f32 = 112.;

struct Columns {
    artist: bool,
    album: bool,
    quality: bool,
    heart: bool,
}

/// Three bars that dance while the song plays and rest while it's paused.
pub fn bars(playing: bool, color: Hsla) -> AnyElement {
    let bar = move |height: f32| div().w(px(3.)).h(px(height)).rounded(px(1.)).bg(color);
    let frame = || div().flex().items_end().justify_center().gap(px(2.)).size(px(14.));
    if !playing {
        return frame().children([6., 10., 4.].map(bar)).into_any_element();
    }
    frame()
        .with_animation("bars", Animation::new(std::time::Duration::from_millis(1200)).repeat().with_max_fps(20.), move |frame, progress| {
            let turn = progress * std::f32::consts::TAU;
            frame.children([(1., 0.), (2., 1.7), (1., 3.1)].map(|(speed, shift)| bar(8. + 5. * (turn * speed + shift).sin())))
        })
        .into_any_element()
}

impl Render for SongTable {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        self.width = super::root::content_width(window, cx);
        let count = self.order.len();
        let focused = self.focus.is_focused(window) && window.last_input_was_keyboard();
        let table = cx.entity().downgrade();
        div()
            .key_context("SongTable")
            .track_focus(&self.focus)
            .on_action(cx.listener(|this, _: &PlaySelected, window, cx| {
                if this.cursor < this.order.len() {
                    this.play_row(this.cursor, window, cx);
                }
            }))
            .on_action(cx.listener(|this, _: &SelectAll, _, cx| {
                this.selected = (0..this.order.len()).collect();
                cx.notify();
            }))
            .on_action(cx.listener(|this, _: &ClearSelection, _, cx| {
                // With nothing selected, Escape is for whoever is behind the list.
                if this.selected.is_empty() {
                    cx.propagate();
                }
                this.selected.clear();
                cx.notify();
            }))
            .on_action(cx.listener(|this, _: &SelectUp, _, cx| this.move_cursor(-1, false, cx)))
            .on_action(cx.listener(|this, _: &SelectDown, _, cx| this.move_cursor(1, false, cx)))
            .on_action(cx.listener(|this, _: &ExtendUp, _, cx| this.move_cursor(-1, true, cx)))
            .on_action(cx.listener(|this, _: &ExtendDown, _, cx| this.move_cursor(1, true, cx)))
            .on_action(cx.listener(|this, _: &PageUp, _, cx| this.move_cursor(-this.page(), false, cx)))
            .on_action(cx.listener(|this, _: &PageDown, _, cx| this.move_cursor(this.page(), false, cx)))
            .on_action(cx.listener(|this, _: &SelectFirst, _, cx| this.move_cursor(isize::MIN / 2, false, cx)))
            .on_action(cx.listener(|this, _: &SelectLast, _, cx| this.move_cursor(isize::MAX / 2, false, cx)))
            .on_action(cx.listener(|this, _: &RemoveSelected, window, cx| {
                let rows = this.selected.clone();
                this.remove_rows(&rows, window, cx);
            }))
            .flex()
            .flex_col()
            .flex_1()
            .size_full()
            .min_h_0()
            .child(self.header(cx))
            .child(
                div()
                    .id("rows")
                    .relative()
                    .flex_1()
                    .min_h_0()
                    .child(
                        uniform_list(
                            "songs",
                            count,
                            cx.processor(move |this: &mut Self, range: std::ops::Range<usize>, window, cx| {
                                let columns = this.columns();
                                range.map(|row| this.row(row, &columns, focused, window, cx).into_any_element()).collect::<Vec<_>>()
                            }),
                        )
                        .size_full()
                        .pt(px(4.))
                        .pb(px(16.))
                        .track_scroll(&self.scroll),
                    )
                    .child(div().absolute().inset_0().child(Scrollbar::vertical(&self.scroll)))
                    .context_menu(move |menu, window, cx| {
                        let Some(table) = table.upgrade() else { return menu };
                        let songs: Vec<Song> = table.read(cx).selection();
                        let (songs, row) = {
                            let this = table.read(cx);
                            (songs.into_iter().filter(|song| this.is_available(song)).collect::<Vec<_>>(), this.cursor)
                        };
                        // One song plays along with the rest of its list, as a double click does.
                        let play_here: Option<super::dialogs::Answer> = (songs.len() == 1).then(|| {
                            let table = table.clone();
                            Rc::new(move |window: &mut Window, cx: &mut App| table.clone().update(cx, |this, cx| this.play_row(row, window, cx))) as _
                        });
                        song_menu(menu, songs, play_here, window, cx)
                    }),
            )
    }
}
