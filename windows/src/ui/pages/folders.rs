//! The server's folders, for libraries kept by folder rather than by tag.

use super::header;
use crate::data::models::{EmbyAudioItem, Song};
use crate::state::app;
use crate::ui::icons::{self, icon};
use crate::ui::menus::play;
use crate::ui::root::{Route, navigate};
use crate::ui::song_table::SongTable;
use crate::ui::theme::palette;
use crate::ui::widgets::{Pressable, empty_state, loading, text_button};
use gpui_kit::component::scroll::ScrollableElement;
use gpui_kit::prelude::*;
use gpui_kit::*;
use std::sync::Arc;

pub struct Folder {
    folder: Option<(String, String)>,
    folders: Vec<Song>,
    table: Entity<SongTable>,
    loading: bool,
    error: Option<String>,
    scroll: ScrollHandle,
    _subscription: Subscription,
}

impl Folder {
    pub fn new(folder: Option<(String, String)>, cx: &mut Context<Self>) -> Self {
        let table = cx.new(|cx| SongTable::new(Vec::new(), cx));
        let subscription = cx.observe(&table, |_, _, cx| cx.notify());
        let mut page =
            Self { folder, folders: Vec::new(), table, loading: true, error: None, scroll: ScrollHandle::new(), _subscription: subscription };
        page.fetch(cx);
        page
    }

    fn fetch(&mut self, cx: &mut Context<Self>) {
        self.loading = true;
        self.error = None;
        let parent = self.folder.as_ref().map(|(id, _)| id.clone());
        let library = app(cx).library.clone();
        let request = library.update(cx, |library, cx| {
            library.request(cx, move |client, session| match parent {
                Some(id) => client.folder_children(session, &id),
                None => {
                    let views = client.views(session)?.into_iter().filter(|view| view.is_music_library());
                    Ok(views.map(|view| Arc::new(EmbyAudioItem { id: view.id, name: view.name, is_folder: Some(true), ..Default::default() })).collect())
                }
            })
        });
        cx.spawn(async move |this, cx| {
            let children = request.await;
            let _ = this.update(cx, |this, cx| {
                this.loading = false;
                match children {
                    Ok(children) => {
                        let (folders, songs) = children.into_iter().partition(|item| item.is_folder == Some(true));
                        this.folders = folders;
                        this.table.update(cx, |table, cx| table.set_songs(songs, cx));
                    }
                    Err(error) => this.error = Some(error),
                }
                cx.notify();
            });
        })
        .detach();
        cx.notify();
    }
}

impl Render for Folder {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let p = palette(cx);
        let songs = self.table.read(cx).songs().clone();
        let name = self.folder.as_ref().map_or("文件夹".to_string(), |(_, name)| name.clone());
        let all = songs.clone();
        let actions = div().when(!songs.is_empty(), |actions| {
            actions.child(text_button("play", "播放本目录").glyph(icons::PLAY).accent().on_click(move |_, _, cx| play(all.to_vec(), Some(0), false, cx)))
        });
        let mut counts = Vec::new();
        if !self.folders.is_empty() {
            counts.push(format!("{} 个文件夹", self.folders.len()));
        }
        if !songs.is_empty() {
            counts.push(format!("{} 首", songs.len()));
        }
        let page = div().flex().flex_col().size_full().child(header(name, (!counts.is_empty()).then(|| counts.join(" · ")), actions, cx));
        if self.loading {
            return page.child(loading("正在载入文件夹…", cx));
        }
        if let Some(error) = &self.error {
            let retry = text_button("retry", "重试").glyph(icons::REFRESH).on_click(cx.listener(|this, _, _, cx| this.fetch(cx)));
            return page.child(div().flex().flex_col().gap(px(12.)).px(px(24.)).child(div().text_color(p.danger).child(error.clone())).child(div().flex().child(retry)));
        }
        if self.folders.is_empty() && songs.is_empty() {
            return page.child(empty_state(icons::FOLDER, "这个目录里没有歌曲或子文件夹", cx));
        }
        // With songs below, the folders keep to the top part of the page.
        let limit = if songs.is_empty() { window.viewport_size().height } else { window.viewport_size().height * 0.3 };
        page.when(!self.folders.is_empty(), |page| {
            page.child(
                div()
                    .id("folders")
                    .flex_none()
                    .max_h(limit)
                    .when(songs.is_empty(), |list| list.flex_1().min_h_0())
                    .overflow_y_scroll()
                    .track_scroll(&self.scroll)
                    .vertical_scrollbar(&self.scroll)
                    .px(px(12.))
                    .pb(px(12.))
                    .children(self.folders.iter().enumerate().map(|(at, folder)| {
                        let route = Route::Folder(Some((folder.id.clone(), folder.name.clone())));
                        div()
                            .id(at)
                            .flex()
                            .items_center()
                            .gap(px(14.))
                            .h(px(40.))
                            .px(px(12.))
                            .rounded(px(4.))
                            .pressable(folder.name.clone(), cx)
                            .child(icon(icons::FOLDER, 18.).text_color(p.accent_text))
                            .child(div().flex_1().min_w_0().truncate().child(folder.name.clone()))
                            .child(icon(icons::CHEVRON_RIGHT, 10.).text_color(p.text_tertiary))
                            .on_click(move |_, _, cx| navigate(route.clone(), cx))
                    })),
            )
        })
        .when(!songs.is_empty(), |page| page.child(self.table.clone()))
    }
}
