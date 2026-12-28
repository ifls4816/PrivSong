//! What can be done with songs: the same menu wherever they're listed, and the actions behind it.

use super::dialogs;
use crate::data::models::{MusicPlaylist, Song};
use crate::state::{app, toast};
use crate::ui::{Route, navigate};
use gpui_kit::component::menu::{PopupMenu, PopupMenuItem};
use gpui_kit::*;
use std::rc::Rc;

pub fn is_liked(song: &Song, cx: &App) -> bool {
    if song.netease.is_some() { app(cx).netease.read(cx).is_liked(song) } else { app(cx).library.read(cx).is_favorite(song) }
}

/// The server's favorites and NetEase hearts, whichever each song has.
pub fn set_liked(songs: &[Song], liked: bool, cx: &mut App) {
    let state = app(cx).clone();
    let (netease, own): (Vec<Song>, Vec<Song>) =
        songs.iter().filter(|song| is_liked(song, cx) != liked).cloned().partition(|song| song.netease.is_some());
    state.netease.update(cx, |store, cx| netease.iter().for_each(|song| store.toggle_like(song, cx)));
    if own.is_empty() {
        return;
    }
    let saving = state.library.update(cx, |library, cx| library.set_favorite(own, liked, cx));
    cx.spawn(async move |cx| {
        if let Err(error) = saving.await {
            cx.update(|cx| toast(cx, error));
        }
    })
    .detach();
}

/// Plays `songs` from `index`, without those whose file the server has lost.
pub fn play(mut songs: Vec<Song>, index: Option<usize>, shuffled: bool, cx: &mut App) {
    let index = index.map(|at| songs.iter().take(at).filter(|song| !song.is_missing).count());
    songs.retain(|song| !song.is_missing);
    app(cx).player.clone().update(cx, |player, cx| player.play_songs(songs, index, shuffled, 0, cx));
}

pub fn queue(mut songs: Vec<Song>, next: bool, cx: &mut App) {
    songs.retain(|song| !song.is_missing);
    app(cx).player.clone().update(cx, |player, cx| player.queue_songs(songs, next, cx));
}

/// Only the server's own songs fit in its playlists.
pub fn fits_playlist(song: &Song) -> bool {
    song.netease.is_none() && !song.is_audiobook_audio()
}

pub fn add_to_playlist(playlist: MusicPlaylist, songs: &[Song], cx: &mut App) {
    let ids: Vec<String> = songs.iter().filter(|song| fits_playlist(song)).map(|song| song.id.clone()).collect();
    if ids.is_empty() {
        let source = app(cx).library.read(cx).source().in_text();
        return toast(cx, format!("云音乐歌曲和有声书不能加入{source}歌单"));
    }
    let adding = app(cx).library.clone().update(cx, |library, cx| library.append_to_playlist(playlist.id, ids, cx));
    cx.spawn(async move |cx| {
        let message = match adding.await {
            Ok(0) => format!("「{}」里已经有了", playlist.name),
            Ok(count) => format!("已把 {count} 首歌曲加入「{}」", playlist.name),
            Err(error) => error,
        };
        cx.update(|cx| toast(cx, message));
    })
    .detach();
}

fn item(label: impl Into<SharedString>, action: impl Fn(&mut Window, &mut App) + 'static) -> PopupMenuItem {
    PopupMenuItem::new(label).on_click(move |_, window, cx| action(window, cx))
}

