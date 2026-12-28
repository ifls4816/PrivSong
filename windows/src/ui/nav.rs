//! The navigation pane: NetEase, the playlists, which take songs dropped on them and are put in
//! order by dragging, and the library. It scrolls without a scroll bar.

use super::icons::{self, icon};
use super::menus::{DraggedSongs, add_to_playlist, playlist_menu};
use super::motion;
use super::root::{Route, nav_collapsed, navigate, toggle_nav};
use super::theme::palette;
use super::widgets::{Pressable, caption, cover, divider, icon_button};
use super::dialogs;
use crate::data::models::MusicPlaylist;
use crate::netease::models::NeteaseSource;
use crate::state::app;
use gpui_kit::component::menu::ContextMenuExt;
use gpui_kit::component::tooltip::Tooltip;
use gpui_kit::prelude::*;
use gpui_kit::*;
use std::time::Instant;

/// More playlists than this fold up, so the library below them stays within reach.
const PLAYLISTS_SHOWN: usize = 8;

#[derive(Clone)]
struct DraggedPlaylist(MusicPlaylist);

impl Render for DraggedPlaylist {
    fn render(&mut self, _: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let p = palette(cx);
        div().px(px(12.)).py(px(6.)).rounded(px(4.)).border_1().border_color(p.control_stroke).bg(p.flyout).shadow_md().child(self.0.name.clone())
    }
}

pub struct Nav {
    route: Route,
    /// Since when.
    selected: Instant,
    all_playlists: bool,
    scroll: ScrollHandle,
    _subscriptions: [Subscription; 2],
}

impl Nav {
    pub fn new(cx: &mut Context<Self>) -> Self {
        let state = app(cx).clone();
        let subscriptions = [cx.observe(&state.library, |_, _, cx| cx.notify()), cx.observe(&state.netease, |_, _, cx| cx.notify())];
        Self { route: Route::Home, selected: Instant::now(), all_playlists: false, scroll: ScrollHandle::new(), _subscriptions: subscriptions }
    }

    pub fn show(&mut self, route: Route, cx: &mut Context<Self>) {
        if self.route != route {
            self.route = route;
            self.selected = Instant::now();
        }
        cx.notify();
    }

    fn item(&self, route: Route, glyph: char, label: impl Into<SharedString>, collapsed: bool, window: &Window, cx: &App) -> Stateful<Div> {
        let label = label.into();
        let selected = match (&self.route, &route) {
            (Route::Folder(_), Route::Folder(_)) => true,
            (Route::Netease(_), Route::Netease(source)) if collapsed => *source == NeteaseSource::Daily,
            (current, route) => current == route,
        };
        self.entry(SharedString::from(format!("{route:?}")), label.clone(), selected, collapsed, icon(glyph, 16.).into_any_element(), window, cx)
            .on_click(move |_, _, cx| navigate(route.clone(), cx))
    }

    #[allow(clippy::too_many_arguments)]
    fn entry(&self, id: SharedString, label: SharedString, selected: bool, collapsed: bool, lead: AnyElement, window: &Window, cx: &App) -> Stateful<Div> {
        let p = palette(cx);
        let tip = label.clone();
        div()
            .id(id)
            .relative()
            .flex()
            .flex_none()
            .items_center()
            .h(px(36.))
            .mx(px(4.))
            .my(px(1.))
            .px(px(12.))
            .gap(px(14.))
            .rounded(px(4.))
            .when(selected, |item| {
                // The mark grows out of its middle.
                let grown = motion::arriving(self.selected, motion::QUICK, window, cx);
                item.bg(p.hover).child(div().absolute().left_0().top(px(18. - 8. * grown)).w(px(3.)).h(px(16. * grown)).rounded(px(2.)).bg(p.accent))
            })
            .pressable(label.clone(), cx)
            .aria_selected(selected)
            .child(div().flex().flex_none().size(px(20.)).items_center().justify_center().child(lead))
            .when(!collapsed, |item| item.child(div().flex_1().min_w_0().truncate().child(label)))
            .when(collapsed, |item| item.tooltip(move |window, cx| Tooltip::new(tip.clone()).build(window, cx)))
    }

    fn playlist(&self, playlist: MusicPlaylist, collapsed: bool, window: &Window, cx: &mut Context<Self>) -> impl IntoElement + use<> {
        let p = palette(cx);
        let route = Route::Playlist(playlist.id.clone());
        let url = app(cx).library.read(cx).playlist_image_url(&playlist, 96);
        let lead = cover(url, 24.).glyph(icons::PLAYLIST).into_any_element();
        let (menu, dropped, target, dragged) = (playlist.clone(), playlist.clone(), playlist.id.clone(), DraggedPlaylist(playlist.clone()));
        self.entry(playlist.id.clone().into(), playlist.name.clone().into(), self.route == route, collapsed, lead, window, cx)
            .on_click(move |_, _, cx| navigate(route.clone(), cx))
            .on_drag(dragged, |dragged, _, _, cx| cx.new(|_| dragged.clone()))
            .drag_over::<DraggedSongs>(move |style, _, _, _| style.bg(p.accent.opacity(0.2)))
            .drag_over::<DraggedPlaylist>(move |style, _, _, _| style.border_t_2().border_color(p.accent))
            .on_drop(move |songs: &DraggedSongs, _, cx| add_to_playlist(dropped.clone(), &songs.0, cx))
            .on_drop(move |moved: &DraggedPlaylist, _, cx| {
                app(cx).library.clone().update(cx, |library, cx| library.move_playlist(&moved.0.id, Some(&target), cx))
            })
            .context_menu(move |popup, _, _| playlist_menu(popup, menu.clone()))
    }
}

