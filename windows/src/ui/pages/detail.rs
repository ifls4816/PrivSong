//! One album, artist, playlist or audiobook: what it is on top, its songs below.

use crate::data::audiobook::ListeningState;
use crate::data::models::{Audiobook, Song, clock_text};
use crate::state::{app, toast};
use crate::ui::icons;
use crate::ui::menus::{is_liked, play, playlist_menu, queue, set_liked};
use crate::ui::root::{Route, navigate};
use crate::ui::song_table::SongTable;
use crate::ui::theme::palette;
use crate::ui::widgets::{caption, cover, cover_pixels, empty_state, icon_button, loading, text_button, title};
use gpui_kit::component::button::{Button, ButtonVariants};
use gpui_kit::component::menu::DropdownMenu;
use gpui_kit::prelude::*;
use gpui_kit::*;
use std::collections::HashMap;
use std::rc::Rc;
use std::sync::Arc;

#[derive(Clone, PartialEq)]
pub enum Subject {
    Album(String),
    Artist(String),
    Audiobook(String),
    Playlist(String),
}

/// A playlist being edited: the songs it had when editing began.
struct Editing {
    original: Vec<String>,
    changed: bool,
    saving: bool,
}

pub struct Detail {
    subject: Subject,
    table: Entity<SongTable>,
    /// A playlist's songs, from the server; None until they're here.
    entries: Option<Vec<Song>>,
    error: Option<String>,
    editing: Option<Editing>,
    /// What the server says now about where each chapter was left.
    refreshed: Rc<HashMap<String, Song>>,
    listening: Option<Rc<ListeningState>>,
    song_count: Option<usize>,
    task: Option<Task<()>>,
    _subscriptions: Vec<Subscription>,
}

fn book(id: &str, cx: &App) -> Option<Arc<Audiobook>> {
    app(cx).library.read(cx).audiobooks().iter().find(|book| book.id == id).cloned()
}

fn listening_state(book: &Audiobook, refreshed: &HashMap<String, Song>, cx: &App) -> ListeningState {
    let player = app(cx).player.read(cx);
    let playing = player.current().filter(|_| player.is_playing()).map(|song| song.id.as_str());
    ListeningState::new(book, &app(cx).library.read(cx).audiobook_progress.entries, refreshed, playing)
}

/// Plays a chapter from where it was left. The one already playing just plays on.
fn play_chapter(book: &Audiobook, state: &ListeningState, index: usize, restart: bool, cx: &mut App) {
    let player = app(cx).player.clone();
    let playing = player.read(cx).is_playing() && player.read(cx).current().is_some_and(|song| song.id == book.episodes[index].id);
    if playing && !restart {
        return;
    }
    let position = if restart { 0 } else { state.resume_position(book, index) };
    let episodes = book.episodes.clone();
    player.update(cx, |player, cx| player.play_songs(episodes, Some(index), false, position, cx));
}

pub fn resume_book(id: &str, cx: &mut App) {
    if let Some(book) = book(id, cx) {
        let state = listening_state(&book, &HashMap::new(), cx);
        play_chapter(&book, &state, state.resume_index, state.finished, cx);
    }
}

impl Detail {
    pub fn new(subject: Subject, cx: &mut Context<Self>) -> Self {
        let table = cx.new(|cx| {
            let table = SongTable::new(Vec::new(), cx);
            match subject {
                Subject::Album(_) | Subject::Audiobook(_) => table.numbered(),
                _ => table,
            }
        });
        let state = app(cx).clone();
        let mut subscriptions = vec![cx.observe(&state.library, |this, _, cx| this.update_songs(cx))];
        if let Subject::Audiobook(id) = &subject {
            let (id, page) = (id.clone(), cx.weak_entity());
            table.update(cx, |table, _| {
                table.set_play(move |songs, row, _, cx| {
                    let (Some(book), Some(page)) = (book(&id, cx), page.upgrade()) else { return };
                    // The list may be sorted; the book plays in its own order.
                    let Some(index) = book.episodes.iter().position(|episode| episode.id == songs[row].id) else { return };
                    let state = listening_state(&book, &page.read(cx).refreshed.clone(), cx);
                    play_chapter(&book, &state, index, false, cx);
                })
            });
            subscriptions.push(cx.observe(&state.player, |this, _, cx| this.update_songs(cx)));
        }
        let mut page = Self {
            subject,
            table,
            entries: None,
            error: None,
            editing: None,
            refreshed: Rc::default(),
            listening: None,
            song_count: None,
            task: None,
            _subscriptions: subscriptions,
        };
        page.update_songs(cx);
        page.fetch(cx);
        page
    }

