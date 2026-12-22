//! LRC lyrics: `[mm:ss.xx]` timestamps (a line sung more than once carries several), an
//! `[offset:±ms]` tag, and plain lines when nothing is timed. Same rules as the other apps.

use regex::Regex;
use std::sync::LazyLock;

#[derive(Clone, Debug, PartialEq)]
pub struct LyricLine {
    pub time_ms: Option<i64>,
    pub text: String,
}

static TIMESTAMP: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"\[(\d{1,2}):(\d{2})(?:[.:](\d{1,3}))?\]").unwrap());
static OFFSET: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"(?i)\[offset:\s*([+-]?\d+)\s*\]").unwrap());
static ANY_TAG: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"^\[[a-zA-Z#]+:[^\]]*\]$").unwrap());

pub fn parse(raw: &str) -> Vec<LyricLine> {
    // Positive offsets make lyrics appear earlier.
    let offset: i64 = OFFSET.captures(raw).and_then(|found| found[1].trim_start_matches('+').parse().ok()).unwrap_or(0);
    let mut timed: Vec<(i64, String)> = Vec::new();
    let mut plain = Vec::new();
    for line in raw.lines().map(str::trim) {
        let text = TIMESTAMP.replace_all(line, "").trim().to_string();
        if text.is_empty() {
            continue;
        }
        let mut stamps = TIMESTAMP.captures_iter(line).peekable();
        if stamps.peek().is_none() {
            // ID tags ([ar:…], [ti:…], [offset:…]) aren't lyrics.
            if !ANY_TAG.is_match(&text) {
                plain.push(LyricLine { time_ms: None, text });
            }
            continue;
        }
        for stamp in stamps {
            let number = |at: usize| stamp.get(at).and_then(|found| found.as_str().parse::<i64>().ok()).unwrap_or(0);
            let digits = stamp.get(3).map_or(0, |found| found.as_str().len() as u32);
            let fraction = number(3) * 1000 / 10i64.pow(digits);
            timed.push(((number(1) * 60_000 + number(2) * 1000 + fraction - offset).max(0), text.clone()));
        }
    }
    if timed.is_empty() {
        return plain;
    }
    timed.sort_by_key(|(time, _)| *time);
    timed.into_iter().map(|(time, text)| LyricLine { time_ms: Some(time), text }).collect()
}

/// The line being sung at `position_ms`: the last one whose time has come.
pub fn current_index(lines: &[LyricLine], position_ms: i64) -> Option<usize> {
    lines.first()?.time_ms?;
    lines.partition_point(|line| line.time_ms.unwrap_or(0) <= position_ms).checked_sub(1)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn times(lines: &[LyricLine]) -> Vec<i64> {
        lines.iter().filter_map(|line| line.time_ms).collect()
    }

    fn texts(lines: &[LyricLine]) -> Vec<&str> {
        lines.iter().map(|line| line.text.as_str()).collect()
    }

    #[test]
    fn parses_timestamps_fractions_and_repeats() {
        let lines = parse("[ti:晴天]\r\n[00:01.5]第一句\n[00:12.34][01:02.345]副歌\n[00:05:20]冒号分隔\n[00:30]\n");
        assert_eq!(times(&lines), [1_500, 5_200, 12_340, 62_345]);
        assert_eq!(texts(&lines), ["第一句", "冒号分隔", "副歌", "副歌"]);
    }

    #[test]
    fn offset_shifts_earlier_and_clamps_at_zero() {
        assert_eq!(times(&parse("[offset:+500]\n[00:00.20]a\n[00:02.00]b")), [0, 1_500]);
        assert_eq!(times(&parse("[offset:-300]\n[00:02.00]b")), [2_300]);
    }

    #[test]
    fn untimed_lyrics_are_plain_lines() {
        let lines = parse("[ar:someone]\n第一行\n\n第二行");
        assert_eq!(texts(&lines), ["第一行", "第二行"]);
        assert!(times(&lines).is_empty());
    }

    #[test]
    fn current_index_follows_position() {
        let lines = parse("[00:01.00]a\n[00:03.00]b\n[00:05.00]c");
        let at = |position| current_index(&lines, position);
        assert_eq!([at(500), at(1_000), at(4_999), at(60_000)], [None, Some(0), Some(1), Some(2)]);
        assert_eq!(current_index(&parse("plain"), 1_000), None);
    }
}
