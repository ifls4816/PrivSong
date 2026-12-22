//! One module per kind of page. Each page is a view of its own, kept while it's in the history.

pub mod detail;
pub mod folders;
pub mod grids;
pub mod home;
pub mod lists;
pub mod netease;
pub mod search;
pub mod settings;
pub mod sign_in;

use super::Route;
use super::widgets::title;
use gpui_kit::component::input::InputState;
use gpui_kit::prelude::*;
use gpui_kit::*;

pub fn view(route: &Route, search: &Entity<InputState>, window: &mut Window, cx: &mut App) -> AnyView {
    match route.clone() {
        Route::Home => cx.new(home::Home::new).into(),
        Route::Songs => cx.new(|cx| lists::SongList::new(lists::Source::Library, cx)).into(),
        Route::Favorites => cx.new(|cx| lists::SongList::new(lists::Source::Favorites, cx)).into(),
        Route::RecentlyPlayed => cx.new(|cx| lists::SongList::new(lists::Source::RecentlyPlayed, cx)).into(),
        Route::RecentlyAdded => cx.new(|cx| lists::SongList::new(lists::Source::RecentlyAdded, cx)).into(),
        Route::Daily => cx.new(|cx| lists::SongList::new(lists::Source::Daily, cx)).into(),
        Route::SearchSongs(term) => cx.new(|cx| lists::SongList::new(lists::Source::Search(term), cx)).into(),
        Route::Albums => cx.new(|cx| grids::Grid::new(grids::Kind::Albums, cx)).into(),
        Route::Artists => cx.new(|cx| grids::Grid::new(grids::Kind::Artists, cx)).into(),
        Route::Audiobooks => cx.new(|cx| grids::Grid::new(grids::Kind::Audiobooks, cx)).into(),
        Route::Playlists => cx.new(|cx| grids::Grid::new(grids::Kind::Playlists, cx)).into(),
        Route::Folder(folder) => cx.new(|cx| folders::Folder::new(folder, cx)).into(),
        Route::Album(id) => cx.new(|cx| detail::Detail::new(detail::Subject::Album(id), cx)).into(),
        Route::Artist(name) => cx.new(|cx| detail::Detail::new(detail::Subject::Artist(name), cx)).into(),
        Route::Audiobook(id) => cx.new(|cx| detail::Detail::new(detail::Subject::Audiobook(id), cx)).into(),
        Route::Playlist(id) => cx.new(|cx| detail::Detail::new(detail::Subject::Playlist(id), cx)).into(),
        Route::Netease(source) => cx.new(|cx| netease::NeteasePage::new(source, cx)).into(),
        Route::Search => cx.new(|cx| search::SearchPage::new(search.clone(), cx)).into(),
        Route::Settings => cx.new(|cx| settings::SettingsPage::new(window, cx)).into(),
    }
}

/// A page's title, with what can be done to the whole page on the right.
pub fn header(name: impl Into<SharedString>, detail: Option<String>, actions: impl IntoElement, cx: &App) -> Div {
    div()
        .flex()
        .flex_none()
        .items_center()
        .gap(px(12.))
        .px(px(24.))
        .pt(px(20.))
        .pb(px(12.))
        .child(
            div()
                .flex()
                .flex_1()
                .min_w_0()
                .items_baseline()
                .gap(px(12.))
                .child(title(name).truncate())
                .when_some(detail, |line, detail| line.child(super::widgets::caption(detail, cx).flex_none())),
        )
        .child(div().flex().flex_none().items_center().gap(px(8.)).child(actions))
}
