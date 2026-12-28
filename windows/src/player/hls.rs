//! A song's transcode: an HLS playlist and the segments it names. Windows plays them, but asks for
//! them without the session's cookie and can't be given one, so for a server that wants it the app
//! does the asking (see `engine::hls_item`).

use super::stream::{Trouble, refused};
use crate::data::http::{Credential, direct, get_file};
use std::time::{Duration, Instant};
use url::Url;

/// How long to wait for the server to finish writing the playlist.
const PATIENCE: Duration = Duration::from_secs(20);
/// Between two looks at something that isn't there yet.
const PAUSE: Duration = Duration::from_millis(500);
/// How often to ask for a segment before giving up on it.
const TRIES: u32 = 6;

/// The file at `url`, and the address it came from in the end.
fn get(url: &str, credential: Option<&Credential>) -> Result<(String, Vec<u8>), Trouble> {
    let response = get_file(direct(), url, credential, None)?;
    if !response.status().is_success() {
        return Err(refused(format!("服务器返回错误 {}", response.status().as_u16())));
    }
    let address = response.url().to_string();
    Ok((address, response.bytes()?.to_vec()))
}

/// The first playlist that a playlist of playlists names, or None for one of segments.
fn variant(playlist: &[u8], address: &str) -> Option<String> {
    let text = String::from_utf8_lossy(playlist);
    let mut lines = text.lines().map(str::trim).skip_while(|line| !line.starts_with("#EXT-X-STREAM-INF"));
    let named = lines.find(|line| !line.is_empty() && !line.starts_with('#'))?;
    Some(Url::parse(address).ok()?.join(named).ok()?.into())
}

/// The server is still adding segments.
fn is_growing(playlist: &[u8]) -> bool {
    let text = String::from_utf8_lossy(playlist);
    text.contains("#EXTM3U") && !text.contains("#EXT-X-ENDLIST")
}

/// The playlist, and the address its segments are relative to. Blocks.
pub fn open(url: &str, credential: Option<&Credential>) -> Result<(String, Vec<u8>), Trouble> {
    let (mut address, mut playlist) = get(url, credential)?;
    if credential.is_none() {
        // Windows finds its way from here by itself.
        return Ok((address, playlist));
    }
    // It would fetch the playlist this one names before there's a way to help it.
    if let Some(named) = variant(&playlist, &address) {
        (address, playlist) = get(&named, credential)?;
    }
    // A growing one it takes for a live broadcast, without a length and with little room to seek.
    let give_up = Instant::now() + PATIENCE;
    while is_growing(&playlist) && Instant::now() < give_up {
        std::thread::sleep(PAUSE);
        playlist = get(&address, credential)?.1;
    }
    Ok((address, playlist))
}

/// A segment, or whatever else Windows wants on the way. One that isn't converted yet and a
/// connection that broke get a few more tries. Blocks.
pub fn part(url: &str, credential: &Credential) -> Result<Vec<u8>, Trouble> {
    for _ in 1..TRIES {
        match get(url, Some(credential)) {
            Ok((_, bytes)) => return Ok(bytes),
            Err(trouble) => log::debug!("a segment didn't come: {}", trouble.reason),
        }
        std::thread::sleep(PAUSE);
    }
    get(url, Some(credential)).map(|(_, bytes)| bytes)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::data::http::tests::{file, serve};
    use std::sync::atomic::{AtomicUsize, Ordering::Relaxed};

    const SEGMENTS: &str = "#EXTM3U\n#EXT-X-MAP:URI=\"init.mp4\"\n#EXTINF:5.0,\nseg0.m4s\n";

    fn credential(server: &str) -> Credential {
        Credential::new(server, "Cookie", "music-token=t".into()).unwrap()
    }

    #[test]
    fn a_playlist_is_waited_for_until_it_is_whole() {
        let looks = AtomicUsize::new(0);
        let (server, log) = serve(move |_| if looks.fetch_add(1, Relaxed) < 2 { file(SEGMENTS) } else { file(&format!("{SEGMENTS}#EXT-X-ENDLIST\n")) });
        let url = format!("{server}hls/preset.m3u8");
        let (address, playlist) = open(&url, Some(&credential(&server))).unwrap();
        assert!(address == url && playlist.ends_with(b"#EXT-X-ENDLIST\n"));
        let log = log.lock().unwrap();
        assert!(log.len() == 3 && log.iter().all(|request| request.contains("cookie: music-token=t")));
    }

    #[test]
    fn a_playlist_of_playlists_leads_to_the_one_it_names() {
        let (server, _) = serve(|request| {
            if request.starts_with("GET /hls/low/") {
                file(&format!("{SEGMENTS}#EXT-X-ENDLIST\n"))
            } else {
                file("#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=900000\nlow/index.m3u8\n")
            }
        });
        let url = format!("{server}hls/preset.m3u8");
        assert_eq!(open(&url, Some(&credential(&server))).unwrap().0, format!("{server}hls/low/index.m3u8"));
        // Without a credential Windows does that itself.
        assert_eq!(open(&url, None).unwrap().0, url);
    }

    #[test]
    fn a_segment_may_be_late() {
        let looks = AtomicUsize::new(0);
        let missing = "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
        let (server, _) = serve(move |_| if looks.fetch_add(1, Relaxed) == 0 { missing.to_string() } else { file("music") });
        assert_eq!(part(&format!("{server}seg0.m4s"), &credential(&server)).unwrap(), b"music");
    }
}
