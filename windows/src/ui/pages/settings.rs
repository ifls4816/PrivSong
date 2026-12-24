//! Settings, laid out as Windows' own: cards with what they set on the right.

use crate::data::models::PlaybackQuality;
use crate::data::storage::{self, CacheKind, ThemeChoice};
use crate::state::{app, settings, update_settings};
use crate::ui::dialogs::confirm;
use crate::ui::icons::{self, icon};
use crate::ui::root::{Route, navigate};
use crate::ui::motion;
use crate::ui::theme::{self, palette};
use crate::ui::widgets::{caption, spinner, text_button, title};
use crate::netease::models::NeteaseSource;
use gpui_kit::component::button::Button;
use gpui_kit::component::menu::{DropdownMenu, PopupMenuItem};
use gpui_kit::component::switch::Switch;
use gpui_kit::component::scroll::ScrollableElement;
use gpui_kit::prelude::*;
use gpui_kit::*;

pub struct SettingsPage {
    scroll: ScrollHandle,
    sizes: Option<[u64; 2]>,
    measuring: bool,
    _subscriptions: [Subscription; 4],
}

impl SettingsPage {
    pub fn new(_: &mut Window, cx: &mut Context<Self>) -> Self {
        let state = app(cx).clone();
        let page = cx.weak_entity();
        let subscriptions = [
            cx.observe(&state.library, |_, _, cx| cx.notify()),
            cx.observe(&state.netease, |_, _, cx| cx.notify()),
            cx.observe(&state.player, |_, _, cx| cx.notify()),
            crate::state::observe_settings(cx, move |cx| drop(page.update(cx, |_, cx| cx.notify()))),
        ];
        if state.netease.read(cx).is_signed_in() && state.netease.read(cx).profile().is_none() {
            state.netease.update(cx, |netease, cx| netease.load_profile(cx));
        }
        let mut page = Self { scroll: ScrollHandle::new(), sizes: None, measuring: false, _subscriptions: subscriptions };
        page.manage_cache(None, cx);
        page
    }

    fn manage_cache(&mut self, clear: Option<CacheKind>, cx: &mut Context<Self>) {
        if self.measuring { return; }
        let Some(file) = app(cx).library.read(cx).session.as_ref().map(crate::state::library::snapshot_file) else { return };
        self.measuring = true;
        cx.notify();
        cx.spawn(async move |this, cx| {
            let result = crate::data::http::run(move || storage::manage_cache(&file, clear)).await;
            let _ = this.update(cx, |this, cx| {
                this.measuring = false;
                this.sizes = result.ok();
                if this.sizes.is_none() {
                    crate::state::toast(cx, "缓存操作失败，请重试");
                } else if clear.is_some() {
                    crate::state::toast(cx, "清理完成");
                }
                cx.notify();
            });
        }).detach();
    }
}

fn section(name: &'static str) -> Div {
    div().pt(px(24.)).pb(px(8.)).font_weight(FontWeight::SEMIBOLD).child(name)
}

fn card(glyph: char, name: impl Into<SharedString>, detail: Option<String>, control: impl IntoElement, cx: &App) -> Div {
    let p = palette(cx);
    div()
        .flex()
        .items_center()
        .gap(px(20.))
        .min_h(px(68.))
        .px(px(20.))
        .py(px(12.))
        .mb(px(4.))
        .rounded(px(4.))
        .border_1()
        .border_color(p.card_stroke)
        .bg(p.card)
        .child(icon(glyph, 20.))
        .child(
            div()
                .flex()
                .flex_col()
                .flex_1()
                .min_w_0()
                .gap(px(2.))
                .child(name.into())
                .when_some(detail, |text, detail| text.child(caption(detail, cx).line_height(px(18.)))),
        )
        .child(div().flex().flex_none().items_center().gap(px(8.)).child(control))
}

/// A drop-down with one choice made.
fn choice<T: Copy + PartialEq + 'static>(
    id: &'static str,
    choices: Vec<(T, &'static str)>,
    current: T,
    choose: impl Fn(T, &mut Window, &mut App) + Clone + 'static,
) -> impl IntoElement {
    let label = choices.iter().find(|(value, _)| *value == current).map_or("", |(_, label)| *label);
    Button::new(id).label(label).dropdown_caret(true).min_w(px(168.)).dropdown_menu_with_anchor(Anchor::TopRight, move |menu, _, _| {
        choices.iter().fold(menu.min_w(px(168.)), |menu, (value, label)| {
            let (value, choose) = (*value, choose.clone());
            menu.item(PopupMenuItem::new(*label).checked(value == current).on_click(move |_, window, cx| choose(value, window, cx)))
        })
    })
}

