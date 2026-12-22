//! Finds lyrics in an audio file's tags, reading only the parts it needs: ID3v2 `USLT` (and
//! `TXXX:LYRICS`), FLAC Vorbis comments (`LYRICS`, `UNSYNCEDLYRICS`) and MP4 `©lyr`.

use crate::data::http::ByteSource;

/// Tags or `moov` boxes bigger than this (huge embedded covers) aren't read.
const MAX_BLOCK: usize = 12 * 1024 * 1024;

/// The lyrics text, or None when the file has none.
pub fn read(source: &mut dyn ByteSource) -> Result<Option<String>, String> {
    let head = source.read(0, 12)?;
    if head.len() < 4 {
        return Ok(None);
    }
    let mut audio_start = 0;
    if head.starts_with(b"ID3") && head.len() >= 10 {
        let (lyrics, tag_end) = read_id3(source, &head)?;
        if lyrics.is_some() {
            return Ok(lyrics);
        }
        audio_start = tag_end;
    }
    let marker = if audio_start == 0 { head } else { source.read(audio_start, 12)? };
    if marker.starts_with(b"fLaC") {
        read_flac(source, audio_start + 4)
    } else if marker.get(4..8) == Some(b"ftyp") {
        read_mp4(source)
    } else {
        Ok(None)
    }
}

fn present(text: String) -> Option<String> {
    (!text.trim().is_empty()).then_some(text)
}

fn is_lyric_key(key: &str) -> bool {
    matches!(key.to_uppercase().as_str(), "LYRICS" | "UNSYNCEDLYRICS" | "UNSYNCED LYRICS" | "LYRIC")
}

fn syncsafe(bytes: &[u8]) -> usize {
    bytes.iter().take(4).fold(0, |value, byte| value << 7 | (byte & 0x7F) as usize)
}

fn be(bytes: &[u8]) -> usize {
    bytes.iter().fold(0, |value, byte| value << 8 | *byte as usize)
}

// ---- ID3v2 ----

fn read_id3(source: &mut dyn ByteSource, head: &[u8]) -> Result<(Option<String>, u64), String> {
    let (major, flags, size) = (head[3], head[5], syncsafe(&head[6..10]));
    let tag_end = 10 + size as u64 + if flags & 0x10 != 0 { 10 } else { 0 };
    if size == 0 || size > MAX_BLOCK || !(2..=4).contains(&major) {
        return Ok((None, tag_end));
    }
    let mut tag = source.read(10, size)?;
    if major < 4 && flags & 0x80 != 0 {
        tag = unsynchronise(&tag);
    }
    Ok((find_id3_frame(&tag, major, flags & 0x40 != 0 && major >= 3), tag_end))
}

fn find_id3_frame(tag: &[u8], major: u8, extended: bool) -> Option<String> {
    let mut at = match (extended, major) {
        (true, 4) => syncsafe(tag.get(..4)?),
        (true, _) => 4 + be(tag.get(..4)?),
        _ => 0,
    };
    let (id_size, header_size) = if major == 2 { (3, 6) } else { (4, 10) };
    while let Some(header) = tag.get(at..at + header_size) {
        let id = &header[..id_size];
        if id[0] == 0 {
            return None;
        }
        let size = match major {
            2 => be(&header[3..6]),
            3 => be(&header[4..8]),
            _ => syncsafe(&header[4..8]),
        };
        let format = if major == 4 { header[9] } else { 0 };
        let start = at + header_size;
        if size == 0 {
            return None;
        }
        let mut frame = tag.get(start..start.checked_add(size)?)?.to_vec();
        if format & 0x01 != 0 {
            frame.drain(..frame.len().min(4)); // data length indicator
        }
        if format & 0x02 != 0 {
            frame = unsynchronise(&frame);
        }
        let text = match id {
            b"USLT" | b"ULT" => lyrics_frame(&frame),
            b"TXXX" | b"TXX" => user_text_frame(&frame),
            _ => None,
        };
        if let Some(text) = text.and_then(present) {
            return Some(text);
        }
        at = start + size;
    }
    None
}

/// USLT: encoding, language, a terminated description, then the text.
fn lyrics_frame(frame: &[u8]) -> Option<String> {
    let encoding = *frame.first()?;
    let end = terminator(frame, 4, encoding)?;
    Some(decode(&frame[end..], encoding))
}

/// TXXX whose description is LYRICS or UNSYNCEDLYRICS.
fn user_text_frame(frame: &[u8]) -> Option<String> {
    let encoding = *frame.first()?;
    let end = terminator(frame, 1, encoding)?;
    let width = if matches!(encoding, 1 | 2) { 2 } else { 1 };
    is_lyric_key(decode(&frame[1..end - width], encoding).trim()).then(|| decode(&frame[end..], encoding))
}

