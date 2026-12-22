//! The window as Windows sees it: Mica and its dark mode, play buttons under the taskbar
//! thumbnail, and an icon in the notification area while the window is closed but music plays.

use super::instance::SHOW_MESSAGE;
use crate::ui::theme::palette;
use futures::channel::mpsc::UnboundedSender;
use gpui_kit::{App, Window};
use raw_window_handle::{HasWindowHandle, RawWindowHandle};
use std::cell::RefCell;
use std::sync::{LazyLock, OnceLock};
use windows::Win32::Foundation::{COLORREF, HWND, LPARAM, LRESULT, POINT, RECT, WPARAM};
use windows::Win32::Graphics::Dwm::{DWMWA_USE_IMMERSIVE_DARK_MODE, DwmSetWindowAttribute};
use windows::Win32::Graphics::Gdi::*;
use windows::Win32::System::Com::{CLSCTX_INPROC_SERVER, CoCreateInstance};
use windows::Win32::System::LibraryLoader::GetModuleHandleW;
use windows::Win32::System::Registry::{HKEY, HKEY_CURRENT_USER, HKEY_LOCAL_MACHINE, RRF_RT_REG_DWORD, RRF_RT_REG_SZ, RegGetValueW};
use windows::Win32::UI::Controls::{LIM_SMALL, LoadIconMetric};
use windows::Win32::UI::Shell::*;
use windows::Win32::UI::WindowsAndMessaging::*;
use windows::core::{BOOL, HSTRING, PCWSTR, w};

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Command {
    Previous,
    PlayPause,
    Next,
    Show,
    Quit,
}

/// Everything asked of the app from outside its window, and of the shell from inside the app, goes
/// through one queue. Shell calls send messages back to the window while they run, so they're made
/// from the queue, when neither GPUI nor this module is in the middle of something.
pub enum Request {
    App(Command),
    Shell(Change),
}

pub enum Change {
    /// Hide the window and leave an icon in the notification area; `hint` explains it the first time.
    Hide { hint: bool },
    Playing { playing: bool, song: Option<String> },
    /// The taskbar button is new, at the start or after coming back from the notification area.
    ButtonCreated,
    /// Explorer restarted, and forgot the icons.
    TaskbarCreated,
}

const TRAY_MESSAGE: u32 = WM_APP + 0x51;
const TRAY_ID: u32 = 1;
/// Enter or space on the icon; the metadata leaves it out.
const NIN_KEYSELECT: u32 = NIN_SELECT | 1;
const BUTTON_BASE: u32 = 0x5100;
const COMMANDS: [Command; 5] = [Command::Previous, Command::PlayPause, Command::Next, Command::Show, Command::Quit];

struct Shell {
    hwnd: HWND,
    taskbar: Option<ITaskbarList3>,
    /// Previous, play, pause, next.
    icons: [HICON; 4],
    buttons_added: bool,
    playing: bool,
    song: Option<String>,
    in_tray: bool,
}

thread_local! {
    static SHELL: RefCell<Option<Shell>> = const { RefCell::new(None) };
}

static REQUESTS: OnceLock<UnboundedSender<Request>> = OnceLock::new();

static TASKBAR_CREATED: LazyLock<u32> = LazyLock::new(|| unsafe { RegisterWindowMessageW(w!("TaskbarCreated")) });
static BUTTON_CREATED: LazyLock<u32> = LazyLock::new(|| unsafe { RegisterWindowMessageW(w!("TaskbarButtonCreated")) });

fn registry_number(root: HKEY, key: PCWSTR, name: PCWSTR) -> Option<u32> {
    let (mut value, mut size) = (0u32, 4u32);
    let read = unsafe { RegGetValueW(root, key, name, RRF_RT_REG_DWORD, None, Some(&mut value as *mut u32 as _), Some(&mut size)) };
    read.is_ok().then_some(value)
}

/// Mica needs Windows 11 22H2. Elsewhere the window paints its own background, as it does for the
/// driver's screenshots, which are drawn without a desktop behind them.
pub fn has_mica() -> bool {
    static BUILD: LazyLock<u32> = LazyLock::new(|| {
        let mut text = [0u16; 16];
        let mut size = size_of_val(&text) as u32;
        let key = w!("SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion");
        let read = unsafe {
            RegGetValueW(HKEY_LOCAL_MACHINE, key, w!("CurrentBuildNumber"), RRF_RT_REG_SZ, None, Some(text.as_mut_ptr() as _), Some(&mut size))
        };
        if read.is_err() {
            return 0;
        }
        String::from_utf16_lossy(&text).trim_end_matches('\0').parse().unwrap_or(0)
    });
    !cfg!(feature = "driver") && *BUILD >= 22621
}

