//! NetEase songs, streams and the account, the counterpart of NeteaseModels.kt.

use crate::data::models::EmbyAudioItem;
use crate::netease::crypto;
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::collections::{BTreeMap, HashSet};
use std::sync::Arc;
use url::Url;

/// Where a NetEase song was listed. The stream is requested under that entry point's scene.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum NeteaseSource {
    Daily,
    Radar,
    Likes,
}

impl NeteaseSource {
    pub const ALL: [Self; 3] = [Self::Daily, Self::Radar, Self::Likes];

    pub fn trial_mode(self) -> i64 {
        match self {
            Self::Daily => 35,
            Self::Radar => 37,
            Self::Likes => 43,
        }
    }

    pub fn title(self) -> &'static str {
        match self {
            Self::Daily => "每日推荐",
            Self::Radar => "私人雷达",
            Self::Likes => "我喜欢的",
        }
    }

    pub fn subtitle(self, count: usize) -> String {
        match self {
            Self::Daily => format!("{count} 首 · 每天 6:00 更新"),
            Self::Radar => format!("{count} 首 · 按你的口味推荐"),
            Self::Likes => format!("{count} 首"),
        }
    }

    /// The update period a list loaded at `now_ms` belongs to; a list from an earlier period is
    /// reloaded. 每日推荐 changes at 06:00 Beijing time; 私人雷达 is checked after midnight and
    /// after 06:00; 我喜欢的 only changes with likes, which update it directly.
    pub fn refresh_period(self, now_ms: i64) -> Option<String> {
        use chrono::{DateTime, Duration, FixedOffset, Timelike};
        let beijing = FixedOffset::east_opt(8 * 3600)?;
        let now = DateTime::from_timestamp_millis(now_ms)?.with_timezone(&beijing);
        match self {
            Self::Daily => Some((now - Duration::hours(6)).format("%Y-%m-%d").to_string()),
            Self::Radar => Some(format!("{} {}", now.format("%Y-%m-%d"), if now.hour() < 6 { "00:00" } else { "06:00" })),
            Self::Likes => None,
        }
    }
}

/// The NetEase part of a queue item; Emby songs don't carry it.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct NeteaseTrack {
    pub song_id: String,
    pub source: NeteaseSource,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub cover_url: Option<String>,
    #[serde(default)]
    pub is_vip: bool,
    /// Bitrate the stream is requested at, in bits per second.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub bitrate: Option<i64>,
}

impl NeteaseTrack {
    pub fn artwork_url(&self, size: u32) -> Option<String> {
        let mut url = Url::parse(self.cover_url.as_deref()?).ok().filter(|url| url.has_host())?;
        // The CDN serves the same covers over HTTPS.
        let _ = url.set_scheme("https");
        let kept: Vec<_> = url.query_pairs().filter(|(key, _)| key != "param").map(|(k, v)| (k.into_owned(), v.into_owned())).collect();
        url.query_pairs_mut().clear().extend_pairs(kept).append_pair("param", &format!("{size}y{size}"));
        Some(url.into())
    }
}

pub const ID_PREFIX: &str = "netease:";

/// 极高: the best NetEase streams without VIP.
pub const PREFERRED_LEVEL: &str = "exhigh";
pub const STANDARD_LEVEL: &str = "standard";
const PREFERRED_BITRATE: i64 = 320_000;

/// NetEase sends some numbers as strings.
pub fn long(value: &Value) -> Option<i64> {
    match value {
        Value::Number(number) => number.as_i64().or_else(|| number.as_f64().map(|number| number as i64)),
        Value::String(text) => text.parse().ok().or_else(|| text.parse::<f64>().ok().filter(|n| n.is_finite()).map(|n| n as i64)),
        _ => None,
    }
}

