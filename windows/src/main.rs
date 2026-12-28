//! 私音 for Windows: a music client for Emby and fnOS Music, the counterpart of the iOS and Android
//! apps.

#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

extern crate gpui_kit as gpui;

mod data;
mod lyrics;
mod netease;
mod platform;
mod player;
mod state;
mod ui;

use data::storage::{self, WindowPlace};
use futures::StreamExt;
use futures::channel::mpsc::unbounded;
use gpui_kit::*;
use platform::window::{Change, Command, Request};
use state::{app, settings, update_settings};
use std::borrow::Cow;
use std::io::Write;
use std::sync::{Arc, LazyLock};
use std::time::Instant;

/// The marketing version, shared with the other platforms: 1.0.19 is 1.0 (19).
pub const VERSION: &str = concat!(env!("CARGO_PKG_VERSION_MAJOR"), ".", env!("CARGO_PKG_VERSION_MINOR"));

pub fn version_text() -> String {
    format!("{VERSION} ({})", env!("CARGO_PKG_VERSION_PATCH"))
}

pub fn app_icon() -> Arc<Image> {
    static ICON: LazyLock<Arc<Image>> =
        LazyLock::new(|| Arc::new(Image::from_bytes(ImageFormat::Png, include_bytes!("../assets/icon.png").to_vec())));
    ICON.clone()
}

/// The few drawings the component library asks for by name. The app's own icons come from the
/// font Windows ships.
struct Assets;

macro_rules! icons {
    ($($name:literal),* $(,)?) => {
        [$((concat!("icons/", $name, ".svg"), include_bytes!(concat!("../assets/icons/", $name, ".svg")) as &[u8])),*]
    };
}

impl AssetSource for Assets {
    fn load(&self, path: &str) -> gpui_kit::Result<Option<Cow<'static, [u8]>>> {
        let icons = icons!(
            "check", "chevron-down", "chevron-left", "chevron-right", "chevron-up", "circle-check", "circle-x", "close", "eye", "eye-off",
            "info", "loader", "loader-circle", "search", "triangle-alert", "x",
        );
        Ok(icons.into_iter().find(|(name, _)| *name == path).map(|(_, bytes)| Cow::Borrowed(bytes)))
    }

    fn list(&self, _: &str) -> gpui_kit::Result<Vec<SharedString>> {
        Ok(Vec::new())
    }
}

/// The log is a file beside the settings: a window has no console to print to. Each line starts with
/// the seconds since the app did.
fn start_log(started: Instant) {
    let file = std::fs::File::create(storage::path("privsong.log"));
    let mut log = env_logger::Builder::new();
    log.format(move |line, record| {
        writeln!(line, "{:9.3} {} {}: {}", started.elapsed().as_secs_f32(), record.level(), record.target(), record.args())
    });
    log.filter_level(log::LevelFilter::Warn).filter_module("privsong", log::LevelFilter::Info).parse_default_env();
    if let Ok(file) = file {
        log.target(env_logger::Target::Pipe(Box::new(file)));
    }
    log.init();
    std::panic::set_hook(Box::new(|panic| log::error!("{panic}\n{}", std::backtrace::Backtrace::force_capture())));
}

/// Where the window was last time, if a display still shows that place.
fn window_bounds(cx: &App) -> WindowBounds {
    let fresh = || WindowBounds::Windowed(Bounds::centered(None, size(px(1240.), px(800.)), cx));
    let Some(place) = settings(cx).window.clone() else { return fresh() };
    let bounds = Bounds::new(point(px(place.x), px(place.y)), size(px(place.width.max(560.)), px(place.height.max(480.))));
    let grip = bounds.origin + point(bounds.size.width / 2., px(20.));
    if !cx.displays().iter().any(|display| display.bounds().contains(&grip)) {
        return fresh();
    }
    if place.maximized { WindowBounds::Maximized(bounds) } else { WindowBounds::Windowed(bounds) }
}

fn remember_window(window: &Window, cx: &mut App) {
    let (bounds, maximized) = match window.window_bounds() {
        WindowBounds::Windowed(bounds) => (bounds, false),
        WindowBounds::Maximized(bounds) => (bounds, true),
        WindowBounds::Fullscreen(_) => return,
    };
    let place = WindowPlace {
        x: bounds.origin.x.into(),
        y: bounds.origin.y.into(),
        width: bounds.size.width.into(),
        height: bounds.size.height.into(),
        maximized,
    };
    if settings(cx).window.as_ref() != Some(&place) {
        update_settings(cx, |settings| settings.window = Some(place));
    }
}