/// The index just past the description's terminator, starting at `from`.
fn terminator(frame: &[u8], from: usize, encoding: u8) -> Option<usize> {
    let rest = frame.get(from..)?;
    if matches!(encoding, 1 | 2) {
        rest.as_chunks::<2>().0.iter().position(|pair| *pair == [0, 0]).map(|at| from + at * 2 + 2)
    } else {
        rest.iter().position(|byte| *byte == 0).map(|at| from + at + 1)
    }
}

fn decode(bytes: &[u8], encoding: u8) -> String {
    let text = match encoding {
        1 => match bytes {
            [0xFE, 0xFF, rest @ ..] => encoding_rs::UTF_16BE.decode_without_bom_handling(rest).0,
            [0xFF, 0xFE, rest @ ..] => encoding_rs::UTF_16LE.decode_without_bom_handling(rest).0,
            _ => encoding_rs::UTF_16LE.decode_without_bom_handling(bytes).0,
        },
        2 => encoding_rs::UTF_16BE.decode_without_bom_handling(bytes).0,
        3 => String::from_utf8_lossy(bytes),
        // Latin-1 by the spec, but Chinese taggers often write UTF-8 or GBK there.
        _ => match std::str::from_utf8(bytes) {
            Ok(text) => text.into(),
            Err(_) => encoding_rs::GB18030.decode_without_bom_handling(bytes).0,
        },
    };
    text.trim_end_matches('\0').to_string()
}

fn unsynchronise(data: &[u8]) -> Vec<u8> {
    let mut out = Vec::with_capacity(data.len());
    let mut at = 0;
    while at < data.len() {
        out.push(data[at]);
        at += if data[at] == 0xFF && data.get(at + 1) == Some(&0) { 2 } else { 1 };
    }
    out
}

// ---- FLAC ----

fn read_flac(source: &mut dyn ByteSource, first_block: u64) -> Result<Option<String>, String> {
    let mut at = first_block;
    for _ in 0..64 {
        let header = source.read(at, 4)?;
        if header.len() < 4 {
            break;
        }
        let length = be(&header[1..4]);
        if header[0] & 0x7F == 4 && (8..=MAX_BLOCK).contains(&length) {
            return Ok(vorbis_lyrics(&source.read(at + 4, length)?));
        }
        if header[0] & 0x80 != 0 {
            break;
        }
        at += 4 + length as u64;
    }
    Ok(None)
}

fn vorbis_lyrics(mut block: &[u8]) -> Option<String> {
    fn take<'a>(block: &mut &'a [u8], count: usize) -> Option<&'a [u8]> {
        let (taken, rest) = block.split_at_checked(count)?;
        *block = rest;
        Some(taken)
    }
    fn le32(block: &mut &[u8]) -> Option<usize> {
        Some(u32::from_le_bytes(take(block, 4)?.try_into().ok()?) as usize)
    }
    let vendor = le32(&mut block)?;
    take(&mut block, vendor)?;
    for _ in 0..le32(&mut block)? {
        let length = le32(&mut block)?;
        let comment = String::from_utf8_lossy(take(&mut block, length)?);
        if let Some((key, value)) = comment.split_once('=')
            && is_lyric_key(key)
            && let Some(text) = present(value.to_string())
        {
            return Some(text);
        }
    }
    None
}

// ---- MP4 ----

fn read_mp4(source: &mut dyn ByteSource) -> Result<Option<String>, String> {
    let mut at = 0u64;
    for _ in 0..32 {
        let header = source.read(at, 16)?;
        if header.len() < 8 {
            break;
        }
        let (mut size, mut header_size) = (be(&header[..4]) as u64, 8u64);
        if size == 1 && header.len() >= 16 {
            (size, header_size) = (be(&header[8..16]) as u64, 16);
        }
        if size < header_size {
            break;
        }
        if &header[4..8] == b"moov" {
            let length = (size - header_size) as usize;
            if length > MAX_BLOCK {
                break;
            }
            let moov = source.read(at + header_size, length)?;
            let data = find_box(&moov, &[b"udta", b"meta", b"ilst", b"\xA9lyr", b"data"]);
            return Ok(data.and_then(|data| data.get(8..)).and_then(|text| present(String::from_utf8_lossy(text).into_owned())));
        }
        at = at.saturating_add(size);
    }
    Ok(None)
}