impl Render for Nav {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let collapsed = nav_collapsed(window, cx);
        let state = app(cx).clone();
        let library = state.library.read(cx);
        let (has_books, has_folders) = (!library.audiobooks().is_empty(), library.capabilities().folders);
        let playlists = library.playlists();
        let signed_in = state.netease.read(cx).is_signed_in();
        let heading = |text: &'static str, cx: &App| {
            if collapsed { divider(cx).my(px(8.)).into_any_element() } else { caption(text, cx).px(px(16.)).pt(px(16.)).pb(px(6.)).into_any_element() }
        };
        div()
            .flex()
            .flex_col()
            .size_full()
            .pb(px(4.))
            .child(
                div().flex().flex_none().px(px(8.)).pb(px(4.)).child(
                    icon_button("toggle-nav", icons::MENU, if collapsed { "展开导航" } else { "收起导航" }).sized(40., 16.).on_click(|_, _, cx| toggle_nav(cx)),
                ),
            )
            .child(
                div()
                    .id("nav-items")
                    .flex()
                    .flex_col()
                    .flex_1()
                    .min_h_0()
                    .overflow_y_scroll()
                    .track_scroll(&self.scroll)
                    .child(self.item(Route::Home, icons::HOME, "首页", collapsed, window, cx))
                    .child(heading("云音乐", cx))
                    .map(|nav| {
                        if !signed_in || collapsed {
                            let label = if signed_in { "云音乐" } else { "登录云音乐" };
                            return nav.child(self.item(Route::Netease(NeteaseSource::Daily), icons::CLOUD, label, collapsed, window, cx));
                        }
                        nav.child(self.item(Route::Netease(NeteaseSource::Daily), icons::CALENDAR, "每日推荐", collapsed, window, cx))
                            .child(self.item(Route::Netease(NeteaseSource::Radar), icons::RADAR, "私人雷达", collapsed, window, cx))
                            .child(self.item(Route::Netease(NeteaseSource::Likes), icons::HEART, "我喜欢的", collapsed, window, cx))
                    })
                    .map(|nav| {
                        if collapsed {
                            return nav.child(heading("歌单", cx)).child(self.item(Route::Playlists, icons::PLAYLIST, "歌单", collapsed, window, cx));
                        }
                        let count = playlists.len();
                        let shown = if self.all_playlists { count } else { PLAYLISTS_SHOWN };
                        nav.child(
                            div()
                                .flex()
                                .items_center()
                                .justify_between()
                                .pl(px(16.))
                                .pr(px(8.))
                                .pt(px(10.))
                                .child(
                                    div()
                                        .id("all-playlists")
                                        .rounded(px(4.))
                                        .pressable("全部歌单", cx)
                                        .child(caption("歌单", cx))
                                        .on_click(|_, _, cx| navigate(Route::Playlists, cx)),
                                )
                                .child(icon_button("new-playlist", icons::ADD, "新建歌单").sized(28., 12.).on_click(|_, window, cx| dialogs::new_playlist(Vec::new(), window, cx))),
                        )
                        .children(playlists.into_iter().take(shown).map(|playlist| self.playlist(playlist, collapsed, window, cx)).collect::<Vec<_>>())
                        .when(count > PLAYLISTS_SHOWN, |nav| {
                            let (glyph, label) = if self.all_playlists {
                                (icons::CHEVRON_UP, "收起".to_string())
                            } else {
                                (icons::CHEVRON_DOWN, format!("展开全部 {count} 个"))
                            };
                            nav.child(self.entry("more-playlists".into(), label.into(), false, collapsed, icon(glyph, 12.).into_any_element(), window, cx).on_click(cx.listener(
                                |this, _, _, cx| {
                                    this.all_playlists = !this.all_playlists;
                                    cx.notify();
                                },
                            )))
                        })
                    })
                    .child(heading("资料库", cx))
                    .child(self.item(Route::Songs, icons::SONG, "歌曲", collapsed, window, cx))
                    .child(self.item(Route::Albums, icons::ALBUM, "专辑", collapsed, window, cx))
                    .child(self.item(Route::Artists, icons::ARTIST, "艺人", collapsed, window, cx))
                    .when(has_books, |nav| nav.child(self.item(Route::Audiobooks, icons::BOOK, "有声书", collapsed, window, cx)))
                    .when(has_folders, |nav| nav.child(self.item(Route::Folder(None), icons::FOLDER, "文件夹", collapsed, window, cx)))
                    .child(self.item(Route::Favorites, icons::HEART, "我喜欢的", collapsed, window, cx))
                    .child(self.item(Route::RecentlyPlayed, icons::HISTORY, "最近播放", collapsed, window, cx)),
            )
    }
}
