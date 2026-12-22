//! The window: Fluent surfaces and controls drawn with GPUI.

pub mod dialogs;
pub mod icons;
pub mod menus;
pub mod motion;
pub mod nav;
pub mod now_playing;
pub mod pages;
pub mod player_bar;
pub mod root;
pub mod song_table;
pub mod theme;
pub mod widgets;

pub use root::{Route, navigate};
