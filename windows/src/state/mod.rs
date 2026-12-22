//! The app's state: one entity per concern, reachable from every view through [`app`].

pub mod artwork;
pub mod library;
pub mod lyrics;
pub mod netease;
pub mod player;

use crate::data::storage::Settings;
use artwork::Artwork;
use gpui_kit::*;
use library::Library;
use lyrics::Lyrics;
use netease::Netease;
use player::Player;

#[derive(Clone)]
pub struct AppState {
    pub library: Entity<Library>,
    pub netease: Entity<Netease>,
    pub player: Entity<Player>,
    pub lyrics: Entity<Lyrics>,
    pub artwork: Entity<Artwork>,
    toasts: Entity<Toasts>,
}

impl Global for AppState {}

pub fn app(cx: &App) -> &AppState {
    cx.global::<AppState>()
}

struct SettingsStore(Settings);

impl Global for SettingsStore {}

pub fn settings(cx: &App) -> &Settings {
    &cx.global::<SettingsStore>().0
}

pub fn update_settings(cx: &mut App, change: impl FnOnce(&mut Settings)) {
    let store = cx.global_mut::<SettingsStore>();
    change(&mut store.0);
    store.0.save();
}

/// Runs `changed` whenever a setting is changed.
pub fn observe_settings(cx: &mut App, changed: impl FnMut(&mut App) + 'static) -> Subscription {
    cx.observe_global::<SettingsStore>(changed)
}

/// Short messages for the user. Views show them; anything can raise one.
pub struct Toasts;

pub struct Toast(pub String);

impl EventEmitter<Toast> for Toasts {}

pub fn toast(cx: &mut App, message: impl Into<String>) {
    let message = message.into();
    app(cx).toasts.clone().update(cx, |_, cx| cx.emit(Toast(message)));
}

pub fn toasts(cx: &App) -> Entity<Toasts> {
    app(cx).toasts.clone()
}

pub fn init(cx: &mut App) {
    cx.set_global(SettingsStore(Settings::load()));
    let library = cx.new(Library::new);
    let netease = cx.new(Netease::new);
    let artwork = cx.new(|_| Artwork::new());
    let lyrics = cx.new(|_| Lyrics::default());
    let toasts = cx.new(|_| Toasts);
    let player = cx.new(|cx| Player::new(library.clone(), netease.clone(), cx));
    cx.set_global(AppState { library: library.clone(), netease, player: player.clone(), lyrics, artwork, toasts });
    library.update(cx, |library, cx| library.start(cx));
    player.update(cx, |player, cx| player.account_changed(cx));
}

/// What the app must finish before the process ends.
pub fn shut_down(cx: &mut App) {
    app(cx).player.clone().update(cx, |player, cx| player.shut_down(cx));
    crate::data::storage::flush();
}
