//! Dialogs: a name for a playlist, and questions that need a yes.

use super::theme::palette;
use crate::data::models::{MusicPlaylist, Song};
use crate::state::{app, toast};
use crate::ui::{Route, navigate};
use gpui_kit::component::button::ButtonVariants;
use gpui_kit::component::input::{Input, InputEvent, InputState};
use gpui_kit::component::{Disableable, WindowExt, button::Button};
use gpui_kit::prelude::*;
use gpui_kit::*;
use std::rc::Rc;

pub type Answer = Rc<dyn Fn(&mut Window, &mut App)>;

/// A question with two answers, the one that does something first, as Windows orders them. Enter
/// gives it; Escape and the close button give the other.
pub struct Question {
    pub title: SharedString,
    pub message: SharedString,
    pub yes: SharedString,
    pub no: SharedString,
}

pub fn ask(question: Question, window: &mut Window, cx: &mut App, yes: impl Fn(&mut Window, &mut App) + 'static, no: impl Fn(&mut Window, &mut App) + 'static) {
    let (yes, no): (Answer, Answer) = (Rc::new(yes), Rc::new(no));
    window.open_dialog(cx, move |dialog, _, _| {
        let (on_yes, on_no, enter, escape) = (yes.clone(), no.clone(), yes.clone(), no.clone());
        dialog
            .title(question.title.clone())
            .w(px(440.))
            .child(div().line_height(px(22.)).child(question.message.clone()))
            .child(
                div()
                    .flex()
                    .justify_end()
                    .gap(px(8.))
                    .pt(px(16.))
                    .child(Button::new("yes").primary().min_w(px(112.)).label(question.yes.clone()).on_click(move |_, window, cx| {
                        window.close_dialog(cx);
                        on_yes(window, cx);
                    }))
                    .child(Button::new("no").min_w(px(112.)).label(question.no.clone()).on_click(move |_, window, cx| {
                        window.close_dialog(cx);
                        on_no(window, cx);
                    })),
            )
            .on_ok(move |_, window, cx| {
                enter(window, cx);
                true
            })
            .on_cancel(move |_, window, cx| {
                escape(window, cx);
                true
            })
    });
}

/// Asks before `confirmed` runs.
pub fn confirm(
    title: impl Into<SharedString>,
    message: impl Into<SharedString>,
    action: impl Into<SharedString>,
    window: &mut Window,
    cx: &mut App,
    confirmed: impl Fn(&mut Window, &mut App) + 'static,
) {
    let question = Question { title: title.into(), message: message.into(), yes: action.into(), no: "取消".into() };
    ask(question, window, cx, confirmed, |_, _| {});
}

type Save = Rc<dyn Fn(String, &mut Window, &mut App) -> Task<Result<(), String>>>;

/// The name being typed. The dialog stays open, saying why, when the server turns it down.
struct NameForm {
    input: Entity<InputState>,
    initial: String,
    saving: bool,
    error: Option<String>,
    save: Save,
    task: Option<Task<()>>,
    _changes: Subscription,
}

impl NameForm {
    fn new(initial: String, save: Save, window: &mut Window, cx: &mut Context<Self>) -> Self {
        let input = cx.new(|cx| InputState::new(window, cx).placeholder("名称").default_value(initial.clone()));
        let changes = cx.subscribe_in(&input, window, |this, _, event, window, cx| match event {
            InputEvent::Change => {
                this.error = None;
                cx.notify();
            }
            InputEvent::PressEnter { .. } => this.submit(window, cx),
            _ => {}
        });
        Self { input, initial, saving: false, error: None, save, task: None, _changes: changes }
    }

    fn name(&self, cx: &App) -> String {
        let limit = app(cx).library.read(cx).capabilities().playlist_name;
        self.input.read(cx).value().trim().chars().take(limit).collect()
    }

    fn can_save(&self, cx: &App) -> bool {
        let name = self.name(cx);
        !self.saving && !name.is_empty() && name != self.initial
    }

