//! Chinese text the way Windows knows it: pinyin order, and Traditional made Simplified.

use windows::Win32::Foundation::LPARAM;
use windows::Win32::Globalization::{
    LCMAP_SIMPLIFIED_CHINESE, LCMAP_SORTKEY, LCMapStringEx, NORM_IGNORECASE, NORM_IGNOREKANATYPE, NORM_IGNOREWIDTH,
};
use windows::core::w;

/// Runs LCMapStringEx twice: once for the size, once for the result.
fn map(text: &str, flags: u32) -> Vec<u16> {
    let source: Vec<u16> = text.encode_utf16().collect();
    if source.is_empty() {
        return Vec::new();
    }
    unsafe {
        let size = LCMapStringEx(w!("zh-CN"), flags, &source, None, None, None, LPARAM(0));
        let mut out = vec![0u16; size.max(0) as usize];
        LCMapStringEx(w!("zh-CN"), flags, &source, Some(&mut out), None, None, LPARAM(0));
        out
    }
}

/// Bytes that compare in the order titles are listed: Han characters by pinyin, ignoring case.
pub fn sort_key(text: &str) -> Vec<u8> {
    let flags = LCMAP_SORTKEY | NORM_IGNORECASE.0 | NORM_IGNOREKANATYPE.0 | NORM_IGNOREWIDTH.0;
    // A sort key is counted in bytes, so it fills the first half of the buffer.
    let out = map(text, flags);
    out.iter().flat_map(|pair| pair.to_le_bytes()).take(out.len()).collect()
}

pub fn simplified(text: &str) -> String {
    let out = map(text, LCMAP_SIMPLIFIED_CHINESE);
    if out.is_empty() { text.to_string() } else { String::from_utf16_lossy(&out) }
}

#[cfg(test)]
mod tests {
    #[test]
    fn traditional_becomes_simplified() {
        assert_eq!(super::simplified("說好的幸福呢"), "说好的幸福呢");
        assert_eq!(super::simplified(""), "");
    }
}
