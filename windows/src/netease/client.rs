//! NetEase Cloud Music's web and desktop APIs, as NeteaseCloudMusicApi 4.34.1 calls them. Cookies
//! are written by hand on every request; the HTTP client keeps none. Every call blocks.

use super::crypto;
use super::models::*;
use crate::data::http;
use crate::data::models::Song;
use percent_encoding::{AsciiSet, NON_ALPHANUMERIC, utf8_percent_encode};
use serde_json::{Map, Value, json};
use std::collections::{BTreeMap, HashMap, HashSet};
use std::sync::Arc;
use std::time::Duration;

const WEB_ORIGIN: &str = "https://music.163.com";
const EAPI_ORIGIN: &str = "https://interfacepc.music.163.com";
/// The official 私人雷达 playlist; NetEase fills it per account.
const RADAR_PLAYLIST_ID: i64 = 3_136_952_023;
/// Tracks the 我喜欢的 detail asks for in full; the rest are looked up by ID.
const LIKED_DETAIL_TRACKS: i64 = 1000;

const WEAPI_USER_AGENT: &str = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36 Edg/124.0.0.0";
const EAPI_USER_AGENT: &str = "NeteaseMusic 9.0.90/5038 (iPhone; iOS 16.2; zh_CN)";
const CLIENT: [(&str, &str); 5] = [
    ("WEVNSM", "1.0.0"),
    ("osver", "Microsoft-Windows-10-Professional-build-19045-64bit"),
    ("os", "pc"),
    ("channel", "netease"),
    ("appver", "3.1.17.204416"),
];

type Result<T> = std::result::Result<T, NeteaseError>;

#[derive(Clone)]
pub struct Context {
    pub credentials: NeteaseCredentials,
    pub device: Arc<NeteaseDevice>,
}

#[derive(Clone, Copy, PartialEq)]
enum Crypto {
    Weapi,
    Eapi,
}

struct Reply {
    body: Value,
    code: Option<i64>,
    cookies: BTreeMap<String, String>,
}

#[derive(Clone, Debug, PartialEq)]
pub enum LoginStatus {
    WaitingForScan,
    WaitingForConfirmation(Option<String>),
    Expired,
    SignedIn(NeteaseCredentials),
}

struct PreparedRequest {
    url: String,
    headers: Vec<(&'static str, String)>,
    body: String,
}

impl Context {
    // ---- Login ----

    pub fn login_qr_key(&self) -> Result<String> {
        let reply = self.send("/api/login/qrcode/unikey", json!({"type": 3}), Crypto::Eapi)?;
        reply.body["unikey"].as_str().filter(|key| !key.is_empty()).map(str::to_string).ok_or(NeteaseError::InvalidResponse)
    }

    pub fn check_login_qr(&self, key: &str) -> Result<LoginStatus> {
        let reply = self.send_raw("/api/login/qrcode/client/login", json!({"key": key, "type": 3}), Crypto::Eapi)?;
        match reply.code.unwrap_or(0) {
            800 => Ok(LoginStatus::Expired),
            801 => Ok(LoginStatus::WaitingForScan),
            802 => Ok(LoginStatus::WaitingForConfirmation(reply.body["nickname"].as_str().map(str::to_string))),
            803 => {
                let mut credentials = NeteaseCredentials { cookies: reply.cookies };
                credentials.cookies.retain(|_, value| !value.is_empty());
                credentials.music_u().ok_or(NeteaseError::InvalidResponse)?;
                Ok(LoginStatus::SignedIn(credentials))
            }
            code => Err(NeteaseError::Server(code, None)),
        }
    }

    /// A reply without an account is AccountUnavailable: only 301/401 end the login.
    pub fn account(&self) -> Result<NeteaseProfile> {
        let body = self.send("/api/nuser/account/get", json!({}), Crypto::Weapi)?.body;
        let profile = &body["profile"];
        let user_id = long(&profile["userId"]).or(long(&body["account"]["id"])).filter(|id| *id > 0);
        Ok(NeteaseProfile {
            user_id: user_id.ok_or(NeteaseError::AccountUnavailable)?,
            nickname: profile["nickname"].as_str().unwrap_or("云音乐用户").into(),
            avatar_url: profile["avatarUrl"].as_str().map(str::to_string),
        })
    }

