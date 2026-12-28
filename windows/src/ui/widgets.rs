//! Small Fluent pieces the pages are put together from.

use super::icons::{self, icon};
use super::motion;
use super::theme::palette;
use super::root::{Route, navigate};
use crate::data::models::Song;
use crate::state::app;
use gpui_kit::component::tooltip::Tooltip;
use gpui_kit::prelude::*;
use gpui_kit::*;

type OnClick = Box<dyn Fn(&ClickEvent, &mut Window, &mut App)>;

/// Page titles, section titles, and the small print: WinUI's type ramp.
pub fn title(text: impl Into<SharedString>) -> Div {
    div().text_size(px(28.)).line_height(px(36.)).font_weight(FontWeight::SEMIBOLD).child(text.into())
}

pub fn subtitle(text: impl Into<SharedString>) -> Div {
    div().text_size(px(20.)).line_height(px(28.)).font_weight(FontWeight::SEMIBOLD).child(text.into())
}

pub fn caption(text: impl Into<SharedString>, cx: &App) -> Div {
    div().text_size(px(12.)).line_height(px(16.)).text_color(palette(cx).text_secondary).child(text.into())
}

/// Hover, press and keyboard focus, the same on everything that can be clicked.
pub trait Pressable: Styled + InteractiveElement + StatefulInteractiveElement + Sized {
    fn pressable(self, label: impl Into<SharedString>, cx: &App) -> Self {
        let p = palette(cx);
        self.pressable_as(label, p.hover, p.pressed, cx)
    }

    /// With colours of its own. A style can be set only once, so this comes instead of `pressable`.
    fn pressable_as(self, label: impl Into<SharedString>, hover: Hsla, pressed: Hsla, cx: &App) -> Self {
        self.focus_line(cx).role(Role::Button).aria_label(label).hover(move |style| style.bg(hover)).active(move |style| style.bg(pressed))
    }

    /// Over the player page's cover.
    fn pressable_on_cover(self, label: impl Into<SharedString>, cx: &App) -> Self {
        self.pressable_as(label, white().opacity(0.12), white().opacity(0.07), cx)
    }

    fn focus_line(self, cx: &App) -> Self {
        let p = palette(cx);
        self.focusable().tab_index(0).focus_visible(move |style| {
            style.shadow(vec![BoxShadow {
                color: p.text,
                offset: point(px(0.), px(0.)),
                blur_radius: px(0.),
                spread_radius: px(2.),
                // Inside: an outer one is a filled shape, and would show through a clear button.
                inset: true,
            }])
        })
    }
}

impl<T: Styled + InteractiveElement + StatefulInteractiveElement> Pressable for T {}

#[derive(IntoElement)]
pub struct IconButton {
    id: ElementId,
    glyph: char,
    label: SharedString,
    size: f32,
    glyph_size: f32,
    color: Option<Hsla>,
    /// Over a cover, where the theme's own colours wouldn't show.
    on_cover: bool,
    disabled: bool,
    on_click: Option<OnClick>,
}

pub fn icon_button(id: impl Into<ElementId>, glyph: char, label: impl Into<SharedString>) -> IconButton {
    IconButton {
        id: id.into(),
        glyph,
        label: label.into(),
        size: 36.,
        glyph_size: 16.,
        color: None,
        on_cover: false,
        disabled: false,
        on_click: None,
    }
}

impl IconButton {
    pub fn sized(mut self, size: f32, glyph_size: f32) -> Self {
        (self.size, self.glyph_size) = (size, glyph_size);
        self
    }

    pub fn color(mut self, color: Hsla) -> Self {
        self.color = Some(color);
        self
    }

    pub fn on_cover(mut self, on_cover: bool) -> Self {
        self.on_cover = on_cover;
        self
    }

    pub fn disabled(mut self, disabled: bool) -> Self {
        self.disabled = disabled;
        self
    }

    pub fn on_click(mut self, handler: impl Fn(&ClickEvent, &mut Window, &mut App) + 'static) -> Self {
        self.on_click = Some(Box::new(handler));
        self
    }
}

