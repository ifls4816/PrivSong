//! Request encryption used by NetEase's web (`weapi`) and desktop (`eapi`) clients, as in
//! NeteaseCloudMusicApi's util/crypto.js.

use aes::Aes128;
use aes::cipher::{Array, BlockCipherEncrypt, KeyInit};
use base64::{Engine, engine::general_purpose::STANDARD};
use md5::{Digest, Md5};
use num_bigint::BigUint;

const IV: &[u8; 16] = b"0102030405060708";
const PRESET_KEY: &[u8; 16] = b"0CoJUm6Qyw8W8jud";
const EAPI_KEY: &[u8; 16] = b"e82ckenh8dichen8";
const BASE62: &[u8; 62] = b"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789";
/// The RSA public key's modulus, from the PKCS#1 key the web client ships.
const MODULUS: &[u8] = b"e0b509f6259df8642dbc35662901477df22677ec152b5ff68ace615bb7b725152b3ab17a876aea8a5aa76d2e417629ec4ee341f56135fccf695280104e0312ecbda92557c93870114af6c9d05c4f7f0c3685b7a46bee255932575cce10b424d813cfe4875d3e82047b97ddef52741d546b8e289dc6935b3ece0462db0a22b8e7";

#[derive(Debug, PartialEq)]
pub struct WeapiPayload {
    pub params: String,
    pub enc_sec_key: String,
}

pub fn random_bytes<const N: usize>() -> [u8; N] {
    let mut bytes = [0; N];
    getrandom::fill(&mut bytes).expect("Windows always has randomness");
    bytes
}

pub fn random_secret_key() -> [u8; 16] {
    random_bytes::<16>().map(|byte| BASE62[byte as usize % BASE62.len()])
}

pub fn weapi(text: &str) -> WeapiPayload {
    weapi_with_key(text, &random_secret_key())
}

fn weapi_with_key(text: &str, secret: &[u8; 16]) -> WeapiPayload {
    let first = STANDARD.encode(encrypt(text.as_bytes(), PRESET_KEY, Some(IV)));
    let params = STANDARD.encode(encrypt(first.as_bytes(), secret, Some(IV)));
    let mut reversed = *secret;
    reversed.reverse();
    WeapiPayload { params, enc_sec_key: rsa_raw_hex(&reversed) }
}

/// `path` is the `/api/...` path; the result is upper-case hex.
pub fn eapi(path: &str, text: &str) -> String {
    let digest = md5_hex(&format!("nobody{path}use{text}md5forencrypt"));
    let message = format!("{path}-36cd479b6b5-{text}-36cd479b6b5-{digest}");
    hex(&encrypt(message.as_bytes(), EAPI_KEY, None)).to_uppercase()
}

pub fn md5_hex(text: &str) -> String {
    hex(&Md5::digest(text.as_bytes()))
}

pub fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|byte| format!("{byte:02x}")).collect()
}

/// AES-128 with PKCS#7 padding: CBC with an `iv`, else ECB.
fn encrypt(data: &[u8], key: &[u8; 16], iv: Option<&[u8; 16]>) -> Vec<u8> {
    let cipher = Aes128::new(&Array::from(*key));
    let padding = 16 - data.len() % 16;
    let mut out = data.to_vec();
    out.resize(data.len() + padding, padding as u8);
    let mut previous = iv.copied().unwrap_or_default();
    for chunk in out.as_chunks_mut::<16>().0 {
        let mut block = Array::from(*chunk);
        if iv.is_some() {
            block.iter_mut().zip(previous).for_each(|(byte, mask)| *byte ^= mask);
        }
        cipher.encrypt_block(&mut block);
        chunk.copy_from_slice(&block);
        previous.copy_from_slice(&block);
    }
    out
}

