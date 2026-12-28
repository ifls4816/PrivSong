//! One HTTP client for the whole app. TLS and certificates are Windows' own (Schannel), and so is
//! the proxy, so the app reaches what the browser on this PC reaches. Calls block: run them with
//! [`run`], never on the UI thread.

use reqwest::blocking::{Client, ClientBuilder, Response};
use reqwest::header::{LOCATION, RANGE};
use reqwest::redirect::Policy;
use std::io::Read;
use std::sync::LazyLock;
use std::time::Duration;
use url::{Origin, Url};

fn builder() -> ClientBuilder {
    Client::builder()
        .user_agent(concat!("PrivSong/", env!("CARGO_PKG_VERSION"), " (Windows)"))
        .connect_timeout(Duration::from_secs(10))
        .timeout(Duration::from_secs(30))
        .pool_idle_timeout(Duration::from_secs(60))
}

static CLIENT: LazyLock<Client> = LazyLock::new(|| builder().build().expect("Schannel is part of Windows"));

/// Doesn't follow redirects, for requests that carry something only one server may see.
static DIRECT: LazyLock<Client> =
    LazyLock::new(|| builder().redirect(Policy::none()).build().expect("Schannel is part of Windows"));

pub fn client() -> &'static Client {
    &CLIENT
}

pub fn direct() -> &'static Client {
    &DIRECT
}

/// A header that says who is asking, and the only place it goes to: the scheme, host and port of the
/// server it's for.
#[derive(Clone, PartialEq)]
pub struct Credential {
    origin: Origin,
    name: &'static str,
    value: String,
}

/// Without the value: it's as good as a password.
impl std::fmt::Debug for Credential {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{} for {}", self.name, self.origin.ascii_serialization())
    }
}

impl Credential {
    pub fn new(server: &str, name: &'static str, value: String) -> Option<Self> {
        Some(Self { origin: Url::parse(server).ok()?.origin(), name, value })
    }

    fn header_for(&self, url: &str) -> Option<(&'static str, &str)> {
        let own = Url::parse(url).is_ok_and(|url| url.origin() == self.origin);
        own.then_some((self.name, self.value.as_str()))
    }
}

/// Asks for a file, all of it or a `range`. Redirects are followed here rather than by `client`, which
/// must not do it: each address gets the credential only if it's the server it belongs to. A file on a
/// cloud drive is redirected to the drive's own host, and the library's own rule lets a cookie through
/// when only the scheme changes.
pub fn get_file(client: &Client, url: &str, credential: Option<&Credential>, range: Option<&str>) -> reqwest::Result<Response> {
    let mut url = url.to_string();
    let mut redirects = 0;
    loop {
        let mut request = client.get(&url);
        if let Some((name, value)) = credential.and_then(|credential| credential.header_for(&url)) {
            request = request.header(name, value);
        }
        if let Some(range) = range {
            request = request.header(RANGE, range);
        }
        let response = request.send()?;
        let moved = response.status().is_redirection() && redirects < 10;
        let target = response
            .headers()
            .get(LOCATION)
            .filter(|_| moved)
            .and_then(|target| std::str::from_utf8(target.as_bytes()).ok())
            .and_then(|target| response.url().join(target).ok());
        let Some(target) = target else { return Ok(response) };
        url = target.into();
        redirects += 1;
    }
}

/// Runs blocking work off the UI thread.
pub async fn run<T: Send + 'static>(work: impl FnOnce() -> T + Send + 'static) -> T {
    smol::unblock(work).await
}

/// What went wrong on the way, in words for the user. The URL is left out: it can carry the token.
pub fn describe(error: reqwest::Error) -> String {
    if error.is_timeout() {
        return "连接超时，请稍后重试".into();
    }
    if error.is_connect() {
        return "无法连接服务器，请检查地址和网络".into();
    }
    format!("网络连接中断：{}", error.without_url())
}

/// Random access to a file, e.g. over HTTP range requests. Returns fewer bytes at the end of it.
pub trait ByteSource {
    fn read(&mut self, offset: u64, length: usize) -> Result<Vec<u8>, String>;
}

const BLOCK: usize = 64 * 1024;

/// Reads a remote file with range requests, 64 KB blocks at a time so walking a tag's small
/// headers doesn't cost a request each.
pub struct HttpByteSource {
    url: String,
    credential: Option<Credential>,
    blocks: std::collections::HashMap<u64, Vec<u8>>,
}

impl HttpByteSource {
    pub fn new(url: String, credential: Option<Credential>) -> Self {
        Self { url, credential, blocks: Default::default() }
    }

    fn fetch(&self, offset: u64, length: usize) -> Result<Vec<u8>, String> {
        let range = format!("bytes={offset}-{}", offset + length as u64 - 1);
        let mut response = get_file(direct(), &self.url, self.credential.as_ref(), Some(&range)).map_err(describe)?;
        if response.status().as_u16() == 416 {
            return Ok(Vec::new());
        }
        if !response.status().is_success() {
            return Err(format!("HTTP {}", response.status().as_u16()));
        }
        // A server that ignores Range sends the whole file: skip to the offset, read what's needed.
        if response.status().as_u16() == 200 && offset > 0 {
            std::io::copy(&mut Read::take(&mut response, offset), &mut std::io::sink()).map_err(|error| error.to_string())?;
        }
        read_up_to(response, length)
    }
}

