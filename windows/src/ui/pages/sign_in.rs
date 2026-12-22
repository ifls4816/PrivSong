//! Connecting to an Emby server.

use crate::state::{app, settings};
use crate::ui::theme::palette;
use crate::ui::widgets::{caption, title};
use gpui_kit::component::button::{Button, ButtonVariants};
use gpui_kit::component::input::{Input, InputEvent, InputState};
use gpui_kit::component::{Disableable, Sizable};
use gpui_kit::prelude::*;
use gpui_kit::*;

pub struct SignIn {
    server: Entity<InputState>,
    username: Entity<InputState>,
    password: Entity<InputState>,
    busy: bool,
    error: Option<String>,
    task: Option<Task<()>>,
    _subscriptions: Vec<Subscription>,
}

impl SignIn {
    pub fn new(window: &mut Window, cx: &mut Context<Self>) -> Self {
        let (server, username) = (settings(cx).server_url.clone(), settings(cx).username.clone());
        let server = cx.new(|cx| InputState::new(window, cx).placeholder("https://music.example.com").default_value(server));
        let username = cx.new(|cx| InputState::new(window, cx).placeholder("Emby 用户名").default_value(username));
        let password = cx.new(|cx| InputState::new(window, cx).placeholder("密码").masked(true));
        let subscriptions = [&server, &username, &password]
            .into_iter()
            .map(|input| {
                cx.subscribe_in(input, window, |this: &mut Self, input, event, window, cx| match event {
                    InputEvent::Change => cx.notify(),
                    // Enter goes to the next box, and signs in from the last.
                    InputEvent::PressEnter { .. } if *input == this.server => this.username.update(cx, |input, cx| input.focus(window, cx)),
                    InputEvent::PressEnter { .. } if *input == this.username => this.password.update(cx, |input, cx| input.focus(window, cx)),
                    InputEvent::PressEnter { .. } => this.submit(window, cx),
                    _ => {}
                })
            })
            .collect();
        Self { server, username, password, busy: false, error: None, task: None, _subscriptions: subscriptions }
    }

    fn is_complete(&self, cx: &App) -> bool {
        !self.server.read(cx).value().trim().is_empty() && !self.username.read(cx).value().trim().is_empty()
    }

    fn submit(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        if self.busy || !self.is_complete(cx) {
            return;
        }
        self.busy = true;
        self.error = None;
        let text = |input: &Entity<InputState>| input.read(cx).value().to_string();
        let (server, username, password) = (text(&self.server), text(&self.username).trim().to_string(), text(&self.password));
        let signing_in = app(cx).library.clone().update(cx, |library, cx| library.sign_in(server, username, password, cx));
        self.task = Some(cx.spawn_in(window, async move |this, cx| {
            let result = signing_in.await;
            let _ = this.update_in(cx, |this, window, cx| {
                this.busy = false;
                match result {
                    Ok(()) => this.password.update(cx, |input, cx| input.set_value("", window, cx)),
                    Err(error) => this.error = Some(error),
                }
                cx.notify();
            });
        }));
        cx.notify();
    }
}

impl Render for SignIn {
    fn render(&mut self, _: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let p = palette(cx);
        let field = |label: &'static str, input: Input| div().flex().flex_col().gap(px(6.)).child(label).child(input.large().disabled(self.busy).aria_label(label));
        div().id("sign-in").flex().flex_1().min_h_0().items_center().justify_center().overflow_y_scroll().child(
            div()
                .flex()
                .flex_col()
                .gap(px(16.))
                .w(px(420.))
                .p(px(32.))
                .rounded(px(8.))
                .border_1()
                .border_color(p.card_stroke)
                .bg(p.card)
                .child(img(crate::app_icon()).size(px(56.)).rounded(px(12.)))
                .child(div().flex().flex_col().gap(px(4.)).child(title("连接 Emby")).child(div().text_color(p.text_secondary).child("登录你的 Emby 服务器以浏览和播放音乐")))
                .child(field("服务器", Input::new(&self.server)))
                .child(field("用户", Input::new(&self.username)))
                .child(field("密码", Input::new(&self.password).mask_toggle()))
                .when_some(self.error.clone(), |form, error| form.child(div().text_color(p.danger).child(error)))
                .child(
                    Button::new("sign-in")
                        .primary()
                        .w_full()
                        .h(px(36.))
                        .label(if self.busy { "正在登录…" } else { "登录" })
                        .loading(self.busy)
                        .disabled(self.busy || !self.is_complete(cx))
                        .on_click(cx.listener(|this, _, window, cx| this.submit(window, cx))),
                )
                .child(caption("地址默认使用 HTTPS。局域网内只支持 HTTP 的服务器请输入完整的 http:// 地址（HTTP 会以明文发送登录信息）。", cx).line_height(px(18.))),
        )
    }
}