    /// Asks the server for what the library doesn't keep.
    fn fetch(&mut self, cx: &mut Context<Self>) {
        let library = app(cx).library.clone();
        match self.subject.clone() {
            Subject::Playlist(id) => {
                self.song_count = library.read(cx).playlist(&id).and_then(|playlist| playlist.song_count);
                let request = library.update(cx, |library, cx| library.playlist_entries(id, cx));
                self.task = Some(cx.spawn(async move |this, cx| {
                    let entries = request.await;
                    let _ = this.update(cx, |this, cx| {
                        match entries {
                            Ok(entries) => {
                                this.entries = Some(entries);
                                this.error = None;
                            }
                            Err(error) => this.error = Some(error),
                        }
                        this.update_songs(cx);
                    });
                }));
            }
            Subject::Audiobook(id) => {
                let Some(book) = book(&id, cx) else { return };
                let ids: Vec<String> = book.episodes.iter().map(|episode| episode.id.clone()).collect();
                let request = library.update(cx, |library, cx| library.request(cx, move |client, session| client.audiobook_episodes(session, &ids)));
                self.task = Some(cx.spawn(async move |this, cx| {
                    // The library and the checkpoints saved here also work offline.
                    let Ok(episodes) = request.await else { return };
                    let _ = this.update(cx, |this, cx| {
                        this.refreshed = Rc::new(episodes.into_iter().map(|song| (song.id.clone(), song)).collect());
                        this.update_songs(cx);
                    });
                }));
            }
            _ => {}
        }
    }

    fn update_songs(&mut self, cx: &mut Context<Self>) {
        cx.notify();
        if self.editing.is_some() {
            return;
        }
        let library = app(cx).library.read(cx);
        let songs: Vec<Song> = match &self.subject {
            Subject::Album(id) => library.album(id).map(|album| album.songs.clone()).unwrap_or_default(),
            Subject::Artist(name) => library.artists().iter().find(|artist| artist.name == *name).map(|artist| artist.songs.clone()).unwrap_or_default(),
            Subject::Audiobook(id) => book(id, cx).map(|book| book.episodes.clone()).unwrap_or_default(),
            Subject::Playlist(id) => {
                let count = library.playlist(id).and_then(|playlist| playlist.song_count);
                // Songs were added or taken out from somewhere else in the app.
                if self.entries.is_some() && count.is_some() && self.song_count.is_some() && count != self.song_count {
                    return self.fetch(cx);
                }
                // The library's versions are the newer ones: they know the hearts.
                let latest = |song: &Song| library.song(&song.id).unwrap_or_else(|| song.clone());
                self.entries.iter().flatten().filter(|song| song.is_audio()).map(latest).collect()
            }
        };
        if let Subject::Audiobook(id) = &self.subject
            && let Some(book) = book(id, cx)
        {
            let state = Rc::new(listening_state(&book, &self.refreshed, cx));
            if self.listening.as_ref() != Some(&state) {
                self.listening = Some(state.clone());
                let author = book.author.clone();
                self.table.update(cx, |table, cx| {
                    table.set_note(move |at| Some(state.label(at).unwrap_or_else(|| author.clone())));
                    cx.notify();
                });
            }
        }
        if **self.table.read(cx).songs() != songs {
            self.table.update(cx, |table, cx| table.set_songs(songs, cx));
        }
    }

    // ---- Editing a playlist ----

    fn start_editing(&mut self, cx: &mut Context<Self>) {
        let Some(entries) = &self.entries else { return };
        if entries.iter().any(|song| !song.is_audio()) {
            return toast(cx, "此歌单含有非音频条目，无法在这里编辑曲目");
        }
        self.editing = Some(Editing { original: entries.iter().map(|song| song.id.clone()).collect(), changed: false, saving: false });
        let page = cx.weak_entity();
        let ordered = app(cx).library.read(cx).capabilities().playlist_order;
        self.table.update(cx, |table, cx| {
            table.set_edit(
                Some(Rc::new(move |songs, _, cx| {
                    let _ = page.update(cx, |this, cx| {
                        if let Some(editing) = &mut this.editing {
                            editing.changed = !songs.iter().map(|song| &song.id).eq(&editing.original);
                        }
                        cx.notify();
                    });
                })),
                ordered,
                cx,
            )
        });
        cx.notify();
    }

    fn stop_editing(&mut self, cx: &mut Context<Self>) {
        self.editing = None;
        self.table.update(cx, |table, cx| table.set_edit(None, false, cx));
        self.update_songs(cx);
    }

