//! The transport at the bottom of the window: what plays, the controls, and the volume. The same
//! bar serves the player page, in white over the cover.

use super::icons::{self};
use super::menus::{is_liked, set_liked, song_menu};
use super::motion;
use super::now_playing::Panel;
use super::root::{PLAYER_BAR_HEIGHT, Route, navigate, open_now_playing};
use super::theme::{Palette, on_cover, palette};
use super::widgets::{Pressable, artist_links, cover, cover_pixels, icon_button, spinner, tag};
use crate::data::models::clock_text;
use crate::player::queue::RepeatMode;
use crate::state::{app, settings};
use gpui_kit::component::menu::{ContextMenuExt, DropdownMenu, PopupMenu, PopupMenuItem};
use gpui_kit::component::popover::Popover;
use gpui_kit::component::slider::{Slider, SliderEvent, SliderState, SliderValue};
use gpui_kit::component::tooltip::Tooltip;
use gpui_kit::component::{Sizable, button::Button, button::ButtonVariants};
use gpui_kit::prelude::*;
use gpui_kit::*;
use std::time::Instant;

const SLEEP_CHOICES: [(&str, u64); 8] =
    [("15 分钟", 15), ("30 分钟", 30), ("45 分钟", 45), ("1 小时", 60), ("2 小时", 120), ("4 小时", 240), ("6 小时", 360), ("8 小时", 480)];

/// How much fits next to the transport.
#[derive(Clone, Copy, PartialEq, PartialOrd)]
enum Room {
    /// Below 700 px: the volume in a flyout, the rest in a menu.
    Narrow,
    /// The volume in a flyout.
    Medium,
    /// Everything in its place.
    Wide,
}

impl Room {
    fn of(width: f32) -> Self {
        if width < 700. { Self::Narrow } else if width < 820. { Self::Medium } else { Self::Wide }
    }
}

/// The part of the bar that moves with the song, on its own so little is redrawn each tick.
struct SeekBar {
    slider: Entity<SliderState>,
    /// Where the thumb is held.
    dragging: Option<f32>,
    immersive: bool,
    narrow: bool,
    _subscriptions: [Subscription; 2],
}

const SEEK_STEPS: f32 = 10_000.;

impl SeekBar {
    fn new(immersive: bool, window: &mut Window, cx: &mut Context<Self>) -> Self {
        let clock = app(cx).player.read(cx).clock.clone();
        let slider = cx.new(|_| SliderState::new().min(0.).max(SEEK_STEPS).step(1.));
        let subscriptions = [
            cx.observe_in(&clock, window, |this, _, window, cx| {
                this.follow(window, cx);
                cx.notify();
            }),
            cx.subscribe(&slider, |this, _, event, cx| match event {
                SliderEvent::Change(value) => {
                    this.dragging = Some(value.end());
                    cx.notify();
                }
                SliderEvent::Release(value) => {
                    this.dragging = None;
                    let player = app(cx).player.clone();
                    let duration = player.read(cx).clock.read(cx).duration_ms;
                    let target = (value.end() as f64 / SEEK_STEPS as f64 * duration as f64) as i64;
                    player.update(cx, |player, cx| player.seek(target, cx));
                    cx.notify();
                }
            }),
        ];
        let mut this = Self { slider, dragging: None, immersive, narrow: false, _subscriptions: subscriptions };
        this.follow(window, cx);
        this
    }

    /// Puts the thumb where the song is, unless it's held. Not while drawing: that can happen
    /// between a press and its release, and would undo the press.
    fn follow(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        if self.dragging.is_some() {
            return;
        }
        let clock = app(cx).player.read(cx).clock.read(cx);
        let value = (clock.position_ms as f64 / clock.duration_ms.max(1) as f64 * SEEK_STEPS as f64) as f32;
        set_slider(&self.slider, value, window, cx);
    }
}

/// Moves a slider that isn't being used, when it's a step or more away.
fn set_slider(slider: &Entity<SliderState>, value: f32, window: &mut Window, cx: &mut App) {
    slider.update(cx, |slider, cx| {
        if (slider.value().end() - value).abs() >= 1. {
            slider.set_value(SliderValue::Single(value), window, cx);
        }
    });
}

