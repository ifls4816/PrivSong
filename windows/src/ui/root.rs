//! The window's contents: title bar with search, navigation pane, the page, the player bar, and
//! the player page over all of it. Pages are kept while they're in the history, so going back
//! finds them scrolled as they were.

use super::dialogs::{Question, ask};
use super::icons::{self, icon};
use super::motion;
use super::nav::Nav;
use super::now_playing::{NowPlaying, Panel};
use super::pages;
use super::player_bar::PlayerBar;
use super::theme::{on_cover, palette};
use super::widgets::{Pressable, caption, divider, icon_button};
use crate::netease::models::NeteaseSource;
use crate::state::library::LibraryEvent;
use crate::state::{Toast, app, settings, toasts, update_settings};
use gpui_kit::base::TransitionState;
use gpui_kit::component::input::{Input, InputEvent, InputState};
use gpui_kit::component::notification::Notification;
use gpui_kit::component::{Sizable, WindowExt};
use gpui_kit::prelude::*;
use gpui_kit::*;
use std::time::Instant;

pub const TITLE_BAR_HEIGHT: f32 = 48.;
pub const PLAYER_BAR_HEIGHT: f32 = 92.;

actions!(privsong, [
    TogglePlay, NextSong, PreviousSong, VolumeUp, VolumeDown, ToggleMute, SeekForward, SeekBackward, ToggleShuffle, CycleRepeat,
    Search, Refresh, GoBack, ToggleNowPlaying, ToggleFullScreen, OpenSettings, Escape
]);

pub fn bind_keys(cx: &mut App) {
    // The window's own context, so a menu, a dialog or a text box gets its keys first.
    let context = Some("PrivSong");
    cx.bind_keys([
        KeyBinding::new("space", TogglePlay, context),
        KeyBinding::new("ctrl-p", TogglePlay, context),
        KeyBinding::new("ctrl-right", NextSong, context),
        KeyBinding::new("ctrl-left", PreviousSong, context),
        KeyBinding::new("ctrl-up", VolumeUp, context),
        KeyBinding::new("ctrl-down", VolumeDown, context),
        KeyBinding::new("ctrl-m", ToggleMute, context),
        KeyBinding::new("ctrl-shift-right", SeekForward, context),
        KeyBinding::new("ctrl-shift-left", SeekBackward, context),
        KeyBinding::new("ctrl-h", ToggleShuffle, context),
        KeyBinding::new("ctrl-t", CycleRepeat, context),
        KeyBinding::new("ctrl-f", Search, context),
        KeyBinding::new("ctrl-e", Search, context),
        KeyBinding::new("f5", Refresh, context),
        KeyBinding::new("ctrl-r", Refresh, context),
        KeyBinding::new("alt-left", GoBack, context),
        KeyBinding::new("ctrl-l", ToggleNowPlaying, context),
        KeyBinding::new("f11", ToggleFullScreen, context),
        KeyBinding::new("ctrl-,", OpenSettings, context),
        KeyBinding::new("escape", Escape, context),
    ]);
}

#[derive(Clone, Debug, PartialEq)]
pub enum Route {
    Home,
    Songs,
    Albums,
    Artists,
    Audiobooks,
    /// A folder on the server; None is the music libraries themselves.
    Folder(Option<(String, String)>),
    Favorites,
    RecentlyPlayed,
    RecentlyAdded,
    /// Today's picks from the library, all of them.
    Daily,
    Playlists,
    Playlist(String),
    Album(String),
    Artist(String),
    Audiobook(String),
    Netease(NeteaseSource),
    Search,
    /// Every song a search found.
    SearchSongs(String),
    Settings,
}

/// How anything reaches the window: the root view and the window it's in.
struct RootHandle(WeakEntity<Root>, AnyWindowHandle);

impl Global for RootHandle {}