impl RenderOnce for IconButton {
    fn render(self, _: &mut Window, cx: &mut App) -> impl IntoElement {
        let p = palette(cx);
        let plain = if self.on_cover { white() } else { p.text };
        let color = if self.disabled { plain.opacity(0.36) } else { self.color.unwrap_or(plain) };
        let label = self.label.clone();
        div()
            .id(self.id)
            .flex()
            .flex_none()
            .items_center()
            .justify_center()
            .size(px(self.size))
            .rounded(px(4.))
            .text_color(color)
            .child(icon(self.glyph, self.glyph_size))
            .when(!self.disabled, |button| {
                let button = if self.on_cover { button.pressable_on_cover(self.label, cx) } else { button.pressable(self.label, cx) };
                let button = button.tooltip(move |window, cx| Tooltip::new(label.clone()).build(window, cx));
                button.when_some(self.on_click, |button, handler| {
                    button.on_click(move |event, window, cx| {
                        cx.stop_propagation();
                        handler(event, window, cx);
                    })
                })
            })
    }
}

#[derive(IntoElement)]
pub struct TextButton {
    id: ElementId,
    glyph: Option<char>,
    label: SharedString,
    accent: bool,
    disabled: bool,
    on_click: Option<OnClick>,
}

/// A standard button; `.accent()` for the one that matters most.
pub fn text_button(id: impl Into<ElementId>, label: impl Into<SharedString>) -> TextButton {
    TextButton { id: id.into(), glyph: None, label: label.into(), accent: false, disabled: false, on_click: None }
}

impl TextButton {
    pub fn glyph(mut self, glyph: char) -> Self {
        self.glyph = Some(glyph);
        self
    }

    pub fn accent(mut self) -> Self {
        self.accent = true;
        self
    }

    pub fn disabled(mut self, disabled: bool) -> Self {
        self.disabled = disabled;
        self
    }

    pub fn on_click(mut self, handler: impl Fn(&ClickEvent, &mut Window, &mut App) + 'static) -> Self {
        self.on_click = Some(Box::new(handler));
        self
    }
}

impl RenderOnce for TextButton {
    fn render(self, _: &mut Window, cx: &mut App) -> impl IntoElement {
        let p = palette(cx);
        let (fill, over, down, color, stroke) = if self.accent {
            (p.accent, p.accent_hover, p.accent_pressed, p.on_accent, transparent_black())
        } else {
            (p.control, p.control_hover, p.pressed, p.text, p.control_stroke)
        };
        div()
            .id(self.id)
            .flex()
            .flex_none()
            .items_center()
            .justify_center()
            .gap(px(8.))
            .h(px(32.))
            .px(px(12.))
            .rounded(px(4.))
            .border_1()
            .border_color(stroke)
            .bg(fill)
            .text_color(color)
            .text_size(px(14.))
            .whitespace_nowrap()
            .when_some(self.glyph, |button, glyph| button.child(icon(glyph, 14.)))
            .child(self.label.clone())
            .map(|button| {
                if self.disabled {
                    return button.opacity(0.4);
                }
                button.pressable_as(self.label, over, down, cx).when_some(
                    self.on_click,
                    |button, handler| button.on_click(handler),
                )
            })
    }
}

/// A cover, or a quiet glyph while it loads and when there is none.
#[derive(IntoElement)]
pub struct Cover {
    url: Option<String>,
    size: f32,
    radius: f32,
    glyph: char,
}

pub fn cover(url: Option<String>, size: f32) -> Cover {
    Cover { url, size, radius: 4., glyph: icons::SONG }
}

/// The pixel sizes covers are fetched at. A few fixed ones, so the same file serves many places.
pub fn cover_pixels(size: f32, scale: f32) -> u32 {
    let wanted = (size * scale).ceil() as u32;
    [96, 192, 360, 720].into_iter().find(|pixels| wanted <= *pixels).unwrap_or(1080)
}

impl Cover {
    pub fn radius(mut self, radius: f32) -> Self {
        self.radius = radius;
        self
    }

    pub fn circle(mut self) -> Self {
        self.radius = self.size / 2.;
        self
    }

    pub fn glyph(mut self, glyph: char) -> Self {
        self.glyph = glyph;
        self
    }
}