fn taskbar_is_light() -> bool {
    let key = w!("Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize");
    registry_number(HKEY_CURRENT_USER, key, w!("SystemUsesLightTheme")) == Some(1)
}

fn hwnd(window: &Window) -> Option<HWND> {
    match HasWindowHandle::window_handle(window).ok()?.as_raw() {
        RawWindowHandle::Win32(handle) => Some(HWND(handle.hwnd.get() as _)),
        _ => None,
    }
}

/// Hooks the window up to the shell. `requests` leads to `apply` and to the app.
pub fn attach(window: &Window, requests: UnboundedSender<Request>, cx: &App) {
    let Some(hwnd) = hwnd(window) else { return };
    let taskbar: Option<ITaskbarList3> = unsafe { CoCreateInstance(&TaskbarList, None, CLSCTX_INPROC_SERVER) }.ok();
    let taskbar = taskbar.filter(|taskbar| unsafe { taskbar.HrInit() }.is_ok());
    let color = if taskbar_is_light() { 0x1A } else { 0xFF };
    let icons = ['\u{F8AC}', '\u{F5B0}', '\u{F8AE}', '\u{F8AD}'].map(|glyph| glyph_icon(glyph, color));
    let _ = REQUESTS.set(requests);
    SHELL.set(Some(Shell { hwnd, taskbar, icons, buttons_added: false, playing: false, song: None, in_tray: false }));
    unsafe {
        let _ = SetWindowSubclass(hwnd, Some(on_message), 1, 0);
        // The show message comes from another process, maybe one running with fewer rights.
        let _ = ChangeWindowMessageFilterEx(hwnd, *SHOW_MESSAGE, MSGFLT_ALLOW, None);
        let _ = ChangeWindowMessageFilterEx(hwnd, *BUTTON_CREATED, MSGFLT_ALLOW, None);
        let _ = ChangeWindowMessageFilterEx(hwnd, WM_COMMAND, MSGFLT_ALLOW, None);
    }
    follow_theme(window, cx);
}

/// Mica is light or dark with the app's theme, which needn't be the system's.
pub fn follow_theme(window: &Window, cx: &App) {
    if let Some(hwnd) = hwnd(window) {
        let dark = BOOL::from(palette(cx).dark);
        let _ = unsafe { DwmSetWindowAttribute(hwnd, DWMWA_USE_IMMERSIVE_DARK_MODE, &dark as *const BOOL as _, size_of::<BOOL>() as u32) };
    }
}

/// Brings the window back, from the notification area or from behind others. Like `apply`, only for
/// the queue.
pub fn show() {
    let Some(hwnd) = SHELL.with_borrow(|shell| shell.as_ref().map(|shell| shell.hwnd)) else { return };
    unsafe {
        let _ = ShowWindow(hwnd, if IsIconic(hwnd).as_bool() { SW_RESTORE } else { SW_SHOW });
        let _ = SetForegroundWindow(hwnd);
    }
    detach();
}

/// Carries out what was asked of the shell. Call it from the queue, outside of any GPUI update.
pub fn apply(change: Change) {
    let hide = SHELL.with_borrow_mut(|shell| {
        let shell = shell.as_mut()?;
        match change {
            // Without the icon there would be no way back.
            Change::Hide { hint } => return shell.enter_tray(hint).then_some(shell.hwnd),
            Change::Playing { playing, song } => {
                if (shell.playing, &shell.song) != (playing, &song) {
                    shell.playing = playing;
                    shell.song = song;
                    shell.update_buttons();
                    if shell.in_tray {
                        let _ = unsafe { Shell_NotifyIconW(NIM_MODIFY, &shell.tray_icon()) };
                    }
                }
            }
            Change::ButtonCreated => {
                shell.buttons_added = false;
                shell.update_buttons();
            }
            Change::TaskbarCreated if shell.in_tray => {
                shell.enter_tray(false);
            }
            Change::TaskbarCreated => {}
        }
        None
    });
    if let Some(hwnd) = hide {
        let _ = unsafe { ShowWindow(hwnd, SW_HIDE) };
    }
}

/// For what goes wrong before there's a window to show it in.
pub fn cannot_start(message: &str) {
    unsafe { MessageBoxW(None, &HSTRING::from(message), w!("私音"), MB_OK | MB_ICONERROR) };
}

pub fn request(request: Request) {
    if let Some(requests) = REQUESTS.get() {
        let _ = requests.unbounded_send(request);
    }
}

/// Takes the icon out of the notification area.
pub fn detach() {
    SHELL.with_borrow_mut(|shell| {
        if let Some(shell) = shell {
            shell.leave_tray();
        }
    });
}