fn with_root(cx: &mut App, run: impl FnOnce(&mut Root, &mut Window, &mut Context<Root>) + 'static) {
    cx.defer(move |cx| {
        let Some(RootHandle(root, window)) = cx.try_global::<RootHandle>() else { return };
        let (root, window) = (root.clone(), *window);
        let _ = window.update(cx, |_, window, cx| root.update(cx, |root, cx| run(root, window, cx)));
    });
}

pub fn navigate(route: Route, cx: &mut App) {
    with_root(cx, move |root, window, cx| root.go(route, window, cx));
}

/// Goes back if `route` is showing: what it showed is gone.
pub fn leave(route: Route, cx: &mut App) {
    with_root(cx, move |root, window, cx| {
        root.history.retain(|page| page.route != route);
        if root.history.is_empty() {
            root.go(Route::Home, window, cx);
        }
        cx.notify();
    });
}

pub fn open_now_playing(panel: Option<Panel>, cx: &mut App) {
    with_root(cx, move |root, window, cx| root.open_player(panel, window, cx));
}

pub fn nav_collapsed(window: &Window, cx: &App) -> bool {
    settings(cx).sidebar_collapsed || window.viewport_size().width < px(900.)
}

fn nav_width(window: &Window, cx: &App) -> f32 {
    if nav_collapsed(window, cx) { 56. } else { 248. }
}

/// The page's width, for laying out columns and cards.
pub fn content_width(window: &Window, cx: &App) -> f32 {
    f32::from(window.viewport_size().width) - nav_width(window, cx)
}

struct Page {
    route: Route,
    view: AnyView,
}

pub struct Root {
    history: Vec<Page>,
    nav: Entity<Nav>,
    bar: Entity<PlayerBar>,
    /// The player page slides up over everything with a bar of its own, and is kept until it's down.
    player: Option<Entity<NowPlaying>>,
    player_bar: Entity<PlayerBar>,
    player_open: bool,
    player_slide: TransitionState<f32>,
    /// The bar at the bottom, which rises with the first song.
    bar_rise: TransitionState<f32>,
    nav_slide: TransitionState<Pixels>,
    /// When the page showing was first drawn, and whether it was gone back to.
    page_since: Option<Instant>,
    went_back: bool,
    sign_in: Entity<pages::sign_in::SignIn>,
    search: Entity<InputState>,
    search_focused: bool,
    expired_shown: bool,
    focus: FocusHandle,
    _subscriptions: Vec<Subscription>,
}