/// A song as NetEase lists it, in either the current (`ar`/`al`/`dt`) or the older field names.
pub fn parse_song(value: &Value, source: NeteaseSource) -> Option<EmbyAudioItem> {
    let first = |keys: [&str; 2]| keys.into_iter().map(|key| &value[key]).find(|value| !value.is_null()).unwrap_or(&Value::Null);
    let trimmed = |value: &Value| value.as_str().map(str::trim).filter(|text| !text.is_empty()).map(str::to_string);
    let id = long(&value["id"]).filter(|id| *id > 0)?;
    let artists: Vec<String> =
        first(["ar", "artists"]).as_array().into_iter().flatten().filter_map(|artist| trimmed(&artist["name"])).collect();
    let album = first(["al", "album"]);
    let duration = long(&value["dt"]).or(long(&value["duration"])).unwrap_or(0);
    let fee = long(&value["fee"]).or(long(&value["privilege"]["fee"]));
    let bitrate =
        ["l", "m", "h"].iter().filter_map(|level| long(&value[level]["br"])).filter(|rate| *rate > 0).map(|rate| rate.min(PREFERRED_BITRATE)).max();
    Some(EmbyAudioItem {
        id: format!("{ID_PREFIX}{id}"),
        name: trimmed(&value["name"]).unwrap_or_else(|| "未知歌曲".into()),
        album: trimmed(&album["name"]),
        album_artist: artists.first().cloned(),
        artists: Some(artists),
        kind: Some("Audio".into()),
        media_type: Some("Audio".into()),
        is_folder: Some(false),
        run_time_ticks: (duration > 0).then_some(duration * 10_000),
        netease: Some(NeteaseTrack {
            song_id: id.to_string(),
            source,
            cover_url: trimmed(&album["picUrl"]),
            is_vip: fee == Some(1),
            bitrate,
        }),
        ..Default::default()
    })
}

/// A list without repeats, in order. None when `value` isn't a list at all.
pub fn parse_songs(value: &Value, source: NeteaseSource) -> Option<Vec<Arc<EmbyAudioItem>>> {
    let mut seen = HashSet::new();
    let songs = value.as_array()?.iter().filter_map(|value| parse_song(value, source));
    Some(songs.filter(|song| seen.insert(song.id.clone())).map(Arc::new).collect())
}

/// The same song as listed under another entry point, which changes the scene its stream is
/// requested under.
pub fn with_source(song: &Arc<EmbyAudioItem>, source: NeteaseSource) -> Arc<EmbyAudioItem> {
    match &song.netease {
        Some(track) if track.source != source => {
            let mut song = (**song).clone();
            song.netease.as_mut().expect("matched above").source = source;
            Arc::new(song)
        }
        _ => song.clone(),
    }
}

#[derive(Clone, Debug, PartialEq)]
pub enum NeteasePlayback {
    Full { url: String },
    /// Only a preview clip, this long.
    Trial { url: String, duration_ms: Option<i64> },
    Unavailable,
}

impl NeteasePlayback {
    /// What NetEase allows for one stream request, from an entry of `song/enhance/player/url/v1`.
    pub fn classify(entry: &Value, song_duration_ms: i64) -> Self {
        if long(&entry["code"]).unwrap_or(200) != 200 {
            return Self::Unavailable;
        }
        let Some(url) = entry["url"].as_str().filter(|url| is_media_url(url)) else { return Self::Unavailable };
        let stream_ms = long(&entry["time"]).filter(|time| *time > 0);
        // A stream more than 5 s shorter than the song is a clip even without freeTrialInfo.
        let shortened = stream_ms.is_some_and(|time| song_duration_ms - time > 5_000);
        // Any object here, even an empty one, marks a preview clip.
        if entry["freeTrialInfo"].is_object() || shortened {
            Self::Trial { url: url.into(), duration_ms: stream_ms }
        } else {
            Self::Full { url: url.into() }
        }
    }
}

fn is_media_url(raw: &str) -> bool {
    let Ok(url) = Url::parse(raw) else { return false };
    let host = url.host_str().unwrap_or("");
    matches!(url.scheme(), "http" | "https")
        && url.port().is_none()
        && url.username().is_empty()
        && ["126.net", "127.net", "music.163.com"]
            .iter()
            .any(|known| host == *known || host.strip_suffix(known).is_some_and(|rest| rest.ends_with('.')))
}