impl RenderOnce for Cover {
    fn render(self, window: &mut Window, cx: &mut App) -> impl IntoElement {
        let p = palette(cx);
        let pixels = cover_pixels(self.size, window.scale_factor());
        let view = window.current_view();
        let image = self.url.and_then(|url| {
            app(cx).artwork.clone().update(cx, |artwork, cx| Some((artwork.get(&url, pixels, view, cx)?, artwork.arrived(&url, pixels)?)))
        });
        let frame = div().flex().flex_none().size(px(self.size)).rounded(px(self.radius)).overflow_hidden();
        match image {
            Some((image, since)) => {
                let shown = motion::arriving(since, motion::QUICK, window, cx);
                let image = div().size_full().opacity(shown).child(img(image).size_full().object_fit(ObjectFit::Cover).rounded(px(self.radius)));
                frame.when(shown < 1., |frame| frame.bg(p.hover)).child(image)
            }
            None => frame
                .items_center()
                .justify_center()
                .bg(p.hover)
                .text_color(p.text_tertiary)
                .child(icon(self.glyph, (self.size * 0.36).clamp(12., 64.))),
        }
    }
}

/// A song's artists, each leading to their page if the library has one.
pub fn artist_links(id: &'static str, song: &Song, cx: &App) -> Stateful<Div> {
    let library = app(cx).library.read(cx);
    let (mut text, mut ranges, mut known) = (String::new(), Vec::new(), Vec::new());
    for name in song.artist_names() {
        if !text.is_empty() {
            text += ", ";
        }
        let start = text.len();
        text += name;
        if library.artists().iter().any(|artist| artist.name == name) {
            ranges.push(start..text.len());
            known.push(name.to_string());
        }
    }
    let leads = !known.is_empty();
    let names = InteractiveText::new("names", StyledText::new(text)).on_click(ranges, move |at, _, cx| navigate(Route::Artist(known[at].clone()), cx));
    div().id(id).min_w_0().truncate().when(leads, |line| line.hover(|style| style.underline())).child(names)
}

/// Something to say where a list would be.
pub fn empty_state(glyph: char, message: impl Into<SharedString>, cx: &App) -> Div {
    let p = palette(cx);
    div()
        .flex()
        .flex_col()
        .flex_1()
        .size_full()
        .min_h(px(200.))
        .items_center()
        .justify_center()
        .gap(px(12.))
        .text_color(p.text_secondary)
        .child(icon(glyph, 40.).text_color(p.text_tertiary))
        .child(div().max_w(px(460.)).text_center().child(message.into()))
}

pub fn loading(message: impl Into<SharedString>, cx: &App) -> Div {
    let p = palette(cx);
    div()
        .flex()
        .flex_col()
        .flex_1()
        .size_full()
        .min_h(px(200.))
        .items_center()
        .justify_center()
        .gap(px(12.))
        .text_color(p.text_secondary)
        .child(spinner(28., p.accent))
        .child(message.into())
}

/// The progress ring: a dot trail going round.
pub fn spinner(size: f32, color: Hsla) -> impl IntoElement {
    div().size(px(size)).flex_none().relative().with_animation(
        "spinner",
        Animation::new(std::time::Duration::from_millis(1100)).repeat().with_max_fps(30.),
        move |ring, progress| {
            ring.children((0..8).map(|at| {
                let angle = (progress + at as f32 / 8.) * std::f32::consts::TAU;
                let (dot, radius) = (size / 7., size / 2. - size / 10.);
                div()
                    .absolute()
                    .size(px(dot))
                    .rounded_full()
                    .bg(color.opacity(0.15 + 0.85 * at as f32 / 7.))
                    .left(px(size / 2. - dot / 2. + radius * angle.sin()))
                    .top(px(size / 2. - dot / 2. - radius * angle.cos()))
            }))
        },
    )
}

/// A small outlined tag such as 「EMBY」, 「飞牛」 or 「试听」.
pub fn tag(text: impl Into<SharedString>, color: Hsla) -> Div {
    div()
        .flex_none()
        .px(px(4.))
        .rounded(px(3.))
        .border_1()
        .border_color(color.opacity(0.6))
        .text_color(color)
        .text_size(px(10.))
        .line_height(px(14.))
        .child(text.into())
}

pub fn divider(cx: &App) -> Div {
    div().h(px(1.)).w_full().flex_none().bg(palette(cx).divider)
}