impl Root {
    pub fn new(window: &mut Window, cx: &mut Context<Self>) -> Self {
        cx.set_global(RootHandle(cx.weak_entity(), window.window_handle()));
        let state = app(cx).clone();
        let search = cx.new(|cx| InputState::new(window, cx).placeholder("搜索歌曲、专辑、艺人"));
        let subscriptions = vec![
            cx.subscribe_in(&state.library, window, |this, _, event, window, cx| {
                if matches!(event, LibraryEvent::AccountChanged) {
                    this.history.clear();
                    this.player_open = false;
                    this.expired_shown = false;
                    this.search.update(cx, |search, cx| search.set_value("", window, cx));
                    this.go(Route::Home, window, cx);
                }
            }),
            cx.observe_in(&state.netease, window, |_, cloud, window, cx| {
                let Some((generation, message)) = cloud.read(cx).login_notice.clone() else { return };
                let question = Question {
                    title: "云音乐登录提示".into(),
                    message: message.into(),
                    yes: "重新登录".into(),
                    no: "稍后".into(),
                };
                cloud.update(cx, |state, _| state.login_notice = None);
                ask(question, window, cx, move |_, cx| {
                    if cloud.read(cx).generation != generation { return; }
                    if cloud.read(cx).is_signed_in() {
                        cloud.update(cx, |state, cx| state.sign_out(cx));
                    }
                    navigate(Route::Netease(NeteaseSource::Daily), cx);
                }, |_, _| {});
            }),
            cx.observe_in(&state.library, window, |this, library, window, cx| {
                let expired = library.read(cx).expired;
                if expired && !std::mem::replace(&mut this.expired_shown, expired) {
                    this.ask_to_sign_in_again(window, cx);
                }
                this.expired_shown = expired;
            }),
            cx.subscribe_in(&toasts(cx), window, |_, _, Toast(message), window, cx| {
                struct Message;
                window.push_notification(Notification::new().id::<Message>().message(message.clone()), cx);
            }),
            cx.subscribe_in(&search, window, |this, search, event, window, cx| match event {
                InputEvent::Change => {
                    if !search.read(cx).value().trim().is_empty() {
                        this.go(Route::Search, window, cx);
                    }
                    cx.notify();
                }
                InputEvent::PressEnter { .. } => {
                    let term = search.read(cx).value().to_string();
                    if !term.trim().is_empty() {
                        this.go(Route::Search, window, cx);
                    }
                    app(cx).library.clone().update(cx, |library, cx| {
                        library.activity.record_search(&term);
                        cx.notify();
                    });
                }
                InputEvent::Focus => {
                    this.search_focused = true;
                    cx.notify();
                }
                InputEvent::Blur => {
                    this.search_focused = false;
                    cx.notify();
                }
            }),
            // What had it left with its page: the keys would reach nothing.
            cx.on_focus_lost(window, |this, window, cx| this.focus.focus(window, cx)),
            cx.observe_window_bounds(window, |_, _, cx| cx.notify()),
            cx.observe_window_activation(window, |_, _, cx| cx.notify()),
            cx.observe_window_appearance(window, |_, window, cx| {
                super::theme::apply(cx);
                crate::platform::window::follow_theme(window, cx);
            }),
        ];
        let mut root = Self {
            history: Vec::new(),
            nav: cx.new(Nav::new),
            bar: cx.new(|cx| PlayerBar::new(false, window, cx)),
            player: None,
            player_bar: cx.new(|cx| PlayerBar::new(true, window, cx)),
            player_open: false,
            player_slide: TransitionState::default(),
            bar_rise: TransitionState::default(),
            nav_slide: TransitionState::default(),
            page_since: None,
            went_back: false,
            sign_in: cx.new(|cx| pages::sign_in::SignIn::new(window, cx)),
            search,
            search_focused: false,
            expired_shown: false,
            focus: cx.focus_handle(),
            _subscriptions: subscriptions,
        };
        root.go(Route::Home, window, cx);
        root.focus.focus(window, cx);
        root
    }

    fn go(&mut self, route: Route, window: &mut Window, cx: &mut Context<Self>) {
        // The page a player button leads to is under the player page.
        self.player_open = false;
        if self.history.last().is_none_or(|page| page.route != route) {
            // A search is one page however often it's returned to.
            if route == Route::Search {
                self.history.retain(|page| page.route != Route::Search);
            }
            let view = pages::view(&route, &self.search, window, cx);
            self.history.push(Page { route: route.clone(), view });
            (self.page_since, self.went_back) = (None, false);
            if self.history.len() > 30 {
                self.history.remove(0);
            }
        }
        self.nav.update(cx, |nav, cx| nav.show(route, cx));
        cx.notify();
    }

    fn back(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        if std::mem::take(&mut self.player_open) {
            // Only the player page goes.
        } else if self.history.len() > 1 {
            let left = self.history.pop();
            (self.page_since, self.went_back) = (None, true);
            if left.is_some_and(|page| page.route == Route::Search) {
                self.search.update(cx, |search, cx| search.set_value("", window, cx));
            }
            let route = self.history.last().expect("more than one before").route.clone();
            self.nav.update(cx, |nav, cx| nav.show(route, cx));
        }
        self.focus.focus(window, cx);
        cx.notify();
    }

    fn open_player(&mut self, panel: Option<Panel>, window: &mut Window, cx: &mut Context<Self>) {
        if app(cx).player.read(cx).current().is_none() {
            return;
        }
        match (self.player.as_ref().filter(|_| self.player_open), panel) {
            // The same button again closes it.
            (Some(player), Some(panel)) if player.read(cx).panel() != panel => player.update(cx, |player, cx| player.show(panel, cx)),
            (Some(_), _) => self.player_open = false,
            (None, panel) => {
                self.player_open = true;
                let player = cx.new(|cx| NowPlaying::new(panel.unwrap_or(Panel::Lyrics), window, cx));
                self.player = Some(player);
            }
        }
        cx.notify();
    }