/// The payload of the box at `path`. `meta` is a full box with 4 extra bytes.
fn find_box<'a>(mut data: &'a [u8], path: &[&[u8; 4]]) -> Option<&'a [u8]> {
    let (wanted, rest) = path.split_first()?;
    while data.len() >= 8 {
        let size = be(&data[..4]);
        if size < 8 || size > data.len() {
            return None;
        }
        if &data[4..8] == *wanted {
            let payload = data[..size].get(if *wanted == b"meta" { 12 } else { 8 }..)?;
            return if rest.is_empty() { Some(payload) } else { find_box(payload, rest) };
        }
        data = &data[size..];
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;

    struct Bytes(Vec<u8>);

    impl ByteSource for Bytes {
        fn read(&mut self, offset: u64, length: usize) -> Result<Vec<u8>, String> {
            let start = (offset as usize).min(self.0.len());
            Ok(self.0[start..(start + length).min(self.0.len())].to_vec())
        }
    }

    fn lyrics(bytes: Vec<u8>) -> Option<String> {
        read(&mut Bytes(bytes)).unwrap()
    }

    fn safe(n: usize) -> [u8; 4] {
        [21, 14, 7, 0].map(|shift| (n >> shift & 0x7F) as u8)
    }

    fn id3v24(frames: &[Vec<u8>]) -> Vec<u8> {
        let body = frames.concat();
        [b"ID3\x04\0\0".as_slice(), &safe(body.len()), &body, &[0; 64]].concat()
    }

    fn frame(id: &str, payload: &[u8]) -> Vec<u8> {
        [id.as_bytes(), &safe(payload.len()), &[0, 0], payload].concat()
    }

    const TEXT: &str = "[00:01.00]你好";

    #[test]
    fn reads_id3_uslt_in_every_encoding() {
        let utf8 = frame("USLT", &[b"\x03chi\0", TEXT.as_bytes()].concat());
        assert_eq!(lyrics(id3v24(&[frame("APIC", &[0; 5000]), utf8])).as_deref(), Some(TEXT));
        let utf16: Vec<u8> = TEXT.encode_utf16().flat_map(u16::to_le_bytes).collect();
        let wide = frame("USLT", &[b"\x01eng\xFF\xFE\0\0\xFF\xFE".as_slice(), &utf16].concat());
        assert_eq!(lyrics(id3v24(&[wide])).as_deref(), Some(TEXT));
        let gbk = encoding_rs::GB18030.encode(TEXT).0;
        assert_eq!(lyrics(id3v24(&[frame("USLT", &[b"\0chi\0".as_slice(), &gbk].concat())])).as_deref(), Some(TEXT));
    }

    #[test]
    fn reads_id3v23_txxx_lyrics() {
        let payload = ["\u{3}LYRICS\0歌词".as_bytes()].concat();
        let frame = [b"TXXX".as_slice(), &(payload.len() as u32).to_be_bytes(), &[0, 0], &payload].concat();
        assert_eq!(lyrics([b"ID3\x03\0\0".as_slice(), &safe(frame.len()), &frame].concat()).as_deref(), Some("歌词"));
    }

    #[test]
    fn reads_flac_comment_after_a_picture() {
        let le = |n: usize| (n as u32).to_le_bytes();
        let mut vorbis = [&le(3)[..], b"ref", &le(2)].concat();
        for comment in ["TITLE=晴天", "lyrics=[00:01.00]故事的小黄花"] {
            vorbis.extend([&le(comment.len())[..], comment.as_bytes()].concat());
        }
        let block = |kind: u8, body: &[u8]| [&[kind], &(body.len() as u32).to_be_bytes()[1..], body].concat();
        let file = [b"fLaC".to_vec(), block(0, &[0; 34]), block(6, &[0; 100_000]), block(0x84, &vorbis), vec![0; 10]].concat();
        assert_eq!(lyrics(file).as_deref(), Some("[00:01.00]故事的小黄花"));
    }

    fn mp4_box(kind: &[u8], body: &[u8]) -> Vec<u8> {
        [&(body.len() as u32 + 8).to_be_bytes()[..], kind, body].concat()
    }

    #[test]
    fn reads_mp4_lyr_atom() {
        let data = |text: &str| mp4_box(b"data", &[&[0, 0, 0, 1, 0, 0, 0, 0], text.as_bytes()].concat());
        let ilst = mp4_box(b"ilst", &[mp4_box(b"\xA9nam", &data("t")), mp4_box(b"\xA9lyr", &data("mp4 lyrics"))].concat());
        let meta = mp4_box(b"meta", &[vec![0; 4], ilst].concat());
        let moov = mp4_box(b"moov", &[mp4_box(b"mvhd", &[0; 20]), mp4_box(b"udta", &meta)].concat());
        let file = [mp4_box(b"ftyp", b"M4A "), mp4_box(b"mdat", &[0; 2000]), moov].concat();
        assert_eq!(lyrics(file).as_deref(), Some("mp4 lyrics"));
    }

    #[test]
    fn files_without_lyrics_or_cut_short_give_none() {
        assert_eq!(lyrics(id3v24(&[frame("TIT2", b"\x03t")])), None);
        assert_eq!(lyrics(vec![0; 100]), None);
        assert_eq!(lyrics(b"ID3\x04".to_vec()), None);
        assert_eq!(lyrics(b"ID3\x04\0\0\0\0\x7F\x7FUSLT".to_vec()), None);
        assert_eq!(lyrics([b"fLaC\x84\0\0\x09".as_slice(), &[0xFF; 9]].concat()), None);
    }
}