    fn save(&mut self, cx: &mut Context<Self>) {
        let (Subject::Playlist(id), Some(editing)) = (self.subject.clone(), &mut self.editing) else { return };
        editing.saving = true;
        let songs = self.table.read(cx).songs().clone();
        let (original, ids) = (editing.original.clone(), songs.iter().map(|song| song.id.clone()).collect());
        self.song_count = None;
        self.table.update(cx, |table, cx| table.set_locked(true, cx));
        let saving = app(cx).library.clone().update(cx, |library, cx| library.replace_playlist_songs(id, original, ids, cx));
        cx.spawn(async move |this, cx| {
            let result = saving.await;
            let _ = this.update(cx, |this, cx| match result {
                Ok(()) => {
                    this.entries = Some(songs.to_vec());
                    this.stop_editing(cx);
                    this.fetch(cx);
                    toast(cx, "歌单已保存");
                }
                Err(error) => {
                    if let Some(editing) = &mut this.editing {
                        editing.saving = false;
                    }
                    this.table.update(cx, |table, cx| table.set_locked(false, cx));
                    toast(cx, error);
                    cx.notify();
                }
            });
        })
        .detach();
        cx.notify();
    }

    // ---- Drawing ----

    fn actions(&self, cx: &mut Context<Self>) -> Vec<AnyElement> {
        let songs = self.table.read(cx).songs().clone();
        if let Some(editing) = &self.editing {
            return vec![
                text_button("save", if editing.saving { "保存中…" } else { "保存" })
                    .glyph(icons::CHECK)
                    .accent()
                    .disabled(editing.saving || !editing.changed)
                    .on_click(cx.listener(|this, _, _, cx| this.save(cx)))
                    .into_any_element(),
                text_button("cancel", "取消").disabled(editing.saving).on_click(cx.listener(|this, _, _, cx| this.stop_editing(cx))).into_any_element(),
                caption(
                    if app(cx).library.read(cx).capabilities().playlist_order {
                        "拖动歌曲调整顺序，按 Delete 或点 × 移除。从任意列表把歌曲拖到左侧歌单即可添加。"
                    } else {
                        "按 Delete 或点 × 移除歌曲。从任意列表把歌曲拖到左侧歌单即可添加。"
                    },
                    cx,
                )
                .into_any_element(),
            ];
        }
        let mut actions: Vec<AnyElement> = Vec::new();
        if let (Subject::Audiobook(id), Some(state)) = (&self.subject, self.listening.clone()) {
            let id = id.clone();
            actions.push(
                text_button("resume", state.action_label())
                    .glyph(icons::PLAY)
                    .accent()
                    .on_click(move |_, _, cx| {
                        if let Some(book) = book(&id, cx) {
                            play_chapter(&book, &state, state.resume_index, state.finished, cx);
                        }
                    })
                    .into_any_element(),
            );
            return actions;
        }
        if !songs.is_empty() {
            let (all, shuffled, more) = (songs.clone(), songs.clone(), songs.clone());
            actions.push(text_button("play", "播放").glyph(icons::PLAY).accent().on_click(move |_, _, cx| play(all.to_vec(), Some(0), false, cx)).into_any_element());
            actions.push(text_button("shuffle", "随机播放").glyph(icons::SHUFFLE).on_click(move |_, _, cx| play(shuffled.to_vec(), None, true, cx)).into_any_element());
            if matches!(self.subject, Subject::Album(_)) {
                let liked = songs.iter().all(|song| is_liked(song, cx));
                let songs = songs.clone();
                actions.push(
                    icon_button("like", if liked { icons::HEART_FILLED } else { icons::HEART }, if liked { "取消喜欢整张专辑" } else { "喜欢整张专辑" })
                        .when(liked, |button| button.color(palette(cx).accent))
                        .on_click(move |_, _, cx| set_liked(&songs, !liked, cx))
                        .into_any_element(),
                );
            }
            actions.push(text_button("queue", "加入队列").glyph(icons::ADD).on_click(move |_, _, cx| queue(more.to_vec(), false, cx)).into_any_element());
        }
        if let Subject::Playlist(id) = &self.subject
            && let Some(playlist) = app(cx).library.read(cx).playlist(id).cloned()
        {
            if self.entries.as_ref().is_some_and(|entries| !entries.is_empty()) {
                actions.push(text_button("edit", "编辑曲目").glyph(icons::EDIT).on_click(cx.listener(|this, _, _, cx| this.start_editing(cx))).into_any_element());
            }
            actions.push(
                Button::new("more")
                    .ghost()
                    .size(px(32.))
                    .child(icons::icon(icons::MORE, 16.))
                    .dropdown_menu(move |menu, _, _| playlist_menu(menu, playlist.clone()))
                    .into_any_element(),
            );
        }
        actions
    }
}

