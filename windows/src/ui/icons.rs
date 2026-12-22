//! Glyphs from the icon font Windows ships: Segoe Fluent Icons on 11, Segoe MDL2 Assets on 10.
//! Both keep the same shapes at the same code points.

use gpui_kit::*;
use std::sync::OnceLock;

pub const HOME: char = '\u{E80F}';
pub const SONG: char = '\u{E8D6}';
pub const ALBUM: char = '\u{E93C}';
pub const ARTIST: char = '\u{E77B}';
pub const BOOK: char = '\u{E82D}';
pub const FOLDER: char = '\u{E8B7}';
pub const PLAYLIST: char = '\u{E90B}';
pub const CLOUD: char = '\u{E753}';
pub const CALENDAR: char = '\u{E787}';
pub const RADAR: char = '\u{E704}';
pub const HISTORY: char = '\u{E81C}';
pub const SEARCH: char = '\u{E721}';
pub const SETTINGS: char = '\u{E713}';
pub const MENU: char = '\u{E700}';
pub const BACK: char = '\u{E72B}';
pub const PLAY: char = '\u{F5B0}';
pub const PAUSE: char = '\u{F8AE}';
pub const PREVIOUS: char = '\u{F8AC}';
pub const NEXT: char = '\u{F8AD}';
pub const SHUFFLE: char = '\u{E8B1}';
pub const REPEAT_ALL: char = '\u{E8EE}';
pub const REPEAT_ONE: char = '\u{E8ED}';
pub const HEART: char = '\u{EB51}';
pub const HEART_FILLED: char = '\u{EB52}';
pub const MORE: char = '\u{E712}';
pub const ADD: char = '\u{E710}';
pub const EDIT: char = '\u{E70F}';
pub const CLOSE: char = '\u{E711}';
pub const CHECK: char = '\u{E73E}';
pub const REFRESH: char = '\u{E72C}';
pub const CHEVRON_LEFT: char = '\u{E76B}';
pub const CHEVRON_RIGHT: char = '\u{E76C}';
pub const CHEVRON_DOWN: char = '\u{E70D}';
pub const CHEVRON_UP: char = '\u{E70E}';
pub const LYRICS: char = '\u{ED1E}';
pub const QUEUE: char = '\u{E8FD}';
pub const GRIPPER: char = '\u{E784}';
pub const SLEEP: char = '\u{E708}';
pub const MUTE: char = '\u{E74F}';
pub const VOLUME: [char; 4] = ['\u{E992}', '\u{E993}', '\u{E994}', '\u{E995}'];
pub const WARNING: char = '\u{E7BA}';
pub const MINIMIZE: char = '\u{E921}';
pub const MAXIMIZE: char = '\u{E922}';
pub const RESTORE: char = '\u{E923}';
pub const CLOSE_WINDOW: char = '\u{E8BB}';

static FAMILY: OnceLock<&'static str> = OnceLock::new();

pub fn init(cx: &App) {
    let fluent = cx.text_system().all_font_names().iter().any(|name| name == "Segoe Fluent Icons");
    let _ = FAMILY.set(if fluent { "Segoe Fluent Icons" } else { "Segoe MDL2 Assets" });
}

pub fn family() -> &'static str {
    FAMILY.get().unwrap_or(&"Segoe MDL2 Assets")
}

pub fn icon(glyph: char, size: f32) -> Div {
    div()
        .flex()
        .flex_none()
        .items_center()
        .justify_center()
        .size(px(size))
        .font_family(family())
        .font_weight(FontWeight::NORMAL)
        .text_size(px(size))
        .line_height(px(size))
        .child(SharedString::from(glyph.to_string()))
}