impl Render for SeekBar {
    fn render(&mut self, _: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let p = palette(cx);
        let clock = app(cx).player.read(cx).clock.read(cx);
        let (position, duration) = (clock.position_ms, clock.duration_ms.max(1));
        let shown = match self.dragging {
            Some(held) => (held as f64 / SEEK_STEPS as f64 * duration as f64) as i64,
            None => position,
        };
        let (text, fill) = if self.immersive { (on_cover(0.7), white()) } else { (p.text_secondary, p.accent) };
        let time = |text_of: String| div().w(px(if self.narrow { 40. } else { 52. })).flex_none().text_size(px(12.)).text_color(text).child(text_of);
        div()
            .flex()
            .items_center()
            .w_full()
            .gap(px(if self.narrow { 4. } else { 8. }))
            .child(time(clock_text(shown)).text_right())
            .child(div().flex_1().min_w_0().child(Slider::new(&self.slider).horizontal().bg(fill).accessibility_label("播放进度")))
            .child(time(format!("-{}", clock_text(duration - shown))))
    }
}

fn shown_volume(cx: &App) -> f32 {
    if settings(cx).muted { 0. } else { settings(cx).volume * 100. }
}

pub struct PlayerBar {
    seek: Entity<SeekBar>,
    volume: Entity<SliderState>,
    /// On the player page, over the cover.
    immersive: bool,
    _subscriptions: Vec<Subscription>,
}

impl PlayerBar {
    pub fn new(immersive: bool, window: &mut Window, cx: &mut Context<Self>) -> Self {
        let state = app(cx).clone();
        let volume = cx.new(|cx| SliderState::new().min(0.).max(100.).step(1.).default_value(shown_volume(cx)));
        let subscriptions = vec![
            cx.observe_in(&state.player, window, |this, _, window, cx| {
                this.follow_volume(window, cx);
                cx.notify();
            }),
            cx.observe(&state.netease, |_, _, cx| cx.notify()),
            cx.observe(&state.library, |_, _, cx| cx.notify()),
            cx.subscribe(&volume, |_, _, event, cx| {
                let (SliderEvent::Change(value) | SliderEvent::Release(value)) = event;
                let volume = value.end() / 100.;
                app(cx).player.clone().update(cx, |player, cx| player.set_volume(volume, cx));
            }),
        ];
        Self { seek: cx.new(|cx| SeekBar::new(immersive, window, cx)), volume, immersive, _subscriptions: subscriptions }
    }

    /// The keys, the wheel and the mute button change the volume too.
    fn follow_volume(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        set_slider(&self.volume, shown_volume(cx), window, cx);
    }

    /// The cover, the names, and the heart.
    fn song(&self, room: Room, space: f32, p: Palette, window: &Window, cx: &mut Context<Self>) -> impl IntoElement {
        let immersive = self.immersive;
        let size = if room == Room::Narrow { 48. } else { 56. };
        // The names go before the transport would have to move aside. Pointing at the cover tells.
        let named = space - size - 2. * 12. - 36. >= 90.;
        let state = app(cx).clone();
        let player = state.player.read(cx);
        let Some(song) = player.current().cloned() else { return div().into_any_element() };
        let failed = player.failed;
        let liked = is_liked(&song, cx);
        let trial = state.netease.read(cx).is_trial(&song.id);
        let url = state.library.read(cx).image_url(&song, cover_pixels(size, window.scale_factor()));
        let (text, detail) = if immersive { (white(), on_cover(0.7)) } else { (p.text, p.text_secondary) };
        let (heart, menu) = (song.clone(), song.clone());
        let album = song.netease.is_none().then(|| song.album_group_id());
        let about = match (failed, named) {
            (_, true) => "打开播放页 (Ctrl+L)".to_string(),
            (true, false) => format!("{}：播放失败，点按播放重试", song.name),
            (false, false) => format!("{} - {}", song.name, song.artist_line()),
        };
        div()
            .id("now-playing")
            .flex()
            .items_center()
            .gap(px(12.))
            .size_full()
            .min_w_0()
            .child(
                div()
                    .id("open-player")
                    .relative()
                    .flex_none()
                    .rounded(px(4.))
                    .cursor_pointer()
                    .focus_line(cx)
                    .aria_label("打开播放页")
                    .tooltip(move |window, cx| Tooltip::new(about.clone()).build(window, cx))
                    .on_click(|_, _, cx| open_now_playing(None, cx))
                    .child(cover(url, size))
                    .when(failed && !named, |cover| {
                        let warning = icons::icon(icons::WARNING, 20.).text_color(white());
                        cover.child(div().absolute().inset_0().flex().items_center().justify_center().rounded(px(4.)).bg(black().opacity(0.55)).child(warning))
                    }),
            )
            .when(named, |line| line.child(
                div()
                    .flex()
                    .flex_col()
                    .min_w_0()
                    .child(
                        div()
                            .flex()
                            .items_center()
                            .gap(px(6.))
                            .min_w_0()
                            .child(
                                div()
                                    .id("song-name")
                                    .min_w_0()
                                    .truncate()
                                    .font_weight(FontWeight::SEMIBOLD)
                                    .text_color(text)
                                    .when_some(album, |name, album| {
                                        name.cursor_pointer().hover(|style| style.underline()).on_click(move |_, _, cx| navigate(Route::Album(album.clone()), cx))
                                    })
                                    .child(song.name.clone()),
                            )
                            .when(trial, |line| line.child(tag("试听", if immersive { white() } else { p.accent_text }))),
                    )
                    .child(if failed {
                        div().truncate().text_size(px(12.)).text_color(if immersive { white() } else { p.danger }).child("播放失败，点按播放重试").into_any_element()
                    } else {
                        artist_links("artist", &song, cx).text_size(px(12.)).text_color(detail).into_any_element()
                    }),
            ))
            .child(
                icon_button("like", if liked { icons::HEART_FILLED } else { icons::HEART }, if liked { "取消喜欢" } else { "喜欢" })
                    .on_cover(immersive)
                    .when(liked, |button| button.color(p.accent))
                    .on_click(move |_, _, cx| set_liked(std::slice::from_ref(&heart), !liked, cx)),
            )
            .context_menu(move |popup, window, cx| song_menu(popup, vec![menu.clone()], None, window, cx))
            .into_any_element()
    }

