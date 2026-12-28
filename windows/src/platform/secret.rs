//! Secrets sealed with DPAPI, which only this Windows account on this PC can open, and the digest of
//! those that aren't kept at all.

use base64::{Engine, engine::general_purpose::STANDARD};
use windows::Win32::Foundation::{HLOCAL, LocalFree};
use windows::Win32::Security::Cryptography::{
    BCRYPT_SHA256_ALG_HANDLE, BCryptHash, CRYPT_INTEGER_BLOB, CRYPTPROTECT_UI_FORBIDDEN, CryptProtectData, CryptUnprotectData,
};
use windows::core::w;

fn blob(bytes: &[u8]) -> CRYPT_INTEGER_BLOB {
    CRYPT_INTEGER_BLOB { cbData: bytes.len() as u32, pbData: bytes.as_ptr() as *mut u8 }
}

/// Copies out what Windows allocated, then frees it.
fn take(out: CRYPT_INTEGER_BLOB) -> Vec<u8> {
    unsafe {
        let bytes = std::slice::from_raw_parts(out.pbData, out.cbData as usize).to_vec();
        LocalFree(Some(HLOCAL(out.pbData as _)));
        bytes
    }
}

pub fn seal(plain: &str) -> Option<String> {
    let mut out = CRYPT_INTEGER_BLOB::default();
    unsafe { CryptProtectData(&blob(plain.as_bytes()), w!("PrivSong"), None, None, None, CRYPTPROTECT_UI_FORBIDDEN, &mut out) }
        .inspect_err(|error| log::error!("sealing a secret failed: {error}"))
        .ok()?;
    Some(STANDARD.encode(take(out)))
}

pub fn open(sealed: &str) -> Option<String> {
    let bytes = STANDARD.decode(sealed).ok()?;
    let mut out = CRYPT_INTEGER_BLOB::default();
    unsafe { CryptUnprotectData(&blob(&bytes), None, None, None, None, CRYPTPROTECT_UI_FORBIDDEN, &mut out) }.ok()?;
    String::from_utf8(take(out)).ok()
}

/// The text's SHA-256 in lower-case hex.
pub fn sha256_hex(text: &str) -> String {
    let mut digest = [0u8; 32];
    unsafe { BCryptHash(BCRYPT_SHA256_ALG_HANDLE, None, text.as_bytes(), &mut digest) }.ok().expect("SHA-256 is part of Windows");
    crate::netease::crypto::hex(&digest)
}

#[cfg(test)]
mod tests {
    #[test]
    fn round_trips_and_rejects_tampering() {
        let sealed = super::seal("令牌 token").unwrap();
        assert_eq!(super::open(&sealed).as_deref(), Some("令牌 token"));
        assert_eq!(super::open("AAAA"), None);
        assert_eq!(super::open("not base64!"), None);
    }
}