    // ---- Lists ----

    pub fn songs(&self, source: NeteaseSource, user_id: impl FnOnce() -> Result<i64>) -> Result<Vec<Song>> {
        match source {
            NeteaseSource::Daily => {
                let body = self.send("/api/v3/discovery/recommend/songs", json!({"ispush": false}), Crypto::Eapi)?.body;
                parse_songs(&body["data"]["dailySongs"], source).or_else(|| parse_songs(&body["recommend"], source)).ok_or(NeteaseError::InvalidResponse)
            }
            NeteaseSource::Radar => Ok(self.playlist_detail(RADAR_PLAYLIST_ID, 100, source, true)?.0),
            NeteaseSource::Likes => self.liked_songs(user_id()?),
        }
    }

    /// The tracks the detail carries in full, and the IDs of all of them.
    fn playlist_detail(&self, id: i64, count: i64, source: NeteaseSource, scene: bool) -> Result<(Vec<Song>, Option<Vec<i64>>)> {
        let mut params = json!({"id": id, "n": count, "s": 0, "newStyle": true});
        if scene {
            params["trialMode"] = json!(source.trial_mode());
        }
        let body = self.send("/api/v6/playlist/detail", params, Crypto::Weapi)?.body;
        let playlist = &body["playlist"];
        let songs = parse_songs(&playlist["tracks"], source).ok_or(NeteaseError::InvalidResponse)?;
        let ids = playlist["trackIds"].as_array().map(|ids| ids.iter().filter_map(|entry| long(&entry["id"])).collect());
        Ok((songs, ids))
    }

    /// The whole 我喜欢的音乐 playlist: the detail carries only the first tracks in full, the rest
    /// are looked up by ID.
    fn liked_songs(&self, user_id: i64) -> Result<Vec<Song>> {
        let params = json!({"uid": user_id, "limit": 50, "offset": 0, "includeVideo": true});
        let body = self.send("/api/user/playlist", params, Crypto::Weapi)?.body;
        let playlists = body["playlist"].as_array().ok_or(NeteaseError::InvalidResponse)?;
        let liked = playlists.iter().find(|playlist| {
            let owner = long(&playlist["userId"]).or(long(&playlist["creator"]["userId"]));
            long(&playlist["specialType"]) == Some(5) && owner == Some(user_id)
        });
        let Some(id) = liked.and_then(|playlist| long(&playlist["id"])) else { return Err(NeteaseError::MissingLikes) };
        let (songs, ids) = self.playlist_detail(id, LIKED_DETAIL_TRACKS, NeteaseSource::Likes, false)?;
        let Some(ids) = ids else { return Ok(songs) };
        let mut by_id: HashMap<String, Song> = songs.into_iter().map(|song| (song.id.clone(), song)).collect();
        let item_id = |id: &i64| format!("{ID_PREFIX}{id}");
        let missing: Vec<i64> = ids.iter().filter(|id| !by_id.contains_key(&item_id(id))).copied().collect();
        for batches in missing.chunks(500).collect::<Vec<_>>().chunks(4) {
            let found: Vec<Result<Vec<Song>>> = std::thread::scope(|scope| {
                let lookups: Vec<_> = batches.iter().map(|batch| scope.spawn(|| self.song_details(batch))).collect();
                lookups.into_iter().map(|lookup| lookup.join().unwrap_or(Err(NeteaseError::InvalidResponse))).collect()
            });
            for songs in found {
                by_id.extend(songs?.into_iter().map(|song| (song.id.clone(), song)));
            }
        }
        Ok(ids.iter().filter_map(|id| by_id.remove(&item_id(id))).collect())
    }