impl Shell {
    fn buttons(&self) -> [THUMBBUTTON; 3] {
        let state = if self.song.is_some() { THBF_ENABLED } else { THBF_DISABLED };
        let middle = if self.playing { (self.icons[2], "暂停") } else { (self.icons[1], "播放") };
        let mut id = BUTTON_BASE;
        [(self.icons[0], "上一首"), middle, (self.icons[3], "下一首")].map(|(icon, tip)| {
            let mut button = THUMBBUTTON { dwMask: THB_ICON | THB_TOOLTIP | THB_FLAGS, iId: id, hIcon: icon, dwFlags: state, ..Default::default() };
            copy_text(tip, &mut button.szTip);
            id += 1;
            button
        })
    }

    fn update_buttons(&mut self) {
        let Some(taskbar) = &self.taskbar else { return };
        unsafe {
            if self.buttons_added {
                let _ = taskbar.ThumbBarUpdateButtons(self.hwnd, &self.buttons());
            } else {
                self.buttons_added = taskbar.ThumbBarAddButtons(self.hwnd, &self.buttons()).is_ok();
            }
        }
    }

    fn tray_icon(&self) -> NOTIFYICONDATAW {
        let mut data = NOTIFYICONDATAW {
            cbSize: size_of::<NOTIFYICONDATAW>() as u32,
            hWnd: self.hwnd,
            uID: TRAY_ID,
            uFlags: NIF_ICON | NIF_MESSAGE | NIF_TIP | NIF_SHOWTIP,
            uCallbackMessage: TRAY_MESSAGE,
            hIcon: unsafe { GetModuleHandleW(None).and_then(|module| LoadIconMetric(Some(module.into()), PCWSTR(1 as _), LIM_SMALL)) }.unwrap_or_default(),
            ..Default::default()
        };
        copy_text(&self.song.as_ref().map_or("私音".into(), |song| format!("私音 · {song}")), &mut data.szTip);
        data
    }

    fn enter_tray(&mut self, hint: bool) -> bool {
        let mut data = self.tray_icon();
        if hint {
            data.uFlags |= NIF_INFO;
            data.dwInfoFlags = NIIF_USER | NIIF_RESPECT_QUIET_TIME;
            copy_text("私音还在播放", &mut data.szInfoTitle);
            copy_text("点这个图标打开窗口，点右键可以切歌或退出。", &mut data.szInfo);
        }
        self.in_tray = unsafe { Shell_NotifyIconW(NIM_ADD, &data) }.as_bool();
        data.Anonymous.uVersion = NOTIFYICON_VERSION_4;
        let _ = unsafe { Shell_NotifyIconW(NIM_SETVERSION, &data) };
        self.in_tray
    }

    fn leave_tray(&mut self) {
        if std::mem::take(&mut self.in_tray) {
            let _ = unsafe { Shell_NotifyIconW(NIM_DELETE, &self.tray_icon()) };
        }
    }
}

fn copy_text(text: &str, to: &mut [u16]) {
    let last = to.len() - 1;
    let mut length = 0;
    for unit in text.encode_utf16().take(last) {
        to[length] = unit;
        length += 1;
    }
    to[length] = 0;
}

fn send(command: Command) {
    request(Request::App(command));
}

/// The window's messages, before GPUI sees them. This can run while GPUI is in the middle of
/// something, so whatever it's asked is sent on rather than done here.
unsafe extern "system" fn on_message(hwnd: HWND, message: u32, wparam: WPARAM, lparam: LPARAM, _: usize, _: usize) -> LRESULT {
    match message {
        WM_COMMAND if (wparam.0 >> 16) as u32 == THBN_CLICKED => {
            if let Some(command) = ((wparam.0 & 0xFFFF) as u32).checked_sub(BUTTON_BASE).and_then(|at| COMMANDS.get(at as usize)) {
                send(*command);
                return LRESULT(0);
            }
        }
        // Windows is shutting down, or an installer wants to replace the program: closing the
        // window would only hide it, so leave for good.
        WM_ENDSESSION if wparam.0 != 0 => {
            send(Command::Quit);
            return LRESULT(0);
        }
        TRAY_MESSAGE => {
            match (lparam.0 & 0xFFFF) as u32 {
                NIN_SELECT | NIN_KEYSELECT | WM_LBUTTONDBLCLK => send(Command::Show),
                WM_CONTEXTMENU => tray_menu(hwnd),
                _ => {}
            }
            return LRESULT(0);
        }
        _ if message == *SHOW_MESSAGE => send(Command::Show),
        _ if message == *BUTTON_CREATED => request(Request::Shell(Change::ButtonCreated)),
        _ if message == *TASKBAR_CREATED => request(Request::Shell(Change::TaskbarCreated)),
        _ => {}
    }
    unsafe { DefSubclassProc(hwnd, message, wparam, lparam) }
}