#[derive(Clone, Debug, PartialEq)]
pub enum NeteaseError {
    /// NetEase said the login is no longer valid (code 301 or 401). The only error that signs out.
    NotSignedIn,
    /// The account request came back without an account; risk control answers like that too.
    AccountUnavailable,
    MissingLikes,
    InvalidResponse,
    Server(i64, Option<String>),
    /// The request didn't make it there and back.
    Network(String),
}

impl std::fmt::Display for NeteaseError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::NotSignedIn => f.write_str("云音乐登录已失效，请重新扫码登录。"),
            Self::MissingLikes => f.write_str("未找到「我喜欢的」歌单，请重试或重新扫码登录。"),
            Self::AccountUnavailable => f.write_str("暂时无法读取云音乐账号信息，请稍后重试。"),
            Self::InvalidResponse => f.write_str("云音乐返回了无法识别的数据。"),
            Self::Server(code, Some(detail)) if !detail.is_empty() => write!(f, "云音乐返回错误 {code}：{detail}"),
            Self::Server(code, _) => write!(f, "云音乐返回错误 {code}。"),
            Self::Network(message) => f.write_str(message),
        }
    }
}

/// Login cookies (`MUSIC_U`, `__csrf`, ...). Kept sealed with DPAPI.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct NeteaseCredentials {
    pub cookies: BTreeMap<String, String>,
}

impl NeteaseCredentials {
    pub fn music_u(&self) -> Option<&str> {
        self.cookies.get("MUSIC_U").map(String::as_str).filter(|value| !value.is_empty())
    }

    pub fn csrf_token(&self) -> &str {
        self.cookies.get("__csrf").map_or("", String::as_str)
    }
}

/// Per-install identity cookies the official clients send. Generated once and kept.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct NeteaseDevice {
    #[serde(rename = "deviceId")]
    pub device_id: String,
    pub nuid: String,
    pub nnid: String,
    pub wnmcid: String,
    pub nmtid: String,
}