    fn song_details(&self, ids: &[i64]) -> Result<Vec<Song>> {
        let list: Vec<String> = ids.iter().map(|id| format!("{{\"id\":{id}}}")).collect();
        let body = self.send("/api/v3/song/detail", json!({"c": format!("[{}]", list.join(","))}), Crypto::Weapi)?.body;
        parse_songs(&body["data"], NeteaseSource::Likes).or_else(|| parse_songs(&body["songs"], NeteaseSource::Likes)).ok_or(NeteaseError::InvalidResponse)
    }

    pub fn liked_song_ids(&self, user_id: i64) -> Result<HashSet<String>> {
        let body = self.send("/api/song/like/get", json!({"uid": user_id}), Crypto::Weapi)?.body;
        let ids = body["ids"].as_array().ok_or(NeteaseError::InvalidResponse)?;
        Ok(ids.iter().filter_map(long).map(|id| id.to_string()).collect())
    }

    pub fn set_liked(&self, liked: bool, song_id: &str, user_id: i64) -> Result<()> {
        self.send("/api/song/like", json!({"userId": user_id, "trackId": song_id, "like": liked}), Crypto::Weapi).map(drop)
    }

    // ---- Playback and lyrics ----

    /// The stream for a song. Asks for 极高; should NetEase answer with only a clip or nothing,
    /// 标准 is tried too, in case a scene grants the full song only at that quality.
    pub fn playback(&self, track: &NeteaseTrack, song_duration_ms: i64) -> Result<NeteasePlayback> {
        let at = |level: &str| -> Result<NeteasePlayback> {
            let params = json!({
                "ids": format!("[{}]", track.song_id), "level": level, "encodeType": "mp3", "trialMode": track.source.trial_mode(),
            });
            let body = self.send("/api/song/enhance/player/url/v1", params, Crypto::Weapi)?.body;
            let entries = body["data"].as_array().ok_or(NeteaseError::InvalidResponse)?;
            let entry = entries.iter().find(|entry| long(&entry["id"]).is_some_and(|id| id.to_string() == track.song_id));
            Ok(entry.map_or(NeteasePlayback::Unavailable, |entry| NeteasePlayback::classify(entry, song_duration_ms)))
        };
        let preferred = at(PREFERRED_LEVEL)?;
        if !matches!(preferred, NeteasePlayback::Full { .. })
            && let Ok(standard @ NeteasePlayback::Full { .. }) = at(STANDARD_LEVEL)
        {
            return Ok(standard);
        }
        Ok(preferred)
    }

    /// The song's LRC text; None for a song without lyrics.
    pub fn lyrics(&self, song_id: &str) -> Result<Option<String>> {
        let params = json!({"id": song_id, "tv": -1, "lv": -1, "rv": -1, "kv": -1, "_nmclfl": 1});
        let body = self.send("/api/song/lyric", params, Crypto::Eapi)?.body;
        Ok(body["lrc"]["lyric"].as_str().map(str::to_string))
    }

    // ---- Transport ----

    fn send(&self, path: &str, params: Value, crypto: Crypto) -> Result<Reply> {
        let reply = self.send_raw(path, params, crypto)?;
        match reply.code {
            Some(code) if code != 200 && !(800..=803).contains(&code) => {
                let message = reply.body["message"].as_str().or(reply.body["msg"].as_str());
                Err(NeteaseError::Server(code, message.map(str::to_string)))
            }
            _ => Ok(reply),
        }
    }

    fn send_raw(&self, path: &str, params: Value, crypto: Crypto) -> Result<Reply> {
        let network = |error| NeteaseError::Network(http::describe(error));
        let prepared = self.prepare(path, params, crypto, chrono::Utc::now().timestamp_millis());
        let mut request = http::client().post(prepared.url).body(prepared.body).timeout(Duration::from_secs(15));
        for (name, value) in prepared.headers {
            request = request.header(name, value);
        }
        let response = request.send().map_err(network)?;
        let status = response.status();
        let cookies = response
            .headers()
            .get_all("set-cookie")
            .iter()
            .filter_map(|cookie| cookie.to_str().ok()?.split(';').next()?.split_once('='))
            .map(|(name, value)| (name.trim().to_string(), value.trim().to_string()))
            .collect();
        let body: Option<Value> = serde_json::from_str(&response.text().map_err(network)?).ok().filter(Value::is_object);
        let code = body.as_ref().and_then(|body| long(&body["code"]));
        if login_expired(status.as_u16(), code) {
            return Err(NeteaseError::NotSignedIn);
        }
        match (body, code) {
            (_, None) if !status.is_success() => Err(NeteaseError::Server(status.as_u16() as i64, None)),
            (None, _) => Err(NeteaseError::InvalidResponse),
            (Some(body), code) => Ok(Reply { body, code, cookies }),
        }
    }

