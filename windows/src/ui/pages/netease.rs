//! NetEase Cloud Music: signing in by QR code, then 每日推荐, 私人雷达 and 我喜欢的.

use super::header;
use crate::netease::client::LoginStatus;
use crate::netease::models::NeteaseSource;
use crate::state::app;
use crate::state::netease::QrLogin;
use crate::ui::icons::{self, icon};
use crate::ui::menus::play;
use crate::ui::root::{Route, navigate};
use crate::ui::song_table::SongTable;
use crate::ui::theme::palette;
use crate::ui::widgets::{Pressable, empty_state, icon_button, loading, spinner, subtitle, text_button};
use gpui_kit::prelude::*;
use gpui_kit::*;

pub struct NeteasePage {
    source: NeteaseSource,
    table: Entity<SongTable>,
    login: Option<Entity<QrLogin>>,
    _subscription: Subscription,
    _login: Option<Subscription>,
}

impl NeteasePage {
    pub fn new(source: NeteaseSource, cx: &mut Context<Self>) -> Self {
        let netease = app(cx).netease.clone();
        let mut page = Self {
            source,
            table: cx.new(|cx| SongTable::new(Vec::new(), cx)),
            login: None,
            _subscription: cx.observe(&netease, |this, _, cx| this.update(cx)),
            _login: None,
        };
        if netease.read(cx).is_signed_in() {
            netease.update(cx, |netease, cx| {
                netease.load_all_if_needed(cx);
                if netease.profile().is_none() || netease.source(NeteaseSource::Likes).loaded {
                    netease.load_profile(cx);
                }
            });
        }
        page.update(cx);
        page
    }

    fn update(&mut self, cx: &mut Context<Self>) {
        let netease = app(cx).netease.read(cx);
        let signed_in = netease.is_signed_in();
        let list = netease.list(self.source);
        if signed_in {
            (self.login, self._login) = (None, None);
        } else if self.login.is_none() {
            let login = cx.new(QrLogin::new);
            self._login = Some(cx.observe(&login, |_, _, cx| cx.notify()));
            self.login = Some(login);
        }
        self.table.update(cx, |table, cx| {
            table.set_marks(list.unavailable, list.from_library);
            if **table.songs() != list.songs { table.set_songs(list.songs, cx) } else { cx.notify() }
        });
        cx.notify();
    }

    fn sign_in(&self, login: &Entity<QrLogin>, cx: &mut Context<Self>) -> AnyElement {
        let p = palette(cx);
        let state = login.read(cx);
        let expired = state.status == Some(LoginStatus::Expired);
        let message = state.error.clone().unwrap_or_else(|| match &state.status {
            None => "正在生成二维码".into(),
            Some(LoginStatus::WaitingForScan) => "等待扫码".into(),
            Some(LoginStatus::WaitingForConfirmation(name)) => {
                format!("{}，请在手机上确认登录", name.as_ref().map_or("已扫码".into(), |name| format!("{name} 已扫码")))
            }
            Some(LoginStatus::Expired) => "二维码已过期，请刷新".into(),
            Some(LoginStatus::SignedIn(_)) => "登录成功".into(),
        });
        let failed = state.error.is_some();
        let code = state.url.clone().filter(|_| !expired && !failed);
        let refresh = {
            let login = login.clone();
            let button = text_button("refresh", "刷新二维码").glyph(icons::REFRESH).on_click(move |_, _, cx| login.update(cx, |login, cx| login.restart(cx)));
            if failed || expired { button.accent() } else { button }
        };
        div()
            .flex()
            .flex_col()
            .size_full()
            .items_center()
            .justify_center()
            .gap(px(16.))
            .child(subtitle("登录云音乐"))
            .child(
                div()
                    .max_w(px(440.))
                    .text_center()
                    .line_height(px(22.))
                    .text_color(p.text_secondary)
                    .child("用手机上的网易云音乐「扫一扫」扫描二维码，登录后这里会显示你的每日推荐、私人雷达和「我喜欢的」。"),
            )
            .child(
                div().flex().items_center().justify_center().size(px(232.)).p(px(16.)).rounded(px(8.)).bg(white()).border_1().border_color(p.card_stroke).map(|frame| {
                    match code {
                        Some(url) => frame.child(qr_code(url)),
                        None if failed || expired => frame.child(icon(icons::WARNING, 48.).text_color(rgb(0xB0B0B0))),
                        None => frame.child(spinner(32., p.accent)),
                    }
                }),
            )
            .child(div().text_center().max_w(px(440.)).font_weight(FontWeight::SEMIBOLD).when(failed, |text| text.text_color(p.danger)).child(message))
            .children(state.note.clone().map(|note| div().text_size(px(12.)).text_color(p.text_secondary).child(note)))
            .child(refresh)
            .into_any_element()
    }
}