impl Render for SettingsPage {
    fn render(&mut self, _: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let p = palette(cx);
        let state = app(cx).clone();
        let saved = settings(cx).clone();
        let library = state.library.read(cx);
        let session = library.session.clone();
        let refreshing = library.refreshing;
        let counts = format!(
            "{} 首歌曲 · {} 张专辑 · {} 位艺人 · {} 个歌单",
            library.songs().len(),
            library.albums().len(),
            library.artists().len(),
            library.snapshot().playlists.len(),
        );
        let refreshed = chrono::DateTime::from_timestamp_millis(library.snapshot().saved_at)
            .filter(|_| library.snapshot().saved_at > 0)
            .map(|time| time.with_timezone(&chrono::Local).format("上次刷新：%Y/%m/%d %H:%M").to_string());
        let problem = library.error.clone().map(|error| format!("刷新失败：{error}"));
        let player = state.player.read(cx);
        let (local, detecting) = (player.local_server.clone(), player.detecting);
        let network = match &local {
            _ if detecting => "正在检测…".to_string(),
            Some(address) => format!("局域网（{}）", address.trim_end_matches('/')),
            None => "外网".to_string(),
        };
        let netease = state.netease.read(cx);
        let (netease_in, profile, vip) = (netease.is_signed_in(), netease.profile().cloned(), netease.plays_vip_from_emby());
        let qualities: Vec<_> = PlaybackQuality::ALL.into_iter().map(|quality| (quality, quality.title())).collect();

        let account = card(
            icons::ARTIST,
            session.as_ref().map_or("未连接".to_string(), |session| session.username.clone()),
            session.as_ref().map(|session| session.server_url.clone()),
            text_button("sign-out", "断开连接").on_click(|_, window, cx| {
                confirm("断开连接？", "将退出当前 Emby 账号并停止播放。", "断开连接", window, cx, |_, cx| {
                    app(cx).library.clone().update(cx, |library, cx| library.sign_out(cx))
                })
            }),
            cx,
        );
        let refresh = card(
            icons::REFRESH,
            "资料库",
            Some([Some(counts), problem.or(refreshed)].into_iter().flatten().collect::<Vec<_>>().join("\n")),
            text_button("refresh", if refreshing { "正在刷新…" } else { "刷新资料库" })
                .disabled(refreshing)
                .on_click(|_, _, cx| app(cx).library.clone().update(cx, |library, cx| library.refresh(cx))),
            cx,
        );
        let cache = |index: usize, kind: CacheKind, id: &'static str, label: &'static str| {
            let page = cx.weak_entity();
            let bytes = self.sizes.map(|sizes| sizes[index]);
            let detail = bytes.map(|n| if n < 1024 { format!("{n} B") } else if n < 1_048_576 {
                format!("{:.1} KB", n as f64 / 1024.)
            } else { format!("{:.1} MB", n as f64 / 1_048_576.) });
            card(icons::FOLDER, label, detail, text_button(id, "清理")
                .disabled(self.measuring || bytes.unwrap_or(0) == 0)
                .on_click(move |_, window, cx| {
                    let page = page.clone();
                    confirm(format!("清理{label}？"), "缓存会按需重新下载。登录、队列、播放记录和有声书进度会保留。", "清理", window, cx, move |_, cx| {
                        let _ = page.update(cx, |page, cx| page.manage_cache(Some(kind), cx));
                    });
                }), cx)
        };
        let covers = cache(0, CacheKind::Artwork, "clear-covers", "封面缓存（所有账号）");
        let snapshot = cache(1, CacheKind::Library, "clear-snapshot", "资料库快照（当前账号）");
        let where_from = card(
            icons::HOME,
            "当前网络",
            Some(format!("{network}\n私音会试着连接 Emby 服务器报告的局域网地址。连得上，歌曲就直接从局域网播放；连不上就走登录时填写的地址。")),
            div()
                .flex()
                .items_center()
                .gap(px(12.))
                .when(detecting, |line| line.child(spinner(18., p.accent)))
                .child(text_button("detect", "重新检测").disabled(detecting).on_click(|_, _, cx| app(cx).player.clone().update(cx, |player, cx| player.detect_local_server(cx)))),
            cx,
        );
        let local_quality = card(
            icons::HOME,
            "局域网音质",
            None,
            choice("local-quality", qualities.clone(), saved.local_quality, |quality, _, cx| update_settings(cx, |settings| settings.local_quality = quality)),
            cx,
        );
        let quality = card(
            icons::CLOUD,
            "外网音质",
            Some("「无损」直接播放原始文件；Windows 不能解码的格式（如 APE、DSD）会自动转码为 AAC。".into()),
            choice("quality", qualities, saved.quality, |quality, _, cx| update_settings(cx, |settings| settings.quality = quality)),
            cx,
        );
        let look = card(
            '\u{E790}',
            "应用主题",
            None,
            choice(
                "theme",
                vec![(ThemeChoice::System, "跟随系统"), (ThemeChoice::Light, "浅色"), (ThemeChoice::Dark, "深色")],
                saved.theme,
                |choice, window, cx| {
                    update_settings(cx, |settings| settings.theme = choice);
                    theme::apply(cx);
                    crate::platform::window::follow_theme(window, cx);
                },
            ),
            cx,
        );
        let moving = card(
            '\u{E945}',
            "动画效果",
            Some("切换页面、打开播放页、换歌和歌词滚动时的过渡效果。".into()),
            Switch::new("animations").checked(saved.animations).color(p.accent).on_change(|on: &bool, _, cx| {
                let on = *on;
                update_settings(cx, |settings| settings.animations = on);
                motion::apply(cx);
            }),
            cx,
        );
        let tray = card(
            icons::MINIMIZE,
            "关闭窗口时继续播放",
            Some("正在播放时点关闭按钮，私音会留在任务栏右侧的通知区域继续播放；没有在播放时直接退出。".into()),
            Switch::new("tray").checked(saved.close_to_tray).color(p.accent).on_change(|on: &bool, _, cx| {
                let on = *on;
                update_settings(cx, |settings| settings.close_to_tray = on)
            }),
            cx,
        );
        div()
            .id("settings")
            .size_full()
            .overflow_y_scroll()
            .track_scroll(&self.scroll)
            .vertical_scrollbar(&self.scroll)
            .child(
                div()
                    .flex()
                    .flex_col()
                    .w_full()
                    .max_w(px(1000.))
                    .px(px(24.))
                    .pt(px(20.))
                    .pb(px(32.))
                    .child(title("设置"))
                    .child(section("连接"))
                    .child(account)
                    .child(refresh)
                    .child(section("缓存管理"))
                    .child(covers)
                    .child(snapshot)
                    .child(text_button("measure-cache", if self.measuring { "处理中…" } else { "刷新缓存大小" })
                        .disabled(self.measuring)
                        .on_click(cx.listener(|page, _, _, cx| page.manage_cache(None, cx))))
                    .child(section("播放"))
                    .child(where_from)
                    .child(local_quality)
                    .child(quality)
                    .child(section("云音乐"))
                    .map(|page| {
                        if !netease_in {
                            let sign_in = text_button("netease-in", "扫码登录").on_click(|_, _, cx| navigate(Route::Netease(NeteaseSource::Daily), cx));
                            return page.child(card(icons::CLOUD, "未登录", Some("登录后显示每日推荐、私人雷达和「我喜欢的」。".into()), sign_in, cx));
                        }
                        let (name, id) = profile.map_or(("云音乐用户".to_string(), None), |profile| (profile.nickname, Some(format!("ID {}", profile.user_id))));
                        let sign_out = text_button("netease-out", "退出云音乐").on_click(|_, window, cx| {
                            confirm("退出云音乐账号？", "会删除本机保存的云音乐登录信息。", "退出登录", window, cx, |_, cx| {
                                app(cx).netease.clone().update(cx, |netease, cx| netease.sign_out(cx))
                            })
                        });
                        let from_emby = Switch::new("vip").checked(vip).color(p.accent).on_change(|on: &bool, _, cx| {
                            let on = *on;
                            app(cx).netease.clone().update(cx, |netease, cx| netease.set_plays_vip_from_emby(on, cx))
                        });
                        page.child(card(icons::CLOUD, name, id, sign_out, cx)).child(card(
                            icons::SONG,
                            "VIP 歌曲用 Emby 音源",
                            Some("「我喜欢的」里的 VIP 歌曲改为播放 Emby 资料库中歌名和歌手相同的歌曲，并标上「EMBY」；资料库里没有的会置灰，不能播放。非 VIP 歌曲不受影响。".into()),
                            from_emby,
                            cx,
                        ))
                    })
                    .child(section("外观与窗口"))
                    .child(look)
                    .child(moving)
                    .child(tray)
                    .child(section("关于"))
                    .child(card(icons::SONG, "私音 Windows", Some(format!("版本 {}", crate::version_text())), div(), cx)),
            )
    }
}