fn read_up_to(response: Response, length: usize) -> Result<Vec<u8>, String> {
    let mut bytes = Vec::with_capacity(length.min(BLOCK));
    response.take(length as u64).read_to_end(&mut bytes).map_err(|error| error.to_string())?;
    Ok(bytes)
}

impl ByteSource for HttpByteSource {
    fn read(&mut self, offset: u64, length: usize) -> Result<Vec<u8>, String> {
        if length > BLOCK {
            return self.fetch(offset, length);
        }
        let mut out = Vec::with_capacity(length);
        let end = offset + length as u64;
        let mut at = offset;
        while at < end {
            let start = at / BLOCK as u64 * BLOCK as u64;
            if !self.blocks.contains_key(&start) {
                let block = self.fetch(start, BLOCK)?;
                self.blocks.insert(start, block);
            }
            let block = &self.blocks[&start];
            let from = (at - start) as usize;
            if from >= block.len() {
                break;
            }
            let take = (block.len() - from).min((end - at) as usize);
            out.extend_from_slice(&block[from..from + take]);
            at += take as u64;
            if block.len() < BLOCK {
                break;
            }
        }
        Ok(out)
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use std::io::{BufRead, BufReader, Write};
    use std::net::TcpListener;
    use std::sync::{Arc, Mutex};

    /// A server that answers each request, its head and body as they came, with `reply`; the log has
    /// all of them. Header names arrive in lower case.
    pub fn serve(reply: impl Fn(&str) -> String + Send + Sync + 'static) -> (String, Arc<Mutex<Vec<String>>>) {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let address = format!("http://{}/", listener.local_addr().unwrap());
        let (log, reply) = (Arc::new(Mutex::new(Vec::new())), Arc::new(reply));
        let requests = log.clone();
        std::thread::spawn(move || {
            for socket in listener.incoming() {
                let (reply, requests) = (reply.clone(), requests.clone());
                std::thread::spawn(move || {
                    let mut reader = BufReader::new(socket.unwrap());
                    let mut request = String::new();
                    while !request.ends_with("\r\n\r\n") {
                        if reader.read_line(&mut request).unwrap_or(0) == 0 {
                            return;
                        }
                    }
                    let length = request.lines().find_map(|line| line.strip_prefix("content-length: ")?.parse().ok()).unwrap_or(0);
                    let mut body = vec![0; length];
                    reader.read_exact(&mut body).unwrap();
                    request.push_str(std::str::from_utf8(&body).unwrap());
                    let answer = reply(&request);
                    requests.lock().unwrap().push(request);
                    let _ = reader.get_mut().write_all(answer.as_bytes());
                });
            }
        });
        (address, log)
    }

    pub fn file(text: &str) -> String {
        format!("HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{text}", text.len())
    }

    pub fn redirect(to: &str) -> String {
        format!("HTTP/1.1 302 Found\r\nLocation: {to}\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
    }

    #[test]
    fn a_credential_goes_to_its_own_server_only() {
        let credential = Credential::new("http://nas.local:5666/", "Cookie", "music-token=t".into()).unwrap();
        for own in ["http://nas.local:5666/music/api/v1/track/stream?guid=1", "http://NAS.local:5666/x"] {
            assert_eq!(credential.header_for(own), Some(("Cookie", "music-token=t")), "{own}");
        }
        for other in ["https://nas.local:5666/x", "http://nas.local/x", "http://nas.local:5667/x", "http://nas.local.evil.com:5666/x", "http://cdn.example.com/x", "nonsense"] {
            assert_eq!(credential.header_for(other), None, "{other}");
        }
        assert!(!format!("{credential:?}").contains("music-token"));
        // A default port is the same whether or not it's written out.
        let credential = Credential::new("https://nas.example.com/", "Cookie", "c".into()).unwrap();
        assert!(credential.header_for("https://nas.example.com:443/x").is_some());
    }

    #[test]
    fn a_redirect_to_another_host_leaves_the_cookie_behind() {
        let (drive, drive_log) = serve(|_| file("song"));
        let away = format!("{drive}cloud/song.mp3");
        // Once within the server, which keeps the cookie, then away to the drive.
        let (server, server_log) = serve(move |head| if head.starts_with("GET /stream") { redirect("/moved") } else { redirect(&away) });
        let credential = Credential::new(&server, "Cookie", "music-token=secret".into());
        let response = get_file(direct(), &format!("{server}stream"), credential.as_ref(), Some("bytes=0-3")).unwrap();
        assert_eq!(response.text().unwrap(), "song");
        let server_log = server_log.lock().unwrap();
        assert_eq!(server_log.len(), 2);
        assert!(server_log.iter().all(|head| head.contains("cookie: music-token=secret")));
        let drive_log = drive_log.lock().unwrap();
        assert_eq!(drive_log.len(), 1);
        assert!(!drive_log[0].contains("cookie") && drive_log[0].contains("range: bytes=0-3"), "{}", drive_log[0]);
    }

    #[test]
    fn redirects_that_go_round_come_to_an_end() {
        let (server, log) = serve(|_| redirect("/again"));
        assert_eq!(get_file(direct(), &server, None, None).unwrap().status().as_u16(), 302);
        assert_eq!(log.lock().unwrap().len(), 11);
    }
}