    fn prepare(&self, path: &str, params: Value, crypto: Crypto, now_ms: i64) -> PreparedRequest {
        let endpoint = path.trim_start_matches("/api/");
        let mut data = params.as_object().cloned().unwrap_or_default();
        data.insert("e_r".into(), json!(false));
        let form = ("Content-Type", "application/x-www-form-urlencoded".to_string());
        match crypto {
            Crypto::Weapi => {
                data.insert("csrf_token".into(), json!(self.credentials.csrf_token()));
                let payload = crypto::weapi(&Value::Object(data).to_string());
                PreparedRequest {
                    url: format!("{WEB_ORIGIN}/weapi/{endpoint}"),
                    headers: vec![
                        form,
                        ("Referer", WEB_ORIGIN.into()),
                        ("User-Agent", WEAPI_USER_AGENT.into()),
                        ("Cookie", cookie_header(&self.weapi_cookies())),
                    ],
                    body: format!("params={}&encSecKey={}", uri_component_encode(&payload.params), payload.enc_sec_key),
                }
            }
            Crypto::Eapi => {
                let header = self.eapi_header(now_ms);
                let fields: Map<String, Value> = header.iter().map(|(name, value)| (name.clone(), json!(value))).collect();
                data.insert("header".into(), Value::Object(fields));
                PreparedRequest {
                    url: format!("{EAPI_ORIGIN}/eapi/{endpoint}"),
                    headers: vec![form, ("User-Agent", EAPI_USER_AGENT.into()), ("Cookie", cookie_header(&header))],
                    body: format!("params={}", crypto::eapi(path, &Value::Object(data).to_string())),
                }
            }
        }
    }

    /// The cookies the SDK adds to weapi requests on top of the login cookies.
    fn weapi_cookies(&self) -> BTreeMap<String, String> {
        let mut cookies = self.credentials.cookies.clone();
        cookies.insert("__remember_me".into(), "true".into());
        cookies.insert("ntes_kaola_ad".into(), "1".into());
        let device = &self.device;
        let identity = [
            ("_ntes_nuid", device.nuid.as_str()),
            ("_ntes_nnid", &device.nnid),
            ("WNMCID", &device.wnmcid),
            ("deviceId", &device.device_id),
            ("NMTID", &device.nmtid),
        ];
        for (name, value) in identity.into_iter().chain(CLIENT) {
            cookies.entry(name.into()).or_insert_with(|| value.into());
        }
        cookies
    }