    fn transport(&self, p: Palette, cx: &mut Context<Self>) -> impl IntoElement {
        let immersive = self.immersive;
        let player = app(cx).player.read(cx);
        let (playing, buffering) = (player.is_playing(), player.buffering);
        let (shuffled, repeat) = (player.queue.is_shuffled(), player.queue.repeat);
        let active = if immersive { white() } else { p.accent_text };
        let idle = if immersive { on_cover(0.6) } else { p.text_secondary };
        let button = |id: &'static str, glyph: char, label: &'static str| icon_button(id, glyph, label).on_cover(immersive);
        // White on the cover, the accent elsewhere.
        let (disc, glyph) = if immersive { (white(), black()) } else { (p.accent, p.on_accent) };
        div()
            .flex()
            .items_center()
            .justify_center()
            .gap(px(8.))
            .child(
                button("shuffle", icons::SHUFFLE, if shuffled { "随机播放：开 (Ctrl+H)" } else { "随机播放：关 (Ctrl+H)" })
                    .color(if shuffled { active } else { idle })
                    .on_click(|_, _, cx| app(cx).player.clone().update(cx, |player, cx| player.toggle_shuffle(cx))),
            )
            .child(button("previous", icons::PREVIOUS, "上一首 (Ctrl+←)").on_click(|_, _, cx| app(cx).player.clone().update(cx, |player, cx| player.previous(cx))))
            .child(
                div()
                    .id("play")
                    .relative()
                    .flex()
                    .flex_none()
                    .items_center()
                    .justify_center()
                    .size(px(40.))
                    .rounded_full()
                    .bg(disc)
                    .text_color(glyph)
                    .focus_line(cx)
                    .role(Role::Button)
                    .aria_label(if playing { "暂停" } else { "播放" })
                    .hover(|style| style.opacity(0.9))
                    .active(|style| style.opacity(0.8))
                    .tooltip(move |window, cx| Tooltip::new(if playing { "暂停 (空格)" } else { "播放 (空格)" }).build(window, cx))
                    .on_click(|_, _, cx| app(cx).player.clone().update(cx, |player, cx| player.toggle(cx)))
                    .child(if buffering {
                        spinner(20., glyph).into_any_element()
                    } else {
                        icons::icon(if playing { icons::PAUSE } else { icons::PLAY }, 16.)
                            .with_animation(("play-glyph", playing as usize), Animation::new(motion::QUICK).with_easing(motion::settle), |glyph, shown| glyph.opacity(0.2 + 0.8 * shown))
                            .into_any_element()
                    }),
            )
            .child(button("next", icons::NEXT, "下一首 (Ctrl+→)").on_click(|_, _, cx| app(cx).player.clone().update(cx, |player, cx| player.next(cx))))
            .child(
                button("repeat", if repeat == RepeatMode::One { icons::REPEAT_ONE } else { icons::REPEAT_ALL }, repeat.title())
                    .color(if repeat == RepeatMode::None { idle } else { active })
                    .on_click(|_, _, cx| app(cx).player.clone().update(cx, |player, cx| player.cycle_repeat(cx))),
            )
    }

