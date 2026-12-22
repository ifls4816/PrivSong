//! Fluent's colours, light and dark, with the app's red as the accent. The values are WinUI's own
//! resource brushes, meant to sit on Mica: most are a little black or white, mostly transparent.

use crate::data::storage::ThemeChoice;
use crate::state::settings;
use gpui_kit::component::{Theme, ThemeMode};
use gpui_kit::*;

#[derive(Clone, Copy)]
pub struct Palette {
    pub dark: bool,
    pub accent: Hsla,
    pub accent_hover: Hsla,
    pub accent_pressed: Hsla,
    /// The accent as text or an icon on the page: brighter in the dark, deeper on white.
    pub accent_text: Hsla,
    pub on_accent: Hsla,
    pub text: Hsla,
    pub text_secondary: Hsla,
    pub text_tertiary: Hsla,
    pub text_disabled: Hsla,
    /// The page's surface, over Mica.
    pub layer: Hsla,
    pub card: Hsla,
    pub card_hover: Hsla,
    pub card_stroke: Hsla,
    pub divider: Hsla,
    pub hover: Hsla,
    pub pressed: Hsla,
    pub control: Hsla,
    pub control_hover: Hsla,
    pub control_stroke: Hsla,
    /// Menus, dialogs and tooltips, which are opaque.
    pub flyout: Hsla,
    /// Behind everything where there is no Mica.
    pub base: Hsla,
    pub danger: Hsla,
}

impl Global for Palette {}

pub fn palette(cx: &App) -> Palette {
    *cx.global::<Palette>()
}

fn argb(value: u32) -> Hsla {
    rgba(value.rotate_left(8)).into()
}

impl Palette {
    pub fn light() -> Self {
        Self {
            dark: false,
            accent: argb(0xFFF0162A),
            accent_hover: argb(0xE6F0162A),
            accent_pressed: argb(0xCCF0162A),
            accent_text: argb(0xFFC50F1F),
            on_accent: argb(0xFFFFFFFF),
            text: argb(0xE4000000),
            text_secondary: argb(0x9E000000),
            text_tertiary: argb(0x72000000),
            text_disabled: argb(0x5C000000),
            layer: argb(0x80FFFFFF),
            card: argb(0xB3FFFFFF),
            card_hover: argb(0x80F9F9F9),
            card_stroke: argb(0x0F000000),
            divider: argb(0x0F000000),
            hover: argb(0x09000000),
            pressed: argb(0x06000000),
            control: argb(0xB3FFFFFF),
            control_hover: argb(0x80F9F9F9),
            control_stroke: argb(0x16000000),
            flyout: argb(0xFFF9F9F9),
            base: argb(0xFFF3F3F3),
            danger: argb(0xFFC42B1C),
        }
    }

    pub fn dark() -> Self {
        Self {
            dark: true,
            accent: argb(0xFFFF1C2E),
            accent_hover: argb(0xE6FF1C2E),
            accent_pressed: argb(0xCCFF1C2E),
            accent_text: argb(0xFFFF6B78),
            on_accent: argb(0xFFFFFFFF),
            text: argb(0xFFFFFFFF),
            text_secondary: argb(0xC5FFFFFF),
            text_tertiary: argb(0x87FFFFFF),
            text_disabled: argb(0x5DFFFFFF),
            layer: argb(0x4C3A3A3A),
            card: argb(0x0DFFFFFF),
            card_hover: argb(0x15FFFFFF),
            card_stroke: argb(0x19000000),
            divider: argb(0x15FFFFFF),
            hover: argb(0x0FFFFFFF),
            pressed: argb(0x0AFFFFFF),
            control: argb(0x0FFFFFFF),
            control_hover: argb(0x15FFFFFF),
            control_stroke: argb(0x18FFFFFF),
            flyout: argb(0xFF2C2C2C),
            base: argb(0xFF202020),
            danger: argb(0xFFFF99A4),
        }
    }
}

/// White over the player page's cover, whatever the theme.
pub fn on_cover(opacity: f32) -> Hsla {
    white().opacity(opacity)
}

pub fn is_dark(cx: &App) -> bool {
    match settings(cx).theme {
        ThemeChoice::Light => false,
        ThemeChoice::Dark => true,
        ThemeChoice::System => matches!(cx.window_appearance(), WindowAppearance::Dark | WindowAppearance::VibrantDark),
    }
}

/// Applies the chosen theme to this app's own views and to the component library's.
pub fn apply(cx: &mut App) {
    let p = if is_dark(cx) { Palette::dark() } else { Palette::light() };
    cx.set_global(p);
    Theme::change(if p.dark { ThemeMode::Dark } else { ThemeMode::Light }, None, cx);
    Theme::update(cx, |theme| {
        // What the components measure in; their text comes out at Fluent's 14 px.
        theme.font_size = px(16.);
        // Clear of the buttons at the top right, and of the player bar.
        theme.notification.placement = Anchor::BottomCenter;
        theme.notification.margins.bottom = px(super::root::PLAYER_BAR_HEIGHT + 16.);
        theme.radius = px(4.);
        theme.radius_lg = px(8.);
        let c = &mut theme.colors;
        let opaque_control = if p.dark { argb(0xFF373737) } else { argb(0xFFFFFFFF) };
        c.background = p.flyout;
        c.foreground = p.text;
        c.muted = p.hover;
        c.muted_foreground = p.text_secondary;
        c.border = p.control_stroke;
        c.window_border = p.control_stroke;
        c.input = p.control_stroke;
        c.ring = p.accent;
        c.caret = p.text;
        c.selection = p.accent.opacity(0.4);
        c.primary = p.accent;
        c.primary_hover = p.accent_hover;
        c.primary_active = p.accent_pressed;
        c.primary_foreground = p.on_accent;
        c.button_primary = p.accent;
        c.button_primary_hover = p.accent_hover;
        c.button_primary_active = p.accent_pressed;
        c.button_primary_foreground = p.on_accent;
        c.secondary = opaque_control;
        c.secondary_hover = p.control_hover;
        c.secondary_active = p.pressed;
        c.secondary_foreground = p.text;
        c.accent = p.hover;
        c.accent_foreground = p.text;
        c.popover = p.flyout;
        c.popover_foreground = p.text;
        c.danger = p.danger;
        c.slider_bar = p.accent;
        c.slider_thumb = white();
        c.switch = p.text_disabled;
        c.switch_thumb = white();
        c.scrollbar = transparent_black();
        c.scrollbar_thumb = p.text_disabled;
        c.scrollbar_thumb_hover = p.text_tertiary;
        c.overlay = black().opacity(0.3);
        c.link = p.accent_text;
    });
    cx.refresh_windows();
}
