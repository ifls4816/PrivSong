//! A folder of one Windows user's own. The program is installed for everyone on the PC, with its data
//! beside it, so what keeps one account's sign-in from the others is this folder's access list.

use std::io;
use std::path::Path;
use windows::Win32::Foundation::{CloseHandle, ERROR_ALREADY_EXISTS, HANDLE, HLOCAL, LocalFree};
use windows::Win32::Security::Authorization::{
    ConvertSidToStringSidW, ConvertStringSecurityDescriptorToSecurityDescriptorW, GetNamedSecurityInfoW, SDDL_REVISION_1, SE_FILE_OBJECT,
    SetNamedSecurityInfoW,
};
use windows::Win32::Security::{
    ACL, DACL_SECURITY_INFORMATION, GetSecurityDescriptorControl, GetSecurityDescriptorDacl, GetTokenInformation, OWNER_SECURITY_INFORMATION,
    PROTECTED_DACL_SECURITY_INFORMATION, PSECURITY_DESCRIPTOR, PSID, SE_DACL_PROTECTED, SECURITY_ATTRIBUTES, TOKEN_QUERY, TOKEN_USER, TokenUser,
};
use windows::Win32::Storage::FileSystem::CreateDirectoryW;
use windows::Win32::System::Threading::{GetCurrentProcess, OpenProcessToken};
use windows::core::{BOOL, HSTRING, PWSTR, Result};

fn sid_text(sid: PSID) -> Result<String> {
    let mut text = PWSTR::null();
    unsafe {
        ConvertSidToStringSidW(sid, &mut text)?;
        let result = text.to_string().unwrap_or_default();
        LocalFree(Some(HLOCAL(text.0 as _)));
        Ok(result)
    }
}

/// The Windows account this runs as: `S-1-5-21-…`.
pub fn user_sid() -> Result<String> {
    unsafe {
        let mut token = HANDLE::default();
        OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &mut token)?;
        let mut size = 0;
        let _ = GetTokenInformation(token, TokenUser, None, 0, &mut size);
        // Of u64s, for the alignment.
        let mut buffer = vec![0u64; size.div_ceil(8) as usize];
        let read = GetTokenInformation(token, TokenUser, Some(buffer.as_mut_ptr() as _), size, &mut size);
        let _ = CloseHandle(token);
        read?;
        sid_text((*(buffer.as_ptr() as *const TOKEN_USER)).User.Sid)
    }
}

/// An owned security descriptor, from Windows' own allocator.
struct Descriptor(PSECURITY_DESCRIPTOR);

impl Drop for Descriptor {
    fn drop(&mut self) {
        unsafe { LocalFree(Some(HLOCAL(self.0.0))) };
    }
}

/// Makes `folder` one that only the account `user`, Windows and administrators get into, whoever may
/// write to the folder around it. One that somebody else put there is refused: what's in it could be
/// anything. Drives without access lists (FAT) are taken as they are.
pub fn private(folder: &Path, user: &str) -> io::Result<()> {
    let path = HSTRING::from(folder);
    let mut access = Descriptor(PSECURITY_DESCRIPTOR::default());
    let rules = HSTRING::from(format!("O:{user}D:P(A;OICI;FA;;;{user})(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)"));
    unsafe { ConvertStringSecurityDescriptorToSecurityDescriptorW(&rules, SDDL_REVISION_1, &mut access.0, None) }?;
    let attributes = SECURITY_ATTRIBUTES { nLength: size_of::<SECURITY_ATTRIBUTES>() as u32, lpSecurityDescriptor: access.0.0, bInheritHandle: false.into() };
    match unsafe { CreateDirectoryW(&path, Some(&attributes)) } {
        Ok(()) => return Ok(()),
        Err(error) if error.code() == ERROR_ALREADY_EXISTS.to_hresult() => {}
        Err(error) => return Err(error.into()),
    }
    let (mut owner, mut found) = (PSID::default(), Descriptor(PSECURITY_DESCRIPTOR::default()));
    let wanted = OWNER_SECURITY_INFORMATION | DACL_SECURITY_INFORMATION;
    unsafe { GetNamedSecurityInfoW(&path, SE_FILE_OBJECT, wanted, Some(&mut owner), None, None, None, &mut found.0) }.ok()?;
    // Windows, administrators, and what a drive without owners answers.
    if !matches!(sid_text(owner)?.as_str(), "S-1-5-18" | "S-1-5-32-544" | "S-1-1-0") && sid_text(owner)? != user {
        return Err(io::Error::new(io::ErrorKind::PermissionDenied, "这个文件夹是另一个 Windows 账号创建的"));
    }
    let (mut control, mut revision) = (0, 0);
    unsafe { GetSecurityDescriptorControl(found.0, &mut control, &mut revision) }?;
    if control & SE_DACL_PROTECTED.0 == 0 {
        // Copied here from elsewhere, it goes by the folder around it.
        let (mut present, mut list, mut defaulted) = (BOOL::default(), std::ptr::null_mut::<ACL>(), BOOL::default());
        unsafe { GetSecurityDescriptorDacl(access.0, &mut present, &mut list, &mut defaulted) }?;
        let set = DACL_SECURITY_INFORMATION | PROTECTED_DACL_SECURITY_INFORMATION;
        if let Err(error) = unsafe { SetNamedSecurityInfoW(&path, SE_FILE_OBJECT, set, None, None, Some(list), None) }.ok() {
            log::warn!("keeping {} to this user failed: {error}", folder.display());
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn rules(folder: &Path) -> String {
        let output = std::process::Command::new("icacls").arg(folder).output().unwrap();
        String::from_utf8_lossy(&output.stdout).into_owned()
    }

    #[test]
    fn the_folder_is_closed_to_other_users() {
        let me = user_sid().unwrap();
        assert!(me.starts_with("S-1-5-"));
        let around = std::env::temp_dir().join(format!("privsong-{}", uuid::Uuid::new_v4()));
        std::fs::create_dir(&around).unwrap();
        // As the installer leaves it: every user may write here. *S-1-5-32-545 is Users.
        let opened = std::process::Command::new("icacls").arg(&around).args(["/grant", "*S-1-5-32-545:(OI)(CI)M"]).output().unwrap();
        assert!(opened.status.success());

        let shared = |rules: &str| rules.contains("BUILTIN\\Users") || rules.contains("(I)");
        let (new, copied) = (around.join("new"), around.join("copied"));
        std::fs::create_dir(&copied).unwrap();
        std::fs::write(copied.join("settings.json"), "{}").unwrap();
        assert!(shared(&rules(&copied)));
        for folder in [&new, &copied] {
            private(folder, &me).unwrap();
            assert!(!shared(&rules(folder)), "{}", rules(folder));
            private(folder, &me).unwrap();
            std::fs::write(folder.join("settings.json"), "{}").unwrap();
            assert!(!rules(&folder.join("settings.json")).contains("BUILTIN\\Users"));
        }
        // Owned by this account, so it's someone else's to any other.
        assert!(private(&new, "S-1-5-21-1-2-3-1001").is_err());
        std::fs::remove_dir_all(around).unwrap();
    }
}