    fn ask_to_sign_in_again(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let question = Question {
            title: format!("{}登录已过期", app(cx).library.read(cx).source().in_text().trim_start()).into(),
            message: "服务器不再接受当前的登录，需要重新登录才能播放和同步。已缓存的资料库仍可浏览。".into(),
            yes: "重新登录".into(),
            no: "稍后".into(),
        };
        let (again, later) = (app(cx).library.clone(), app(cx).library.clone());
        let sign_out = move |_: &mut Window, cx: &mut App| again.update(cx, |library, cx| library.sign_out(cx));
        ask(question, window, cx, sign_out, move |_, cx| later.update(cx, |library, cx| library.dismiss_expired(cx)));
    }

    /// Keys typed into a text box stay there; the rest reach the player.
    fn player_key(&mut self, window: &Window, cx: &mut Context<Self>, run: impl FnOnce(&mut crate::state::player::Player, &mut Context<crate::state::player::Player>)) {
        if window.context_stack().iter().any(|context| context.contains("Input")) {
            return cx.propagate();
        }
        app(cx).player.clone().update(cx, run);
    }

    // ---- Drawing ----

    fn title_bar(&self, signed_in: bool, over_cover: bool, window: &Window, cx: &mut Context<Self>) -> impl IntoElement {
        let p = palette(cx);
        let can_go_back = over_cover || self.history.len() > 1;
        let text = if over_cover { on_cover(0.9) } else if window.is_window_active() { p.text } else { p.text_tertiary };
        let maximized = window.is_maximized();
        let drag = || div().window_control_area(WindowControlArea::Drag).h_full();
        let in_settings = self.history.last().is_some_and(|page| page.route == Route::Settings);
        // Both sides as wide as each other, so the search box is in the middle of the window.
        let side = || div().flex().flex_1().flex_basis(px(0.)).min_w_0().h_full().items_center();
        div()
            .flex()
            .flex_none()
            .items_center()
            .w_full()
            .h(px(TITLE_BAR_HEIGHT))
            .text_color(text)
            .child(
                side()
                    .when(signed_in, |bar| {
                        bar.child(div().pl(px(8.)).flex().items_center().child(if over_cover {
                            icon_button("back", icons::CHEVRON_DOWN, "收起播放页 (Esc)").sized(40., 14.).on_cover(true).on_click(cx.listener(|this, _, window, cx| this.back(window, cx)))
                        } else {
                            icon_button("back", icons::BACK, "返回 (Alt+←)").sized(40., 14.).disabled(!can_go_back).on_click(cx.listener(|this, _, window, cx| this.back(window, cx)))
                        }))
                    })
                    .child(
                        drag()
                            .flex_1()
                            .flex()
                            .items_center()
                            .gap(px(12.))
                            .pl(px(16.))
                            .when(!signed_in, |name| {
                                name.child(img(crate::app_icon()).size(px(18.)).rounded(px(4.))).child(div().text_size(px(12.)).child("私音"))
                            }),
                    ),
            )
            .when(signed_in && !over_cover, |bar| bar.child(self.search_box(window, cx)))
            .child(
                side()
                    .child(drag().flex_1())
                    .when(signed_in && !over_cover, |bar| {
                        bar.child(
                            icon_button("settings", icons::SETTINGS, "设置 (Ctrl+,)")
                                .sized(36., 16.)
                                .when(in_settings, |button| button.color(p.accent_text))
                                .on_click(cx.listener(|this, _, window, cx| this.go(Route::Settings, window, cx))),
                        )
                    })
                    .child(caption_button("minimize", icons::MINIMIZE, WindowControlArea::Min, over_cover, cx))
                    .child(caption_button("maximize", if maximized { icons::RESTORE } else { icons::MAXIMIZE }, WindowControlArea::Max, over_cover, cx))
                    .child(caption_button("close", icons::CLOSE_WINDOW, WindowControlArea::Close, over_cover, cx)),
            )
    }