    /// The song's quality, the sleep timer, lyrics, the queue and the volume: as much as fits.
    fn extras(&self, room: Room, space: f32, p: Palette, window: &Window, cx: &mut Context<Self>) -> impl IntoElement {
        let immersive = self.immersive;
        let player = app(cx).player.read(cx);
        let song = player.current().cloned();
        let sleep = player.sleep;
        let quality = song.as_ref().map(|song| song.info_tags().join(" · ")).unwrap_or_default();
        let (plain, detail) = if immersive { (white(), on_cover(0.7)) } else { (p.text, p.text_tertiary) };
        let asleep_in = asleep_in(sleep);
        let sleep_label = asleep_in.map_or("睡眠定时".to_string(), |minutes| format!("睡眠定时：剩余 {minutes} 分钟"));
        let sleep_color = if sleep.is_none() || immersive { plain } else { p.accent_text };
        // Cut short it would say nothing, so it's there only when all of it fits. The player page
        // always shows it.
        let slider = if window.viewport_size().width >= px(1080.) { 104. } else { 72. };
        let buttons = 4. * 36. + 4. * 2. + slider + 12.;
        let whole = room == Room::Wide && !quality.is_empty() && text_width(&quality, 12., window) + 12. <= space - buttons;
        let row = div().flex().flex_none().items_center().justify_end().gap(px(2.));
        if room == Room::Narrow {
            return row.child(self.volume_flyout(plain, cx)).child(
                Button::new("more").ghost().small().size(px(36.)).tooltip("更多").child(icons::icon(icons::MORE, 16.).text_color(plain)).dropdown_menu_with_anchor(
                    Anchor::BottomRight,
                    move |menu, window, cx| {
                        menu.item(PopupMenuItem::new("歌词").on_click(|_, _, cx| open_now_playing(Some(Panel::Lyrics), cx)))
                            .item(PopupMenuItem::new("播放队列").on_click(|_, _, cx| open_now_playing(Some(Panel::Queue), cx)))
                            .submenu("睡眠定时", window, cx, move |menu, _, _| sleep_menu(menu, sleep))
                    },
                ),
            );
        }
        row.when(whole, |row| row.child(div().flex_none().pr(px(10.)).whitespace_nowrap().text_size(px(12.)).text_color(detail).child(quality)))
            .child(
                Button::new("sleep")
                    .ghost()
                    .small()
                    .size(px(36.))
                    .tooltip(sleep_label)
                    .child(icons::icon(icons::SLEEP, 16.).text_color(sleep_color))
                    .dropdown_menu_with_anchor(Anchor::BottomRight, move |menu, _, _| sleep_menu(menu, sleep)),
            )
            .child(icon_button("lyrics", icons::LYRICS, "歌词").on_cover(immersive).on_click(|_, _, cx| open_now_playing(Some(Panel::Lyrics), cx)))
            .child(icon_button("queue", icons::QUEUE, "播放队列").on_cover(immersive).on_click(|_, _, cx| open_now_playing(Some(Panel::Queue), cx)))
            .map(|row| {
                if room == Room::Medium {
                    return row.child(self.volume_flyout(plain, cx));
                }
                row.child(mute_button(immersive, cx)).child(
                    div()
                        .id("volume")
                        .w(px(slider + 12.))
                        .flex_none()
                        .px(px(6.))
                        .on_scroll(turn_volume)
                        .child(Slider::new(&self.volume).horizontal().bg(if immersive { white() } else { p.accent }).accessibility_label("音量")),
                )
            })
    }

    /// The volume behind a button, where its slider has no room.
    fn volume_flyout(&self, color: Hsla, cx: &App) -> impl IntoElement + use<> {
        let volume = self.volume.clone();
        div().id("volume-button").flex_none().on_scroll(turn_volume).child(
            Popover::new("volume-flyout")
                .anchor(Anchor::BottomRight)
                // Clear of the bar.
                .offset(px(32.))
                .trigger(Button::new("volume").ghost().small().size(px(36.)).tooltip("音量").child(icons::icon(volume_glyph(cx), 16.).text_color(color)))
                .content(move |_, _, cx| {
                    let p = palette(cx);
                    div()
                        .flex()
                        .items_center()
                        .gap(px(8.))
                        .w(px(232.))
                        .text_color(p.text)
                        .child(mute_button(false, cx))
                        .child(div().flex_1().min_w_0().child(Slider::new(&volume).horizontal().bg(p.accent).accessibility_label("音量")))
                        .child(div().w(px(28.)).flex_none().text_right().text_size(px(12.)).child(format!("{:.0}", shown_volume(cx))))
                }),
        )
    }
}