    fn submit(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        if !self.can_save(cx) {
            return;
        }
        self.saving = true;
        let saving = (self.save)(self.name(cx), window, cx);
        self.task = Some(cx.spawn_in(window, async move |this, cx| {
            let result = saving.await;
            let _ = this.update_in(cx, |this, window, cx| {
                this.saving = false;
                match result {
                    Ok(()) => window.close_dialog(cx),
                    Err(error) => this.error = Some(error),
                }
                cx.notify();
            });
        }));
        cx.notify();
    }
}

impl Render for NameForm {
    fn render(&mut self, _: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        div()
            .flex()
            .flex_col()
            .gap(px(8.))
            .child(Input::new(&self.input).disabled(self.saving))
            .when_some(self.error.clone(), |form, error| {
                form.child(div().text_size(px(12.)).text_color(palette(cx).danger).child(error))
            })
            .child(
                div()
                    .flex()
                    .justify_end()
                    .gap(px(8.))
                    .pt(px(12.))
                    .child(
                        Button::new("save-name")
                            .primary()
                            .min_w(px(96.))
                            .label(if self.saving { "保存中…" } else { "保存" })
                            .disabled(!self.can_save(cx))
                            .on_click(cx.listener(|this, _, window, cx| this.submit(window, cx))),
                    )
                    .child(
                        Button::new("cancel-name").min_w(px(96.)).label("取消").disabled(self.saving).on_click(|_, window, cx| window.close_dialog(cx)),
                    ),
            )
    }
}

fn ask_name(title: &'static str, initial: String, window: &mut Window, cx: &mut App, save: Save) {
    let form = cx.new(|cx| NameForm::new(initial, save, window, cx));
    let first = std::cell::Cell::new(true);
    window.open_dialog(cx, move |dialog, window, cx| {
        if first.replace(false) {
            form.read(cx).input.clone().update(cx, |input, cx| input.focus(window, cx));
        }
        // Enter belongs to the form, which closes the dialog once the name is saved.
        dialog.title(title).w(px(400.)).child(form.clone()).on_ok(|_, _, _| false)
    });
}

/// A new playlist, holding `songs`. Without any it opens, ready to be filled.
pub fn new_playlist(songs: Vec<Song>, window: &mut Window, cx: &mut App) {
    let ids: Vec<String> = songs.iter().map(|song| song.id.clone()).collect();
    ask_name("新建歌单", String::new(), window, cx, Rc::new(move |name, _, cx| {
        let ids = ids.clone();
        let count = ids.len();
        let creating = app(cx).library.clone().update(cx, |library, cx| library.create_playlist(name, ids, cx));
        cx.spawn(async move |cx| {
            let (playlist, filled) = creating.await?;
            cx.update(|cx| {
                if !filled {
                    toast(cx, format!("「{}」已建好，但歌曲没有加进去", playlist.name));
                } else if count > 0 {
                    toast(cx, format!("已把 {count} 首歌曲加入「{}」", playlist.name));
                } else {
                    navigate(Route::Playlist(playlist.id), cx);
                }
            });
            Ok(())
        })
    }));
}

pub fn rename_playlist(playlist: MusicPlaylist, window: &mut Window, cx: &mut App) {
    ask_name("重命名歌单", playlist.name, window, cx, Rc::new(move |name, _, cx| {
        let id = playlist.id.clone();
        app(cx).library.clone().update(cx, |library, cx| library.rename_playlist(id, name, cx))
    }));
}

pub fn delete_playlist(playlist: MusicPlaylist, window: &mut Window, cx: &mut App) {
    let source = app(cx).library.read(cx).source().in_text();
    let message = format!("将从{source}删除「{}」。歌单中的音频文件会保留。", playlist.name);
    confirm("删除歌单？", message, "删除", window, cx, move |_, cx| {
        let (id, name) = (playlist.id.clone(), playlist.name.clone());
        let deleting = app(cx).library.clone().update(cx, |library, cx| library.delete_playlist(id.clone(), cx));
        cx.spawn(async move |cx| {
            let result = deleting.await;
            cx.update(|cx| match result {
                Ok(()) => {
                    toast(cx, format!("已删除歌单「{name}」"));
                    super::root::leave(Route::Playlist(id), cx);
                }
                Err(error) => toast(cx, error),
            });
        })
        .detach();
    });
}
