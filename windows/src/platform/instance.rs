//! One copy of the app at a time for each data folder: starting it again brings the running one
//! forward.

use crate::data::storage;
use crate::netease::crypto::md5_hex;
use std::sync::LazyLock;
use windows::Win32::Foundation::{ERROR_ALREADY_EXISTS, GetLastError, LPARAM, WPARAM};
use windows::Win32::System::Threading::CreateMutexW;
use windows::Win32::UI::Shell::SetCurrentProcessExplicitAppUserModelID;
use windows::Win32::UI::WindowsAndMessaging::{ASFW_ANY, AllowSetForegroundWindow, HWND_BROADCAST, PostMessageW, RegisterWindowMessageW};
use windows::core::{HSTRING, w};

/// Named after the data folder, however its path was spelled: two copies must never write to the
/// same one, and copies with folders of their own are apart.
static NAME: LazyLock<String> = LazyLock::new(|| {
    let folder = storage::root();
    let folder = folder.canonicalize().unwrap_or_else(|_| folder.into());
    format!("PrivSong-{}", md5_hex(&folder.to_string_lossy()))
});

/// The message that asks the running copy to show itself.
pub static SHOW_MESSAGE: LazyLock<u32> = LazyLock::new(|| unsafe { RegisterWindowMessageW(&HSTRING::from(format!("{}.Show", *NAME))) });

/// Whether this is the only copy. If not, the other one has been asked to come forward.
pub fn claim() -> bool {
    unsafe {
        // Ties the taskbar button, the media controls and the shortcut together as one app.
        let _ = SetCurrentProcessExplicitAppUserModelID(w!("PrivSong.Windows"));
        // Held until the process ends.
        let mutex = CreateMutexW(None, false, &HSTRING::from(format!("Local\\{}", *NAME)));
        if mutex.is_ok() && GetLastError() == ERROR_ALREADY_EXISTS {
            let _ = AllowSetForegroundWindow(ASFW_ANY);
            let _ = PostMessageW(Some(HWND_BROADCAST), *SHOW_MESSAGE, WPARAM(0), LPARAM(0));
            return false;
        }
    }
    true
}