/// The menu for `songs`. `play` is what 播放 does here, when it isn't just playing these.
pub fn song_menu(
    menu: PopupMenu,
    songs: Vec<Song>,
    play_here: Option<dialogs::Answer>,
    window: &mut Window,
    cx: &mut Context<PopupMenu>,
) -> PopupMenu {
    let Some(first) = songs.first().cloned() else { return menu };
    let songs = Rc::new(songs);
    let one = songs.len() == 1;
    let liked = songs.iter().all(|song| is_liked(song, cx));
    let with = |action: fn(Vec<Song>, &mut App)| {
        let songs = songs.clone();
        move |_: &mut Window, cx: &mut App| action(songs.to_vec(), cx)
    };
    let mut menu = menu
        .min_w(px(200.))
        .item(match play_here {
            Some(play_here) => item("播放", move |window, cx| play_here(window, cx)),
            None => item("播放", with(|songs, cx| play(songs, Some(0), false, cx))),
        })
        .item(item("下一首播放", with(|songs, cx| queue(songs, true, cx))))
        .item(item("加入播放队列", with(|songs, cx| queue(songs, false, cx))))
        .separator();
    if songs.iter().any(fits_playlist) {
        let adding = songs.clone();
        menu = menu.submenu("加入歌单", window, cx, move |menu, _, cx| {
            let new = adding.clone();
            let menu = menu
                .item(item("新建歌单…", move |window, cx| {
                    dialogs::new_playlist(new.iter().filter(|song| fits_playlist(song)).cloned().collect(), window, cx)
                }))
                .separator()
                .scrollable(true)
                .max_h(px(420.));
            app(cx).library.read(cx).playlists().into_iter().fold(menu, |menu, playlist| {
                let songs = adding.clone();
                menu.item(item(playlist.name.clone(), move |_, cx| add_to_playlist(playlist.clone(), &songs, cx)))
            })
        });
    }
    let liking = songs.clone();
    menu = menu.item(item(if liked { "取消喜欢" } else { "喜欢" }, move |_, cx| set_liked(&liking, !liked, cx)));
    if one && first.netease.is_none() {
        let library = app(cx).library.read(cx);
        let is_book = library.is_audiobook_episode(&first);
        let album = first.album_group_id();
        let artist = first.artist_names()[0].to_string();
        menu = menu.separator();
        if is_book {
            let book = first.audiobook_group_id();
            menu = menu.item(item("转到有声书", move |_, cx| navigate(Route::Audiobook(book.clone()), cx)));
        } else {
            if library.album(&album).is_some() {
                menu = menu.item(item("转到专辑", move |_, cx| navigate(Route::Album(album.clone()), cx)));
            }
            if library.artists().iter().any(|known| known.name == artist) {
                menu = menu.item(item("转到艺人", move |_, cx| navigate(Route::Artist(artist.clone()), cx)));
            }
        }
    }
    menu
}

pub fn playlist_menu(menu: PopupMenu, playlist: MusicPlaylist) -> PopupMenu {
    let (rename, delete, play_all) = (playlist.clone(), playlist.clone(), playlist);
    menu.item(item("播放", move |_, cx| play_playlist(play_all.id.clone(), false, cx)))
        .separator()
        .item(item("重命名…", move |window, cx| dialogs::rename_playlist(rename.clone(), window, cx)))
        .item(item("删除…", move |window, cx| dialogs::delete_playlist(delete.clone(), window, cx)).danger())
}

pub fn play_playlist(id: String, shuffled: bool, cx: &mut App) {
    let loading = app(cx).library.clone().update(cx, |library, cx| library.playlist_entries(id, cx));
    cx.spawn(async move |cx| {
        let songs = loading.await;
        cx.update(|cx| match songs {
            Ok(songs) => {
                let songs: Vec<Song> = songs.into_iter().filter(|song| song.is_audio()).collect();
                if songs.is_empty() { toast(cx, "歌单还没有曲目") } else { play(songs, None, shuffled, cx) }
            }
            Err(error) => toast(cx, error),
        });
    })
    .detach();
}

/// Songs on their way to a playlist or the queue, dragged from a list.
#[derive(Clone)]
pub struct DraggedSongs(pub Rc<Vec<Song>>);

impl Render for DraggedSongs {
    fn render(&mut self, _: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let p = super::theme::palette(cx);
        let text = match self.0.as_slice() {
            [song] => song.name.clone(),
            songs => format!("{} 首歌曲", songs.len()),
        };
        div()
            .ml(px(12.))
            .mt(px(12.))
            .px(px(12.))
            .py(px(6.))
            .max_w(px(260.))
            .truncate()
            .rounded(px(4.))
            .border_1()
            .border_color(p.control_stroke)
            .bg(p.flyout)
            .text_color(p.text)
            .text_size(px(13.))
            .shadow_md()
            .child(text)
    }
}