/// Textbook RSA without padding, hex, left-padded to 256 characters.
fn rsa_raw_hex(message: &[u8]) -> String {
    let modulus = BigUint::parse_bytes(MODULUS, 16).expect("a hex constant");
    let power = BigUint::from_bytes_be(message).modpow(&BigUint::from(65537u32), &modulus);
    format!("{:0>256}", power.to_str_radix(16))
}

/// The reference vectors are the iOS app's (PrivSongTests/NeteaseTests.swift), from
/// NeteaseCloudMusicApi 4.34.1.
#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn weapi_matches_reference_vectors() {
        let text = r#"{"ids":"[1974443814]","level":"standard","encodeType":"mp3","trialMode":35,"e_r":false,"csrf_token":"abc"}"#;
        let payload = weapi_with_key(text, b"0123456789abcdef");
        assert_eq!(payload.params, "SSrIwPnvFDrclHHL+teoDmlIVPBBetbQ4pE5wAEvRVSsi7euemc8/nqbANAynnpaNU1qfX2KjdVFduKrSnkk9cwmjJI3rivbNhp9glw9j2jJFuWiV/11VYsoCEWDI2Dcz3MZ6MC0yEYQw4JpOl8vYsJfNO+/8A4JRoh0wlPKmT0iLbZsJLHqYHwyzAApwzooH266acKzmdk8EQJsKG2oDQ==");
        assert_eq!(payload.enc_sec_key, "35701388baf89fed412e11269b9c76625d095ecaf17f03fa018abe19ea2d38b949debf242ee39a71ca1f6cda71b1b86a45aa909ee27f7e78e267d34e732f0de948206c3340a788d0003372183e2f753c1f78b66ac23d134ac1fc9b993156520ea826b8aa89a962d4491b4b8d7e08738e1da9b07aa39bf4a7ef0b1c210728cd52");
        assert_eq!(
            weapi_with_key("{}", b"a8LWv2uAtXjzSfkQ").enc_sec_key,
            "2d48fd9fb8e58bc9c1f14a7bda1b8e49a3520a67a2300a1f73766caee29f2411c5350bceb15ed196ca963d6a6d0b61f3734f0a0f4a172ad853f16dd06018bc5ca8fb640eaa8decd1cd41f66e166cea7a3023bd63960e656ec97751cfc7ce08d943928e9db9b35400ff3d138bda1ab511a06fbee75585191cabe0e6e63f7350d6",
        );
        assert_eq!(
            weapi_with_key(r#"{"keywords":"晴天","e_r":false,"csrf_token":""}"#, b"0123456789abcdef").params,
            "1jdENuvlwTq/zLehc+Lm/z8lgjJttJCr3xml9+Yuc/zN1903IWwOd8T66CGOSPvkhBapNVBUgOiNji4uWgOhBZthEU0eriyv9XmTSDaKxhhzHglVf52SI/SNUZVvlO1c",
        );
    }

    #[test]
    fn random_secret_keys() {
        assert!(random_secret_key().iter().all(u8::is_ascii_alphanumeric));
        assert_eq!(weapi("{}").enc_sec_key.len(), 256);
    }

    #[test]
    fn eapi_matches_reference_vector() {
        let text = r#"{"type":3,"e_r":false,"header":{"os":"pc","appver":"3.1.17.204416"}}"#;
        let path = "/api/login/qrcode/unikey";
        assert_eq!(md5_hex(&format!("nobody{path}use{text}md5forencrypt")), "555ba61847912bf56e2872c4a5a56ace");
        assert_eq!(eapi(path, text), "1CA81A97B7BAEB099F29A9B99A25CD6E58E7BA5B35F25231033065C776830C0ACD212933C9432002B586ED0F458155F6B6F5729A107EC7833927084215B21EAFE57C859A1118A73A46DD97F4AAF9887DA706B04D708346EAB34D2187BD3E8C9DCAD1BCB696E0A276F908384F43CDF64642B961248E58411A76DAC9B6A370BACD380DD314993B6601E592110401C38A7D751DE8A0B2EC272FF09D43547A3E9BF6");
    }
}