impl Render for Detail {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let songs = self.table.read(cx).songs().clone();
        let library = app(cx).library.clone();
        let short = window.viewport_size().height < px(680.);
        let size = if short { 112. } else { 176. };
        let pixels = cover_pixels(size, window.scale_factor());
        let total = clock_text(songs.iter().map(|song| song.duration_ms()).sum());
        let first_cover = songs.first().and_then(|song| library.read(cx).image_url(song, pixels));
        let p = palette(cx);
        let (mut circle, mut glyph, mut artist) = (false, icons::ALBUM, None);
        let (kind, name, detail, url) = match &self.subject {
            Subject::Album(id) => {
                let Some(album) = library.read(cx).album(id) else { return div().size_full().child(empty_state(icons::ALBUM, "找不到这张专辑", cx)) };
                artist = Some(album.artist.clone());
                let parts = [album.year_text(), format!("{} 首", album.songs.len()), total];
                ("专辑", album.title.clone(), parts.into_iter().filter(|part| !part.is_empty()).collect::<Vec<_>>().join(" · "), first_cover)
            }
            Subject::Artist(name) => {
                (circle, glyph) = (true, icons::ARTIST);
                if songs.is_empty() {
                    return div().size_full().child(empty_state(icons::ARTIST, "找不到这位艺人", cx));
                }
                ("艺人", name.clone(), format!("{} 首歌曲 · {total}", songs.len()), first_cover)
            }
            Subject::Audiobook(id) => {
                glyph = icons::BOOK;
                let Some(book) = book(id, cx) else { return div().size_full().child(empty_state(icons::BOOK, "找不到这本有声书", cx)) };
                let count = book.episodes.len();
                let detail = match self.listening.as_deref() {
                    Some(state) if state.finished => format!("已听完 · {count} 集"),
                    Some(ListeningState { listened_index: Some(at), .. }) => format!("听到第 {}/{count} 集", at + 1),
                    _ => format!("{count} 集"),
                };
                ("有声书", book.title.clone(), format!("{} · {detail}", book.author), first_cover)
            }
            Subject::Playlist(id) => {
                glyph = icons::PLAYLIST;
                let Some(playlist) = library.read(cx).playlist(id).cloned() else { return div().size_full().child(empty_state(icons::PLAYLIST, "找不到这个歌单", cx)) };
                let detail = match &self.error {
                    Some(error) => format!("载入失败：{error}"),
                    None if self.entries.is_none() => format!("{} 首", playlist.song_count.unwrap_or(0)),
                    None => format!("{} 首 · {total}", songs.len()),
                };
                ("歌单", playlist.name.clone(), detail, library.read(cx).playlist_image_url(&playlist, pixels).or(first_cover))
            }
        };
        let casts_shadow = url.is_some() && !circle;
        let art = {
            let cover = cover(url, size).radius(8.).glyph(glyph);
            if circle { cover.circle() } else { cover }
        };
        let known_artist = artist.clone().filter(|name| library.read(cx).artists().iter().any(|artist| artist.name == *name));
        let head = div()
            .flex()
            .flex_none()
            .items_end()
            .gap(px(24.))
            .px(px(24.))
            .pt(px(24.))
            .pb(px(16.))
            .child(div().flex_none().when(casts_shadow, |frame| frame.rounded(px(8.)).shadow_md()).child(art))
            .child(
                div()
                    .flex()
                    .flex_col()
                    .flex_1()
                    .min_w_0()
                    .gap(px(4.))
                    .child(caption(kind, cx))
                    .child(title(name).line_clamp(2))
                    .when_some(artist, |about, name| {
                        about.child(
                            div().id("artist").truncate().text_color(p.accent_text).child(name).when_some(known_artist, |link, name| {
                                link.cursor_pointer().hover(|style| style.underline()).on_click(move |_, _, cx| navigate(Route::Artist(name.clone()), cx))
                            }),
                        )
                    })
                    .child(caption(detail, cx))
                    .child(div().flex().flex_wrap().items_center().gap(px(8.)).pt(px(12.)).children(self.actions(cx))),
            );
        let page = div().flex().flex_col().size_full().child(head);
        let waiting = matches!(self.subject, Subject::Playlist(_)) && self.entries.is_none() && self.error.is_none();
        if !songs.is_empty() || self.editing.is_some() {
            page.child(self.table.clone())
        } else if waiting {
            page.child(loading("正在载入曲目…", cx))
        } else if self.error.is_some() {
            page.child(div().px(px(24.)).child(text_button("retry", "重试").glyph(icons::REFRESH).on_click(cx.listener(|this, _, _, cx| {
                this.error = None;
                this.fetch(cx);
                cx.notify();
            }))))
        } else {
            page.child(empty_state(icons::PLAYLIST, "歌单还没有曲目。从任意列表把歌曲拖到左侧的歌单上，或在歌曲上点右键选“加入歌单”。", cx))
        }
    }
}