impl NeteaseDevice {
    pub fn generate(now_ms: i64) -> Self {
        let nuid = crypto::hex(&crypto::random_bytes::<32>());
        let prefix: String = crypto::random_bytes::<6>().map(|byte| (b'a' + byte % 26) as char).iter().collect();
        Self {
            device_id: crypto::hex(&crypto::random_bytes::<26>()).to_uppercase(),
            nnid: format!("{nuid},{now_ms}"),
            nuid,
            wnmcid: format!("{prefix}.{now_ms}.01.0"),
            nmtid: format!("00O{}", crypto::hex(&crypto::random_bytes::<19>())),
        }
    }
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct NeteaseProfile {
    pub user_id: i64,
    pub nickname: String,
    #[serde(default)]
    pub avatar_url: Option<String>,
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn classify(json: Value) -> NeteasePlayback {
        NeteasePlayback::classify(&json, 200_000)
    }

    #[test]
    fn playback_classification() {
        let url = "https://m701.music.126.net/a.mp3";
        let full = NeteasePlayback::Full { url: url.into() };
        assert_eq!(classify(json!({"url": url, "code": 200, "time": 200_000})), full);
        assert_eq!(classify(json!({"url": url, "time": 200_000, "freeTrialPrivilege": {"userConsumable": true}})), full);
        let trial = |ms| NeteasePlayback::Trial { url: url.into(), duration_ms: Some(ms) };
        assert_eq!(classify(json!({"url": url, "code": 200, "time": 30_000, "freeTrialInfo": {}})), trial(30_000));
        assert_eq!(classify(json!({"url": url, "code": 200, "time": 190_000})), trial(190_000));
        for bad in [
            json!({"url": null, "code": 404}),
            json!({"url": url, "code": 404}),
            json!({"url": "https://evil.example.com/a.mp3", "code": 200}),
            json!({"url": "https://evil126.net/a.mp3", "code": 200}),
            json!({"url": "https://m701.music.126.net:8443/a.mp3", "code": 200}),
            json!({"url": "ftp://m701.music.126.net/a.mp3", "code": 200}),
            Value::Null,
        ] {
            assert_eq!(classify(bad.clone()), NeteasePlayback::Unavailable, "{bad}");
        }
    }

    #[test]
    fn songs_decode_in_current_and_legacy_formats() {
        let song = parse_song(
            &json!({"id": 1974443814, "name": " 晴天 ", "ar": [{"name": "周杰伦"}, {"name": null}],
                "al": {"name": "叶惠美", "picUrl": "http://p1.music.126.net/x.jpg"}, "dt": 269000, "fee": 1}),
            NeteaseSource::Daily,
        )
        .unwrap();
        assert_eq!((song.id.as_str(), song.name.as_str(), song.artist_line().as_str()), ("netease:1974443814", "晴天", "周杰伦"));
        assert_eq!((song.album.as_deref(), song.duration_ms()), (Some("叶惠美"), 269_000));
        assert_eq!(song.info_tags(), ["VIP"]);
        assert_eq!(song.netease.unwrap().artwork_url(160).as_deref(), Some("https://p1.music.126.net/x.jpg?param=160y160"));

        let legacy = parse_song(
            &json!({"id": "33894312", "name": "情非得已", "artists": [{"name": "庾澄庆"}], "album": {"name": ""},
                "duration": 267000, "privilege": {"fee": 8}, "l": {"br": 128000}, "m": {"br": "192000"}, "h": null}),
            NeteaseSource::Radar,
        )
        .unwrap();
        assert_eq!((legacy.artist_line().as_str(), legacy.album.as_deref(), legacy.duration_ms()), ("庾澄庆", None, 267_000));
        assert_eq!(legacy.info_tags(), ["mp3 192k"]);
        assert!(parse_song(&json!({"name": "no id"}), NeteaseSource::Radar).is_none());
    }

    #[test]
    fn lists_drop_duplicates_and_keep_order_and_survive_saving() {
        let songs = parse_songs(&json!([{"id": 3}, {"id": 1}, {"id": 3}, {"id": 2, "h": {"br": 999000}, "fee": 1}]), NeteaseSource::Radar).unwrap();
        assert_eq!(songs.iter().map(|song| song.id.as_str()).collect::<Vec<_>>(), ["netease:3", "netease:1", "netease:2"]);
        assert_eq!(songs[2].info_tags(), ["mp3 320k", "VIP"]);
        let restored: Vec<Arc<EmbyAudioItem>> = serde_json::from_str(&serde_json::to_string(&songs).unwrap()).unwrap();
        assert_eq!(restored, songs);
        assert_eq!(with_source(&songs[0], NeteaseSource::Likes).netease.as_ref().unwrap().source.trial_mode(), 43);
    }

    #[test]
    fn refresh_periods_follow_beijing_time() {
        // 2025-11-29 16:30 UTC is already 2025-11-30 00:30 in Beijing.
        let half_past_midnight = 1_764_433_800_000;
        let six = half_past_midnight + 19_800_000;
        let period = |source: NeteaseSource, at| source.refresh_period(at);
        assert_eq!(period(NeteaseSource::Daily, half_past_midnight).as_deref(), Some("2025-11-29"));
        assert_eq!(period(NeteaseSource::Daily, six - 1_000).as_deref(), Some("2025-11-29"));
        assert_eq!(period(NeteaseSource::Daily, six).as_deref(), Some("2025-11-30"));
        assert_eq!(period(NeteaseSource::Radar, half_past_midnight - 7_200_000).as_deref(), Some("2025-11-29 06:00"));
        assert_eq!(period(NeteaseSource::Radar, half_past_midnight).as_deref(), Some("2025-11-30 00:00"));
        assert_eq!(period(NeteaseSource::Radar, six).as_deref(), Some("2025-11-30 06:00"));
        assert_eq!(period(NeteaseSource::Likes, six), None);
    }
}