fn tray_menu(hwnd: HWND) {
    // Mid-change there's no telling what plays; the menu opens at the next click.
    let state = SHELL.with(|shell| shell.try_borrow().ok()?.as_ref().map(|shell| (shell.playing, shell.song.clone())));
    let Some((playing, song)) = state else { return };
    let chosen = unsafe {
        let Ok(menu) = CreatePopupMenu() else { return };
        let add = |command: Command, label: &str| {
            let id = COMMANDS.iter().position(|other| *other == command).unwrap_or(0) + 1;
            let _ = AppendMenuW(menu, MF_STRING, id, &HSTRING::from(label));
        };
        if let Some(song) = song {
            // An ampersand would underline the letter after it.
            let _ = AppendMenuW(menu, MF_STRING | MF_GRAYED, 0, &HSTRING::from(song.replace('&', "&&")));
            add(Command::PlayPause, if playing { "暂停" } else { "播放" });
            add(Command::Previous, "上一首");
            add(Command::Next, "下一首");
            let _ = AppendMenuW(menu, MF_SEPARATOR, 0, None);
        }
        // Clicking the icon opens the window, so that isn't in here.
        add(Command::Quit, "退出");
        let mut at = POINT::default();
        let _ = GetCursorPos(&mut at);
        // Without the foreground the menu wouldn't close when something else is clicked.
        let _ = SetForegroundWindow(hwnd);
        let chosen = TrackPopupMenu(menu, TPM_RETURNCMD | TPM_NONOTIFY | TPM_RIGHTBUTTON, at.x, at.y, None, hwnd, None);
        let _ = DestroyMenu(menu);
        chosen.0
    };
    if let Some(command) = (chosen as usize).checked_sub(1).and_then(|at| COMMANDS.get(at)) {
        send(*command);
    }
}

/// A glyph from the icon font as an icon, `level` grey and as see-through as its edges are soft.
fn glyph_icon(glyph: char, level: u8) -> HICON {
    unsafe {
        let size = GetSystemMetrics(SM_CXSMICON).max(16);
        let header = BITMAPINFOHEADER {
            biSize: size_of::<BITMAPINFOHEADER>() as u32,
            biWidth: size,
            biHeight: -size,
            biPlanes: 1,
            biBitCount: 32,
            ..Default::default()
        };
        let info = BITMAPINFO { bmiHeader: header, ..Default::default() };
        let mut bits = std::ptr::null_mut();
        let canvas = CreateCompatibleDC(None);
        let Ok(bitmap) = CreateDIBSection(Some(canvas), &info, DIB_RGB_COLORS, &mut bits, None, 0) else { return HICON::default() };
        let font = CreateFontW(
            size, 0, 0, 0, 400, 0, 0, 0, DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, ANTIALIASED_QUALITY, 0,
            &HSTRING::from(crate::ui::icons::family()),
        );
        let (old_bitmap, old_font) = (SelectObject(canvas, bitmap.into()), SelectObject(canvas, font.into()));
        SetBkMode(canvas, TRANSPARENT);
        SetTextColor(canvas, COLORREF(0x00FF_FFFF));
        let mut text: Vec<u16> = glyph.to_string().encode_utf16().collect();
        let mut frame = RECT { left: 0, top: 0, right: size, bottom: size };
        DrawTextW(canvas, &mut text, &mut frame, DT_CENTER | DT_VCENTER | DT_SINGLELINE | DT_NOCLIP);
        let _ = GdiFlush();
        for pixel in std::slice::from_raw_parts_mut(bits as *mut [u8; 4], (size * size) as usize) {
            // Drawn white on black, the brightness is how much of the pixel the glyph covers.
            let cover = pixel[1];
            let shade = (level as u16 * cover as u16 / 255) as u8;
            *pixel = [shade, shade, shade, cover];
        }
        SelectObject(canvas, old_bitmap);
        SelectObject(canvas, old_font);
        let mask = CreateBitmap(size, size, 1, 1, None);
        let icon = CreateIconIndirect(&ICONINFO { fIcon: true.into(), hbmMask: mask, hbmColor: bitmap, ..Default::default() });
        for object in [bitmap.into(), mask.into(), font.into()] {
            let _ = DeleteObject(object);
        }
        let _ = DeleteDC(canvas);
        icon.unwrap_or_default()
    }
}