/// The QR code drawn module by module, black on the white box around it.
fn qr_code(content: String) -> impl IntoElement {
    let code = qrcode::QrCode::with_error_correction_level(content, qrcode::EcLevel::M).ok();
    canvas(
        |_, _, _| {},
        move |bounds, _, window, _| {
            let Some(code) = &code else { return };
            let modules = code.width();
            let cell = (f32::from(bounds.size.width) / modules as f32).floor().max(1.);
            let inset = (f32::from(bounds.size.width) - cell * modules as f32) / 2.;
            for (at, color) in code.to_colors().into_iter().enumerate() {
                if color == qrcode::Color::Dark {
                    let corner = bounds.origin + point(px(inset + cell * (at % modules) as f32), px(inset + cell * (at / modules) as f32));
                    window.paint_quad(gpui_kit::fill(Bounds::new(corner, size(px(cell), px(cell))), black()));
                }
            }
        },
    )
    .size_full()
}

impl Render for NeteasePage {
    fn render(&mut self, _: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        if let Some(login) = self.login.clone() {
            return div().size_full().child(self.sign_in(&login, cx));
        }
        let p = palette(cx);
        let netease = app(cx).netease.read(cx);
        let (state, name) = (netease.source(self.source), netease.nickname());
        let list = netease.list(self.source);
        let playable = list.playable();
        let (all, shuffled) = (playable.clone(), playable.clone());
        let source = self.source;
        let actions = div()
            .flex()
            .items_center()
            .gap(px(8.))
            .when(state.loading && !list.songs.is_empty(), |actions| actions.child(spinner(18., p.accent)))
            .child(icon_button("refresh", icons::REFRESH, "刷新").disabled(state.loading).on_click(|_, _, cx| app(cx).netease.clone().update(cx, |netease, cx| netease.refresh_all(cx))))
            .when(!playable.is_empty(), |actions| {
                actions
                    .child(text_button("play", "播放").glyph(icons::PLAY).accent().on_click(move |_, _, cx| play(all.clone(), Some(0), false, cx)))
                    .child(text_button("shuffle", "随机播放").glyph(icons::SHUFFLE).on_click(move |_, _, cx| play(shuffled.clone(), None, true, cx)))
            });
        let page = div()
            .flex()
            .flex_col()
            .size_full()
            .child(header(source.title(), Some(format!("{} · {name}", source.subtitle(list.songs.len()))), actions, cx))
            // The pane shows only one entry when it's narrow; these reach the other lists.
            .child(div().flex().flex_none().gap(px(4.)).px(px(20.)).pb(px(8.)).children(NeteaseSource::ALL.map(|other| {
                let selected = other == source;
                div()
                    .id(other.title())
                    .px(px(12.))
                    .h(px(32.))
                    .flex()
                    .flex_col()
                    .justify_center()
                    .rounded(px(4.))
                    .relative()
                    .pressable(other.title(), cx)
                    .when(!selected, |tab| tab.text_color(p.text_secondary))
                    .when(selected, |tab| {
                        tab.font_weight(FontWeight::SEMIBOLD)
                            .child(div().absolute().bottom_0().left(px(18.)).right(px(18.)).h(px(3.)).rounded(px(2.)).bg(p.accent))
                    })
                    .child(other.title())
                    .on_click(move |_, _, cx| navigate(Route::Netease(other), cx))
            })));
        if !list.songs.is_empty() {
            return page.child(self.table.clone());
        }
        if let Some(error) = state.error {
            let retry = text_button("retry", "重新加载").glyph(icons::REFRESH).on_click(move |_, _, cx| {
                app(cx).netease.clone().update(cx, |netease, cx| netease.refresh(source, cx))
            });
            return page.child(
                div().flex().flex_col().flex_1().items_center().justify_center().gap(px(16.)).child(div().max_w(px(460.)).text_center().text_color(p.text_secondary).child(error)).child(retry),
            );
        }
        if !state.loaded {
            return page.child(loading("正在加载…", cx));
        }
        page.child(empty_state(icons::HEART, if source == NeteaseSource::Likes { "还没有红心歌曲。" } else { "云音乐这次没有返回歌曲。" }, cx))
    }
}