    /// The navigation and the page showing.
    fn body(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement + use<> {
        let p = palette(cx);
        let width = px(nav_width(window, cx));
        let shown_width = self.nav_slide.sample(width, motion::resize(), window, cx).value;
        let since = *self.page_since.get_or_insert_with(Instant::now);
        let arrived = motion::arriving(since, motion::PAGE, window, cx);
        // A new page comes up from below; one gone back to settles from above.
        let way = if self.went_back { -16. } else { 36. };
        div()
            .flex()
            .flex_1()
            .min_h_0()
            .child(div().flex_none().h_full().w(shown_width).overflow_hidden().child(div().h_full().w(width).child(self.nav.clone())))
            .child(
                div()
                    .flex()
                    .flex_col()
                    .flex_1()
                    .min_w_0()
                    .h_full()
                    .overflow_hidden()
                    .rounded_tl(px(8.))
                    .border_t_1()
                    .border_l_1()
                    .border_color(p.card_stroke)
                    .bg(p.layer)
                    .child(div().relative().size_full().top(px(way * (1. - arrived))).opacity(arrived).children(self.history.last().map(|page| page.view.clone()))),
            )
    }

    fn search_box(&self, window: &Window, cx: &mut Context<Self>) -> impl IntoElement {
        let p = palette(cx);
        let width = (f32::from(window.viewport_size().width) * 0.36).clamp(200., 460.);
        let has_history = !app(cx).library.read(cx).activity.searches.is_empty();
        let show_history = self.search_focused && has_history && self.search.read(cx).value().trim().is_empty();
        div()
            .relative()
            .occlude()
            .w(px(width))
            .child(
                Input::new(&self.search)
                    .small()
                    .h(px(32.))
                    .bg(p.control)
                    .border_color(p.control_stroke)
                    .cleanable(true)
                    .aria_label("搜索资料库")
                    .prefix(icon(icons::SEARCH, 14.).text_color(p.text_secondary)),
            )
            .when(show_history, |search| {
                search.child(deferred(div().absolute().top(px(36.)).left_0().w_full().child(self.search_history(cx))).with_priority(2))
            })
    }

    fn search_history(&self, cx: &mut Context<Self>) -> impl IntoElement {
        let p = palette(cx);
        let searches = app(cx).library.read(cx).activity.searches.clone();
        let library = app(cx).library.clone();
        let clear = library.clone();
        div()
            .occlude()
            .p(px(4.))
            .rounded(px(8.))
            .border_1()
            .border_color(p.control_stroke)
            .bg(p.flyout)
            .shadow_lg()
            .text_color(p.text)
            .child(
                div()
                    .flex()
                    .items_center()
                    .justify_between()
                    .px(px(12.))
                    .py(px(4.))
                    .child(caption("搜索历史", cx))
                    .child(
                        div()
                            .id("clear-history")
                            .px(px(8.))
                            .py(px(4.))
                            .rounded(px(4.))
                            .text_size(px(12.))
                            .text_color(p.accent_text)
                            .pressable("清空历史", cx)
                            .child("清空历史")
                            // On the way down: by the time the button is up the box has lost its
                            // focus and this list is gone.
                            .on_mouse_down(MouseButton::Left, move |_, window, cx| {
                                window.prevent_default();
                                clear.update(cx, |library, cx| {
                                    library.activity.clear_searches();
                                    cx.notify();
                                });
                            }),
                    ),
            )
            .children(searches.into_iter().take(8).enumerate().map(|(at, term)| {
                let (chosen, removed, library) = (term.clone(), term.clone(), library.clone());
                div()
                    .id(at)
                    .flex()
                    .items_center()
                    .gap(px(12.))
                    .h(px(36.))
                    .pl(px(12.))
                    .pr(px(4.))
                    .rounded(px(4.))
                    .hover(move |style| style.bg(p.hover))
                    .child(icon(icons::HISTORY, 14.).text_color(p.text_secondary))
                    .child(div().flex_1().min_w_0().truncate().child(term))
                    .child(
                        div()
                            .id("forget")
                            .flex()
                            .items_center()
                            .justify_center()
                            .size(px(28.))
                            .rounded(px(4.))
                            .hover(move |style| style.bg(p.hover))
                            .child(icon(icons::CLOSE, 10.).text_color(p.text_secondary))
                            .on_mouse_down(MouseButton::Left, move |_, window, cx| {
                                window.prevent_default();
                                cx.stop_propagation();
                                library.update(cx, |library, cx| {
                                    library.activity.remove_search(&removed);
                                    cx.notify();
                                });
                            }),
                    )
                    .on_mouse_down(
                        MouseButton::Left,
                        cx.listener(move |this, _, window, cx| {
                            window.prevent_default();
                            this.search.update(cx, |search, cx| search.set_value(chosen.clone(), window, cx));
                            this.go(Route::Search, window, cx);
                        }),
                    )
            }))
    }
}

/// Minimize, maximize and close, as wide as Windows draws them. Windows itself handles the
/// clicks, so hovering maximize offers its snap layouts.
fn caption_button(id: &'static str, glyph: char, area: WindowControlArea, over_cover: bool, cx: &App) -> impl IntoElement {
    let p = palette(cx);
    let close = area == WindowControlArea::Close;
    let (hover, pressed) = if over_cover { (white().opacity(0.12), white().opacity(0.07)) } else { (p.hover, p.pressed) };
    div()
        .id(id)
        .flex()
        .flex_none()
        .items_center()
        .justify_center()
        .w(px(46.))
        .h_full()
        .occlude()
        .window_control_area(area)
        .hover(move |style| if close { style.bg(rgb(0xC42B1C)).text_color(white()) } else { style.bg(hover) })
        .active(move |style| if close { style.bg(rgba(0xC42B1CE6)).text_color(white().opacity(0.7)) } else { style.bg(pressed) })
        .child(icon(glyph, 10.))
}

impl Render for Root {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let p = palette(cx);
        let signed_in = app(cx).library.read(cx).session.is_some();
        let has_song = app(cx).player.read(cx).current().is_some();
        if !has_song {
            self.player_open = false;
        }
        let up = self.player_slide.sample(if self.player_open { 1. } else { 0. }, motion::sheet(self.player_open), window, cx).value;
        if !self.player_open && up <= 0. {
            self.player = None;
        }
        let bar = self.bar_rise.sample(if has_song { 1. } else { 0. }, motion::resize(), window, cx).value;
        let height = window.viewport_size().height;
        div()
            .id("root")
            .key_context("PrivSong")
            .track_focus(&self.focus)
            .size_full()
            .flex()
            .flex_col()
            .relative()
            .text_color(p.text)
            .text_size(px(14.))
            .line_height(px(20.))
            .when(!crate::platform::window::has_mica(), |root| root.bg(p.base))
            .on_action(cx.listener(|this, _: &TogglePlay, window, cx| this.player_key(window, cx, |player, cx| player.toggle(cx))))
            .on_action(cx.listener(|this, _: &NextSong, window, cx| this.player_key(window, cx, |player, cx| player.next(cx))))
            .on_action(cx.listener(|this, _: &PreviousSong, window, cx| this.player_key(window, cx, |player, cx| player.previous(cx))))
            .on_action(cx.listener(|this, _: &SeekForward, window, cx| this.player_key(window, cx, |player, cx| player.seek_by(10_000, cx))))
            .on_action(cx.listener(|this, _: &SeekBackward, window, cx| this.player_key(window, cx, |player, cx| player.seek_by(-10_000, cx))))
            .on_action(cx.listener(|this, _: &VolumeUp, window, cx| this.player_key(window, cx, |player, cx| player.set_volume(settings(cx).volume + 0.05, cx))))
            .on_action(cx.listener(|this, _: &VolumeDown, window, cx| this.player_key(window, cx, |player, cx| player.set_volume(settings(cx).volume - 0.05, cx))))
            .on_action(cx.listener(|this, _: &ToggleMute, window, cx| this.player_key(window, cx, |player, cx| player.toggle_mute(cx))))
            .on_action(cx.listener(|this, _: &ToggleShuffle, window, cx| this.player_key(window, cx, |player, cx| player.toggle_shuffle(cx))))
            .on_action(cx.listener(|this, _: &CycleRepeat, window, cx| this.player_key(window, cx, |player, cx| player.cycle_repeat(cx))))
            .on_action(cx.listener(|_, _: &Refresh, _, cx| {
                app(cx).artwork.clone().update(cx, |artwork, _| artwork.retry_missing());
                app(cx).library.clone().update(cx, |library, cx| library.refresh(cx));
            }))
            .on_action(cx.listener(|this, _: &Search, window, cx| {
                this.player_open = false;
                this.search.update(cx, |search, cx| search.focus(window, cx));
                cx.notify();
            }))
            .on_action(cx.listener(|this, _: &GoBack, window, cx| this.back(window, cx)))
            .on_action(cx.listener(|this, _: &ToggleNowPlaying, window, cx| this.open_player(None, window, cx)))
            .on_action(cx.listener(|_, _: &ToggleFullScreen, window, _| window.toggle_fullscreen()))
            .on_action(cx.listener(|this, _: &OpenSettings, window, cx| this.go(Route::Settings, window, cx)))
            .on_action(cx.listener(|this, _: &Escape, window, cx| {
                if window.is_fullscreen() {
                    window.toggle_fullscreen();
                } else if this.player_open {
                    this.back(window, cx);
                }
                // Out of the search box, so the space bar plays and pauses again.
                this.focus.focus(window, cx);
            }))
            .on_mouse_down(MouseButton::Navigate(NavigationDirection::Back), cx.listener(|this, _, window, cx| this.back(window, cx)))
            .map(|root| {
                if !signed_in {
                    return root.child(self.title_bar(false, false, window, cx)).child(self.sign_in.clone());
                }
                // Once the player page covers everything there's nothing below to draw.
                let root = root.when(up < 1. || self.player.is_none(), |root| {
                    root.child(self.title_bar(true, false, window, cx))
                        .child(self.body(window, cx))
                        .when(bar > 0., |root| {
                            let whole = PLAYER_BAR_HEIGHT + 1.;
                            root.child(div().flex_none().h(px(whole * bar)).overflow_hidden().child(div().h(px(whole)).child(divider(cx)).child(self.bar.clone())))
                        })
                });
                let Some(player) = self.player.clone() else { return root };
                root.when(up < 1., |root| root.child(div().absolute().inset_0().size_full().bg(black().opacity(0.35 * up)))).child(
                    div()
                        .id("player-sheet")
                        .absolute()
                        .left_0()
                        .top(height * (1. - up))
                        .w_full()
                        .h(height)
                        .occlude()
                        .child(player)
                        .child(
                            div()
                                .absolute()
                                .inset_0()
                                .size_full()
                                .flex()
                                .flex_col()
                                .justify_between()
                                .child(self.title_bar(true, true, window, cx))
                                .child(self.player_bar.clone()),
                        ),
                )
            })
    }
}

pub fn toggle_nav(cx: &mut App) {
    update_settings(cx, |settings| settings.sidebar_collapsed = !settings.sidebar_collapsed);
    with_root(cx, |_, _, cx| cx.notify());
}

/// Keeps the term in the search box in the history: one of its results was used.
pub fn remember_search(cx: &mut App) {
    with_root(cx, |root, _, cx| {
        let term = root.search.read(cx).value().to_string();
        app(cx).library.clone().update(cx, |library, _| library.activity.record_search(&term));
    });
}