fn text_width(text: &str, size: f32, window: &Window) -> f32 {
    let style = window.text_style();
    let run = TextRun { len: text.len(), font: style.font(), color: style.color, background_color: None, underline: None, strikethrough: None };
    f32::from(window.text_system().shape_line(text.to_string().into(), px(size), &[run], None).width)
}

fn volume_glyph(cx: &App) -> char {
    let (volume, muted) = (settings(cx).volume, settings(cx).muted);
    if muted || volume == 0. { icons::MUTE } else { icons::VOLUME[(volume * 3.).ceil().min(3.) as usize] }
}

fn mute_button(immersive: bool, cx: &App) -> impl IntoElement + use<> {
    icon_button("mute", volume_glyph(cx), if settings(cx).muted { "取消静音 (Ctrl+M)" } else { "静音 (Ctrl+M)" })
        .on_cover(immersive)
        .on_click(|_, _, cx| app(cx).player.clone().update(cx, |player, cx| player.toggle_mute(cx)))
}

/// The wheel turns the volume, as over the one in the taskbar.
fn turn_volume(event: &ScrollEvent, _: &mut Window, cx: &mut App) {
    let up = event.delta.pixel_delta(px(20.)).y > px(0.);
    cx.stop_propagation();
    let volume = settings(cx).volume + if up { 0.04 } else { -0.04 };
    app(cx).player.clone().update(cx, |player, cx| player.set_volume(volume, cx));
}

fn asleep_in(sleep: Option<(Instant, u64)>) -> Option<u64> {
    sleep.map(|(at, _)| at.saturating_duration_since(Instant::now()).as_secs().div_ceil(60))
}

fn sleep_menu(menu: PopupMenu, sleep: Option<(Instant, u64)>) -> PopupMenu {
    let choose = |minutes: Option<u64>| move |_: &ClickEvent, _: &mut Window, cx: &mut App| app(cx).player.clone().update(cx, |player, cx| player.set_sleep(minutes, cx));
    let menu = menu.min_w(px(180.)).label(asleep_in(sleep).map_or("睡眠定时".to_string(), |minutes| format!("剩余 {minutes} 分钟")));
    let menu = SLEEP_CHOICES.iter().fold(menu, |menu, (label, minutes)| {
        menu.item(PopupMenuItem::new(*label).checked(sleep.is_some_and(|(_, chosen)| chosen == *minutes)).on_click(choose(Some(*minutes))))
    });
    if sleep.is_some() { menu.separator().item(PopupMenuItem::new("关闭睡眠定时").on_click(choose(None))) } else { menu }
}

impl Render for PlayerBar {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let p = palette(cx);
        let width = f32::from(window.viewport_size().width);
        let room = Room::of(width);
        let narrow = room == Room::Narrow;
        let (edge, gap) = if narrow { (12., 12.) } else { (16., 16.) };
        self.seek.update(cx, |seek, _| seek.narrow = narrow);
        // Both sides are as wide as each other, whatever is in them, so the transport is in the
        // middle of the window.
        let free = width - 2. * (edge + gap);
        let middle = match room {
            Room::Narrow => (free * 0.46).clamp(232., 280.),
            Room::Medium => 270.,
            Room::Wide => (free * 0.4).min(640.).min(free - 2. * 236.),
        };
        let side = (free - middle) / 2.;
        div()
            .flex()
            .flex_none()
            .items_center()
            .h(px(PLAYER_BAR_HEIGHT))
            .w_full()
            .px(px(edge))
            .gap(px(gap))
            .child(div().flex_1().flex_basis(px(0.)).min_w_0().h_full().child(self.song(room, side, p, window, cx)))
            .child(div().flex().flex_col().flex_none().w(px(middle)).gap(px(4.)).child(self.transport(p, cx)).child(self.seek.clone()))
            .child(
                div()
                    .flex()
                    .flex_1()
                    .flex_basis(px(0.))
                    .min_w_0()
                    .items_center()
                    .justify_end()
                    .h_full()
                    .child(self.extras(room, side, p, window, cx)),
            )
    }
}