/// Whether the window may close. While music plays it goes to the notification area instead.
fn should_close(window: &mut Window, cx: &mut App) -> bool {
    remember_window(window, cx);
    if !settings(cx).close_to_tray || !app(cx).player.read(cx).is_playing() {
        return true;
    }
    let first = !settings(cx).tray_hint_shown;
    platform::window::request(Request::Shell(Change::Hide { hint: first }));
    if first {
        update_settings(cx, |settings| settings.tray_hint_shown = true);
    }
    false
}

fn open_window(cx: &mut App) {
    let options = WindowOptions {
        window_bounds: Some(window_bounds(cx)),
        titlebar: Some(TitlebarOptions { title: Some("私音".into()), appears_transparent: true, traffic_light_position: None }),
        window_background: if platform::window::has_mica() { WindowBackgroundAppearance::MicaBackdrop } else { WindowBackgroundAppearance::Opaque },
        window_min_size: Some(size(px(560.), px(480.))),
        ..Default::default()
    };
    let (sender, mut requests) = unbounded();
    let opened = gpui_kit::open_window(options, cx, move |window, cx| {
        platform::window::attach(window, sender, cx);
        window.on_window_should_close(cx, should_close);
        // The component library paints its root; clear, Mica shows through.
        window.defer(cx, |window, cx| {
            gpui_kit::base::Root::update(window, cx, |root, _, cx| {
                root.style().background = Some(transparent_black().into());
                cx.notify();
            });
        });
        cx.new(|cx| ui::root::Root::new(window, cx))
    });
    cx.spawn(async move |cx| {
        if let Err(error) = opened.await {
            log::error!("no window: {error}");
            cx.update(|cx| cx.quit());
        }
    })
    .detach();
    cx.spawn(async move |cx| {
        while let Some(request) = requests.next().await {
            match request {
                Request::Shell(change) => platform::window::apply(change),
                Request::App(Command::Show) => platform::window::show(),
                Request::App(command) => cx.update(|cx| obey(command, cx)),
            }
        }
    })
    .detach();
}

fn obey(command: Command, cx: &mut App) {
    let player = app(cx).player.clone();
    match command {
        Command::Previous => player.update(cx, |player, cx| player.previous(cx)),
        Command::PlayPause => player.update(cx, |player, cx| player.toggle(cx)),
        Command::Next => player.update(cx, |player, cx| player.next(cx)),
        // Not from in here: see platform::window::show.
        Command::Show => {}
        Command::Quit => cx.quit(),
    }
}

fn main() {
    let started = Instant::now();
    if let Err(error) = storage::prepare() {
        platform::window::cannot_start(&format!(
            "私音打不开存放设置和缓存的文件夹：\n{}\n\n如果这里不能写入，请把 PrivSong.exe 移到可以写入的文件夹；如果文件正被别的程序占用，请稍后再打开。\n\n（{error}）",
            storage::root().display()
        ));
        return;
    }
    if !platform::instance::claim() {
        return;
    }
    start_log(started);
    gpui_kit::application().with_assets(Assets).run(move |cx| {
        gpui_kit::init(cx);
        gpui_kit::component::set_locale("zh-CN");
        ui::icons::init(cx);
        state::init(cx);
        ui::theme::apply(cx);
        ui::motion::apply(cx);
        ui::root::bind_keys(cx);
        ui::song_table::bind_keys(cx);
        cx.observe(&app(cx).player.clone(), |player, cx| {
            let player = player.read(cx);
            let song = player.current().map(|song| format!("{} - {}", song.name, song.artist_line()));
            platform::window::request(Request::Shell(Change::Playing { playing: player.is_playing(), song }));
        })
        .detach();
        // 「VIP 歌曲用 Emby 音源」 matches against the library as it refreshes.
        let netease = app(cx).netease.clone();
        cx.subscribe(&app(cx).library.clone(), move |_, event, cx| {
            if matches!(event, state::library::LibraryEvent::SongsChanged) {
                netease.update(cx, |netease, cx| netease.library_changed(cx));
            }
        })
        .detach();
        cx.on_app_quit(|cx| {
            platform::window::detach();
            state::shut_down(cx);
            async {}
        })
        .detach();
        open_window(cx);
        log::info!("私音 {} ready in {} ms", version_text(), started.elapsed().as_millis());
    });
}