    /// eapi sends a fixed set of client fields, both as cookies and inside the encrypted body.
    fn eapi_header(&self, now_ms: i64) -> BTreeMap<String, String> {
        let cookies = self.weapi_cookies();
        let mut header: BTreeMap<String, String> = ["osver", "deviceId", "os", "appver", "channel", "NMTID"]
            .into_iter()
            .map(|name| (name.to_string(), cookies[name].clone()))
            .collect();
        let random = u16::from_le_bytes(crypto::random_bytes()) % 1000;
        header.extend([
            ("versioncode".into(), "140".into()),
            ("mobilename".into(), String::new()),
            ("buildver".into(), (now_ms / 1000).to_string()),
            ("resolution".into(), "1920x1080".into()),
            ("__csrf".into(), self.credentials.csrf_token().into()),
            ("requestId".into(), format!("{now_ms}_{random:04}")),
        ]);
        header.extend(self.credentials.music_u().map(|value| ("MUSIC_U".into(), value.into())));
        header
    }
}

/// JavaScript's `encodeURIComponent`, which also suits a form value.
pub fn uri_component_encode(value: &str) -> String {
    const KEPT: &AsciiSet = &NON_ALPHANUMERIC
        .remove(b'-').remove(b'_').remove(b'.').remove(b'!').remove(b'~').remove(b'*').remove(b'\'').remove(b'(').remove(b')');
    utf8_percent_encode(value, KEPT).to_string()
}

fn cookie_header(cookies: &BTreeMap<String, String>) -> String {
    let pairs: Vec<String> = cookies.iter().map(|(k, v)| format!("{}={}", uri_component_encode(k), uri_component_encode(v))).collect();
    pairs.join("; ")
}

fn login_expired(status: u16, code: Option<i64>) -> bool {
    status == 401 || matches!(code, Some(301 | 401))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn cloud_login_contract() {
        let cases: Vec<(u16, Option<i64>, bool)> = serde_json::from_str("[[200,301,true],[200,401,true],[401,null,true],[301,null,false],[200,200,false],[200,null,false],[403,403,false],[503,null,false]]").unwrap();
        for (status, code, expected) in cases {
            assert_eq!(login_expired(status, code), expected);
        }
    }

    fn context(cookies: &[(&str, &str)]) -> Context {
        let device = NeteaseDevice {
            device_id: "DEVICE".into(),
            nuid: "nuid".into(),
            nnid: "nuid,1".into(),
            wnmcid: "abcdef.1.01.0".into(),
            nmtid: "00Otest".into(),
        };
        let cookies = cookies.iter().map(|(k, v)| (k.to_string(), v.to_string())).collect();
        Context { credentials: NeteaseCredentials { cookies }, device: Arc::new(device) }
    }

    fn header<'a>(request: &'a PreparedRequest, name: &str) -> &'a str {
        &request.headers.iter().find(|(key, _)| *key == name).unwrap().1
    }

    #[test]
    fn weapi_request_shape() {
        let context = context(&[("MUSIC_U", "secret+value"), ("__csrf", "csrf123")]);
        let request = context.prepare("/api/song/enhance/player/url/v1", json!({"ids": "[1]"}), Crypto::Weapi, 0);
        assert_eq!(request.url, "https://music.163.com/weapi/song/enhance/player/url/v1");
        assert_eq!(header(&request, "Referer"), "https://music.163.com");
        assert!(!request.body.contains(['+', '/']));
        assert_eq!(request.body.split_once("&encSecKey=").unwrap().1.len(), 256);
        for cookie in ["MUSIC_U=secret%2Bvalue", "os=pc", "__remember_me=true", "deviceId=DEVICE", "_ntes_nnid=nuid%2C1"] {
            assert!(header(&request, "Cookie").contains(cookie), "{cookie}");
        }
    }

    #[test]
    fn eapi_request_shape() {
        let context = context(&[("MUSIC_U", "token"), ("__csrf", "csrf123")]);
        let now = 1_764_460_800_000;
        let request = context.prepare("/api/login/qrcode/unikey", json!({"type": 3}), Crypto::Eapi, now);
        assert_eq!(request.url, "https://interfacepc.music.163.com/eapi/login/qrcode/unikey");
        let params = request.body.strip_prefix("params=").unwrap();
        assert!(!params.is_empty() && params.chars().all(|c| c.is_ascii_digit() || ('A'..='F').contains(&c)));
        let header = context.eapi_header(now);
        assert_eq!([&header["buildver"], &header["MUSIC_U"], &header["__csrf"], &header["os"]], ["1764460800", "token", "csrf123", "pc"]);
        assert!(header["requestId"].starts_with("1764460800000_"));
    }

    #[test]
    fn encoding_matches_javascript() {
        assert_eq!(uri_component_encode("a b,c;!*'()~"), "a%20b%2Cc%3B!*'()~");
        assert_eq!(uri_component_encode("a+b/c=d"), "a%2Bb%2Fc%3Dd");
    }
}
