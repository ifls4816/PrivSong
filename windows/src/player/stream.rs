//! A song's file the way Windows' decoders read it, downloaded by the app and kept in memory. Given
//! the URL instead, Windows would download it itself and leave copies in the user's INetCache.
//!
//! A thread fetches ahead of the reading, in requests of a few megabytes. A dropped connection only
//! means asking again from where it broke, so it's heard only if it outlasts what's in memory.

use crate::data::http::{Credential, describe, get_file};
use reqwest::StatusCode;
use reqwest::blocking::{Client, Response};
use reqwest::header::{CONTENT_RANGE, CONTENT_TYPE, HeaderMap};
use reqwest::redirect::Policy;
use std::collections::BTreeMap;
use std::io::Read;
use std::ops::Range;
use std::sync::atomic::{AtomicU64, Ordering::Relaxed};
use std::sync::{Arc, Condvar, LazyLock, Mutex, MutexGuard};
use std::time::{Duration, Instant};
use windows::Foundation::{IClosable, IClosable_Impl};
use windows::Storage::Streams::*;
use windows::Win32::Foundation::{E_ABORT, E_FAIL, E_NOTIMPL};
use windows::Win32::System::WinRT::IBufferByteAccess;
use windows::core::{AgileReference, Error, HRESULT, Interface, Ref, Result, implement};
use windows_future::{IAsyncOperation, IAsyncOperationWithProgress};

/// What's kept and dropped at a time.
const BLOCK: u64 = 64 << 10;
/// The most one request asks for. Read to its end, it leaves the connection open for the next.
const LEG: u64 = 4 << 20;
/// The next request goes out when less than this is left to read.
const AHEAD: u64 = 8 << 20;
/// The most a song takes in memory. A longer one loses what has been played.
const KEEP: u64 = 24 << 20;
/// A reading elsewhere this close to where the download is just waits for it.
const NEAR: u64 = 1 << 20;
/// Refusals in a row before a song is given up. Connections are retried for as long as it's open.
const REFUSALS: u32 = 3;
/// WinINet's timeout, which the engine counts as an unreachable server.
const TIMED_OUT: HRESULT = HRESULT(0x8007_2EE2_u32 as i32);

/// Its timeout is for each step rather than a whole request: shorter than the time after which the
/// player calls a song stuck, so asking again comes first. Redirects are followed by `get_file`.
static CLIENT: LazyLock<Client> = LazyLock::new(|| {
    Client::builder()
        .user_agent(concat!("PrivSong/", env!("CARGO_PKG_VERSION"), " (Windows)"))
        .timeout(Duration::from_secs(6))
        .redirect(Policy::none())
        .build()
        .expect("Schannel is part of Windows")
});

/// Why a stream didn't open. `unreachable`: nothing answered, as opposed to a refusal.
#[derive(Debug)]
pub struct Trouble {
    pub unreachable: bool,
    pub reason: String,
}

impl From<reqwest::Error> for Trouble {
    fn from(error: reqwest::Error) -> Self {
        Self { unreachable: true, reason: describe(error) }
    }
}

impl From<Error> for Trouble {
    fn from(error: Error) -> Self {
        Self { unreachable: false, reason: error.message() }
    }
}

pub fn refused(reason: impl Into<String>) -> Trouble {
    Trouble { unreachable: false, reason: reason.into() }
}

#[derive(Default)]
struct State {
    /// By number, `BLOCK` bytes each but for the file's last.
    blocks: BTreeMap<u64, Vec<u8>>,
    /// Where the last reading got to.
    at: u64,
    /// Blocks that readings are waiting for, oldest first.
    waiting: Vec<u64>,
    refused: bool,
    closed: bool,
}

struct Shared {
    url: String,
    credential: Option<Credential>,
    size: u64,
    state: Mutex<State>,
    /// A block came, a reading moved on or waits, or the stream was closed.
    changed: Condvar,
}

impl State {
    /// What to fetch next: what a reading waits for, or else what comes after the last one.
    fn wanted(&self, size: u64) -> Option<Range<u64>> {
        let missing = |block: &u64| !self.blocks.contains_key(block);
        let ahead = (self.at + AHEAD).min(size).div_ceil(BLOCK);
        let first = self.waiting.iter().copied().find(missing).or_else(|| (self.at / BLOCK..ahead).find(missing))?;
        let start = first * BLOCK;
        // Up to what's already here.
        let known = self.blocks.range(first..).next().map_or(size, |(block, _)| block * BLOCK);
        Some(start..known.min(start + LEG).min(size))
    }

    /// Whether a reading waits for something a download at `at` won't come to soon.
    fn needed_elsewhere(&self, at: u64) -> bool {
        let soon = at / BLOCK..(at + NEAR) / BLOCK;
        self.waiting.iter().any(|block| !self.blocks.contains_key(block) && !soon.contains(block))
    }

    /// Drops what has been played, then what's far ahead. Files keep their index at the start or the
    /// end, so both stay.
    fn make_room(&mut self, size: u64) {
        let (here, last) = (self.at / BLOCK, size.div_ceil(BLOCK));
        let middle = |block: &u64| *block >= 8 && *block + 8 < last;
        while self.blocks.len() as u64 * BLOCK > KEEP {
            let played = self.blocks.keys().copied().find(|block| *block + NEAR / BLOCK < here && middle(block));
            let far = || self.blocks.keys().rev().copied().find(|block| *block > here + (AHEAD + LEG) / BLOCK && middle(block));
            let Some(block) = played.or_else(far) else { return };
            self.blocks.remove(&block);
        }
    }
}

impl Shared {
    fn state(&self) -> MutexGuard<'_, State> {
        self.state.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    fn has(&self, range: &Range<u64>) -> bool {
        let state = self.state();
        (range.start / BLOCK..range.end.div_ceil(BLOCK)).all(|block| state.blocks.contains_key(&block))
    }

    /// Fills `out` from `offset`, all of which is inside the file. Waits for what isn't here yet.
    fn read(&self, offset: u64, out: &mut [u8]) -> Result<()> {
        let give_up = Instant::now() + Duration::from_secs(30);
        let mut state = self.state();
        let mut done = 0;
        while done < out.len() {
            let at = offset + done as u64;
            state.at = at;
            let block = at / BLOCK;
            if let Some(bytes) = state.blocks.get(&block) {
                let from = (at % BLOCK) as usize;
                let length = (bytes.len() - from).min(out.len() - done);
                out[done..done + length].copy_from_slice(&bytes[from..from + length]);
                done += length;
                continue;
            }
            if state.closed || state.refused || Instant::now() > give_up {
                let code = if state.closed { E_ABORT } else if state.refused { E_FAIL } else { TIMED_OUT };
                return Err(code.into());
            }
            state.waiting.push(block);
            self.changed.notify_all();
            state = self.changed.wait_timeout(state, Duration::from_secs(1)).unwrap_or_else(|poisoned| poisoned.into_inner()).0;
            if let Some(place) = state.waiting.iter().position(|other| *other == block) {
                state.waiting.remove(place);
            }
        }
        state.at = offset + out.len() as u64;
        drop(state);
        self.changed.notify_all();
        Ok(())
    }

    fn request(&self, range: &Range<u64>) -> std::result::Result<Response, Trouble> {
        ask(&self.url, self.credential.as_ref(), range).and_then(|response| match total(response.status(), response.headers(), response.content_length()) {
            // Another file has taken its place.
            Some(size) if size != self.size => Err(refused("服务器上的文件变了")),
            _ => Ok(response),
        })
    }

    /// Stores what `response` brings of `range`, until all of it is here or it's needed elsewhere.
    fn receive(&self, mut response: Response, range: Range<u64>) -> std::io::Result<()> {
        let mut at = range.start;
        let mut end = range.end;
        if response.status() == StatusCode::OK {
            // The server knows no ranges and sends everything: pass over what comes before, and
            // keep on, as asking again would start from the beginning.
            std::io::copy(&mut (&mut response).take(at), &mut std::io::sink())?;
            end = self.size;
        }
        while at < end {
            let mut bytes = vec![0; BLOCK.min(self.size - at) as usize];
            response.read_exact(&mut bytes)?;
            let mut state = self.state();
            state.blocks.insert(at / BLOCK, bytes);
            at += BLOCK;
            state.make_room(self.size);
            self.changed.notify_all();
            while !state.closed && !state.needed_elsewhere(at) && at > state.at + AHEAD + LEG {
                state = self.changed.wait(state).unwrap_or_else(|poisoned| poisoned.into_inner());
            }
            if state.closed || state.needed_elsewhere(at) {
                break;
            }
        }
        Ok(())
    }

    fn download(&self, first: Response) {
        let mut first = Some(first);
        let (mut failures, mut refusals) = (0, 0);
        loop {
            let range = {
                let mut state = self.state();
                loop {
                    if state.closed {
                        return;
                    }
                    match state.wanted(self.size) {
                        Some(range) => break range,
                        None => state = self.changed.wait(state).unwrap_or_else(|poisoned| poisoned.into_inner()),
                    }
                }
            };
            // The answer that opened the stream starts at the beginning.
            let response = first.take().filter(|_| range.start == 0).map_or_else(|| self.request(&range), Ok);
            let received = response.and_then(|response| {
                refusals = 0;
                self.receive(response, range).map_err(|error| Trouble { unreachable: true, reason: error.to_string() })
            });
            let Err(trouble) = received else {
                failures = 0;
                continue;
            };
            failures += 1;
            refusals = if trouble.unreachable { 0 } else { refusals + 1 };
            log::warn!("downloading a song broke off ({failures}): {}", trouble.reason);
            let mut state = self.state();
            if refusals == REFUSALS {
                state.refused = true;
                self.changed.notify_all();
                return;
            }
            // At once the first time: a connection left open may just have gone stale.
            let until = Instant::now() + Duration::from_millis(500) * (failures - 1).min(6);
            while !state.closed && Instant::now() < until {
                let left = until.saturating_duration_since(Instant::now());
                state = self.changed.wait_timeout(state, left).unwrap_or_else(|poisoned| poisoned.into_inner()).0;
            }
        }
    }
}

fn ask(url: &str, credential: Option<&Credential>, range: &Range<u64>) -> std::result::Result<Response, Trouble> {
    let response = get_file(&CLIENT, url, credential, Some(&format!("bytes={}-{}", range.start, range.end - 1)))?;
    match response.status() {
        status if status.is_success() => Ok(response),
        status => Err(refused(format!("服务器返回错误 {}", status.as_u16()))),
    }
}

/// The whole file's size, from the answer to a request for part of it.
fn total(status: StatusCode, headers: &HeaderMap, length: Option<u64>) -> Option<u64> {
    if status == StatusCode::PARTIAL_CONTENT {
        return headers.get(CONTENT_RANGE)?.to_str().ok()?.rsplit('/').next()?.trim().parse().ok();
    }
    length
}

/// Stops the download when the last stream over it is gone.
struct Download(Arc<Shared>);

impl Drop for Download {
    fn drop(&mut self) {
        self.0.state().closed = true;
        self.0.changed.notify_all();
    }
}

#[implement(IRandomAccessStream, IInputStream, IOutputStream, IClosable)]
struct SongStream {
    download: Arc<Download>,
    at: AtomicU64,
}

/// Opens the file at `url`, and tells its type as the server names it. Its server sees the
/// `credential` with each request. Blocks until it answers.
pub fn open(url: &str, credential: Option<&Credential>) -> std::result::Result<(IRandomAccessStream, String), Trouble> {
    let response = ask(url, credential, &(0..LEG))?;
    let size = total(response.status(), response.headers(), response.content_length()).filter(|size| *size > 0);
    let size = size.ok_or_else(|| refused("服务器没有给出文件大小"))?;
    let kind = response.headers().get(CONTENT_TYPE).and_then(|kind| kind.to_str().ok()).unwrap_or_default();
    let kind = kind.split(';').next().unwrap_or_default().trim().to_string();
    let shared = Arc::new(Shared { url: url.into(), credential: credential.cloned(), size, state: Default::default(), changed: Condvar::new() });
    let downloading = shared.clone();
    std::thread::Builder::new()
        .name("song".into())
        .spawn(move || downloading.download(response))
        .map_err(|error| refused(error.to_string()))?;
    Ok((SongStream { download: Arc::new(Download(shared)), at: AtomicU64::new(0) }.into(), kind))
}

impl SongStream {
    fn another(&self, position: u64) -> SongStream {
        SongStream { download: self.download.clone(), at: AtomicU64::new(position) }
    }
}

impl IInputStream_Impl for SongStream_Impl {
    fn ReadAsync(&self, buffer: Ref<IBuffer>, count: u32, _: InputStreamOptions) -> Result<IAsyncOperationWithProgress<IBuffer, u32>> {
        let buffer = buffer.ok()?;
        let shared = self.download.0.clone();
        let start = self.at.load(Relaxed).min(shared.size);
        let range = start..(start + count.min(buffer.Capacity()?) as u64).min(shared.size);
        self.at.store(range.end, Relaxed);
        if shared.has(&range) {
            return Ok(IAsyncOperationWithProgress::ready(fill(buffer, &shared, range)));
        }
        let buffer = AgileReference::new(buffer)?;
        Ok(IAsyncOperationWithProgress::spawn(move || fill(&buffer.resolve()?, &shared, range)))
    }
}

/// Reads `range` into `buffer`, which has room for it.
fn fill(buffer: &IBuffer, shared: &Shared, range: Range<u64>) -> Result<IBuffer> {
    let length = (range.end - range.start) as usize;
    // A buffer holds at least `Capacity` bytes, and is this reading's alone until it's done.
    let out = unsafe { std::slice::from_raw_parts_mut(buffer.cast::<IBufferByteAccess>()?.Buffer()?, length) };
    shared.read(range.start, out)?;
    buffer.SetLength(length as u32)?;
    Ok(buffer.clone())
}

impl IOutputStream_Impl for SongStream_Impl {
    fn WriteAsync(&self, _: Ref<IBuffer>) -> Result<IAsyncOperationWithProgress<u32, u32>> {
        Err(E_NOTIMPL.into())
    }

    fn FlushAsync(&self) -> Result<IAsyncOperation<bool>> {
        Err(E_NOTIMPL.into())
    }
}

impl IClosable_Impl for SongStream_Impl {
    /// Others may read the same download: it ends with the last of them.
    fn Close(&self) -> Result<()> {
        Ok(())
    }
}

impl IRandomAccessStream_Impl for SongStream_Impl {
    fn Size(&self) -> Result<u64> {
        Ok(self.download.0.size)
    }

    fn SetSize(&self, _: u64) -> Result<()> {
        Err(E_NOTIMPL.into())
    }

    fn GetInputStreamAt(&self, position: u64) -> Result<IInputStream> {
        Ok(self.another(position).into())
    }

    fn GetOutputStreamAt(&self, _: u64) -> Result<IOutputStream> {
        Err(E_NOTIMPL.into())
    }

    fn Position(&self) -> Result<u64> {
        Ok(self.at.load(Relaxed))
    }

    fn Seek(&self, position: u64) -> Result<()> {
        self.at.store(position, Relaxed);
        Ok(())
    }

    fn CloneStream(&self) -> Result<IRandomAccessStream> {
        Ok(self.another(0).into())
    }

    fn CanRead(&self) -> Result<bool> {
        Ok(true)
    }

    fn CanWrite(&self) -> Result<bool> {
        Ok(false)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::{BufRead, BufReader, Write};
    use std::net::TcpListener;
    use std::sync::atomic::{AtomicBool, AtomicUsize};

    #[derive(Clone, Copy, PartialEq)]
    enum Manner {
        Ranges,
        /// Always sends the whole file.
        Whole,
        /// Breaks every connection off after 300 KB.
        Drops,
        /// Answers the first request only.
        RefusesLater,
    }

    struct Server {
        url: String,
        requests: Arc<AtomicUsize>,
        /// Requests that came with a cookie.
        cookies: Arc<AtomicUsize>,
        down: Arc<AtomicBool>,
    }

    fn byte(at: u64) -> u8 {
        (at.wrapping_mul(2_654_435_761) >> 13) as u8
    }

    fn serve(size: u64, manner: Manner) -> Server {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let url = format!("http://{}/song", listener.local_addr().unwrap());
        let (requests, down) = (Arc::new(AtomicUsize::new(0)), Arc::new(AtomicBool::new(false)));
        let cookies = Arc::new(AtomicUsize::new(0));
        let (counted, broken, seen) = (requests.clone(), down.clone(), cookies.clone());
        std::thread::spawn(move || {
            for socket in listener.incoming() {
                let (mut socket, requests, down, cookies) = (socket.unwrap(), counted.clone(), broken.clone(), seen.clone());
                std::thread::spawn(move || {
                    let mut lines = BufReader::new(socket.try_clone().unwrap()).lines();
                    let mut range = None;
                    loop {
                        let Some(Ok(line)) = lines.next() else { return };
                        if let Some(asked) = line.to_lowercase().strip_prefix("range: bytes=") {
                            let (start, end) = asked.split_once('-').unwrap();
                            range = Some((start.parse::<u64>().unwrap(), end.parse::<u64>().unwrap()));
                        }
                        if line.to_lowercase().starts_with("cookie:") {
                            cookies.fetch_add(1, Relaxed);
                        }
                        if !line.is_empty() {
                            continue;
                        }
                        let number = requests.fetch_add(1, Relaxed);
                        if down.load(Relaxed) {
                            return;
                        }
                        if manner == Manner::RefusesLater && number > 0 {
                            let _ = write!(socket, "HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\n\r\n");
                            continue;
                        }
                        let (start, end) = match range.take().filter(|_| manner != Manner::Whole) {
                            Some((start, end)) => (start, (end + 1).min(size)),
                            None => (0, size),
                        };
                        let head = if manner == Manner::Whole {
                            "200 OK\r\n".to_string()
                        } else {
                            format!("206 Partial Content\r\nContent-Range: bytes {start}-{}/{size}\r\n", end - 1)
                        };
                        let _ = write!(socket, "HTTP/1.1 {head}Content-Type: audio/flac; x=y\r\nContent-Length: {}\r\n\r\n", end - start);
                        let sent = if manner == Manner::Drops { end.min(start + 300_000) } else { end };
                        let body: Vec<u8> = (start..sent).map(byte).collect();
                        if socket.write_all(&body).is_err() || sent < end {
                            return;
                        }
                    }
                });
            }
        });
        Server { url, requests, cookies, down }
    }

    fn read(stream: &IRandomAccessStream, from: u64, count: u32) -> Result<Vec<u8>> {
        stream.Seek(from)?;
        let buffer = Buffer::Create(count)?;
        let buffer = stream.ReadAsync(&buffer, count, InputStreamOptions::None)?.join()?;
        let mut bytes = vec![0; buffer.Length()? as usize];
        DataReader::FromBuffer(&buffer)?.ReadBytes(&mut bytes)?;
        Ok(bytes)
    }

    fn check(stream: &IRandomAccessStream, size: u64, from: u64, count: u32) {
        let bytes = read(stream, from, count).unwrap();
        assert_eq!(bytes.len() as u64, (count as u64).min(size.saturating_sub(from)), "at {from}");
        assert!(bytes.iter().zip(from..).all(|(got, at)| *got == byte(at)), "wrong bytes at {from}");
    }

    #[test]
    fn reads_anywhere_whatever_the_server_does() {
        for manner in [Manner::Ranges, Manner::Whole, Manner::Drops] {
            let size = 6_000_123;
            let server = serve(size, manner);
            let (stream, kind) = open(&server.url, None).unwrap();
            assert_eq!((stream.Size().unwrap(), kind.as_str()), (size, "audio/flac"));
            // The head, the index at the end, then the music, a jump back, and past the end.
            for (from, count) in [(0, 100), (size - 70_000, 70_000), (100, 200_000), (4_000_000, 1_000_000), (65_535, 2), (size - 5, 100), (size, 10)] {
                check(&stream, size, from, count);
            }
            check(&stream.CloneStream().unwrap(), size, 1_000_000, 10);
            assert_eq!(stream.Position().unwrap(), size);
        }
    }

    #[test]
    fn plays_a_long_file_through_within_its_memory() {
        let size = 40 << 20;
        let server = serve(size, Manner::Ranges);
        let (stream, _) = open(&server.url, None).unwrap();
        for part in 0..size / (1 << 20) {
            check(&stream, size, part << 20, 1 << 20);
        }
        // Whole requests, one after the other: nothing is fetched twice.
        assert_eq!(server.requests.load(Relaxed) as u64, size / LEG);
        check(&stream, size, 5 << 20, 1000);
    }

    #[test]
    fn keeps_what_matters_when_room_is_short() {
        let size = 200 << 20;
        let mut state = State { at: 100 << 20, ..Default::default() };
        let blocks = [0, 7, 8, 1500, 1590, 1600, 1700, 3000, 3191, 3192, 3199];
        state.blocks = (2000..2000 + KEEP / BLOCK).chain(blocks).map(|block| (block, Vec::new())).collect();
        state.make_room(size);
        assert_eq!(state.blocks.len() as u64, KEEP / BLOCK);
        // Gone: what was played, then the farthest ahead. Kept: both ends, and around the reading.
        assert!([0, 7, 1590, 1600, 1700, 3192, 3199].iter().all(|block| state.blocks.contains_key(block)));
        assert!([8, 1500, 3000, 3191].iter().all(|block| !state.blocks.contains_key(block)));
    }

    #[test]
    fn rides_out_a_lost_connection_but_not_a_refusal() {
        let size = 30 << 20;
        let server = serve(size, Manner::Ranges);
        let (stream, _) = open(&server.url, None).unwrap();
        check(&stream, size, 0, 1000);
        server.down.store(true, Relaxed);
        let (back, down) = (Instant::now() + Duration::from_millis(900), server.down.clone());
        std::thread::spawn(move || {
            std::thread::sleep(back.saturating_duration_since(Instant::now()));
            down.store(false, Relaxed);
        });
        check(&stream, size, 25 << 20, 1000);
        assert!(Instant::now() >= back);

        let server = serve(size, Manner::RefusesLater);
        let (stream, _) = open(&server.url, None).unwrap();
        check(&stream, size, 0, 1000);
        assert_eq!(read(&stream, 25 << 20, 1000).unwrap_err().code(), E_FAIL);
        assert!(!open(&server.url, None).unwrap_err().unreachable);
        assert!(open("http://127.0.0.1:9/", None).unwrap_err().unreachable);
    }

    #[test]
    fn every_part_of_a_redirected_song_is_fetched_without_the_cookie() {
        use crate::data::http::tests::{redirect, serve as answer};
        let size = 9_000_000;
        let drive = serve(size, Manner::Ranges);
        let away = drive.url.clone();
        let (server, log) = answer(move |_| redirect(&away));
        let credential = Credential::new(&server, "Cookie", "music-token=secret".into()).unwrap();
        let (stream, _) = open(&format!("{server}stream"), Some(&credential)).unwrap();
        check(&stream, size, 8_000_000, 100_000);
        check(&stream, size, 0, 100_000);
        // Each request starts at the server again, as the address it gives may not last.
        let log = log.lock().unwrap();
        assert!(log.len() >= 2 && log.iter().all(|request| request.contains("cookie: music-token=secret")));
        assert_eq!(drive.cookies.load(Relaxed), 0);
    }

    #[test]
    fn stops_downloading_when_nobody_reads() {
        let server = serve(60 << 20, Manner::Ranges);
        let (stream, _) = open(&server.url, None).unwrap();
        let shared = {
            let inner: &SongStream = unsafe { windows::core::AsImpl::as_impl(&stream) };
            Arc::downgrade(&inner.download.0)
        };
        let until = |done: &dyn Fn() -> bool| {
            let deadline = Instant::now() + Duration::from_secs(5);
            while !done() && Instant::now() < deadline {
                std::thread::sleep(Duration::from_millis(10));
            }
        };
        until(&|| server.requests.load(Relaxed) as u64 == AHEAD / LEG);
        std::thread::sleep(Duration::from_millis(300));
        assert_eq!(server.requests.load(Relaxed) as u64, AHEAD / LEG);
        let ahead = shared.upgrade().unwrap().state().blocks.len() as u64 * BLOCK;
        assert!((AHEAD..=AHEAD + LEG).contains(&ahead), "{ahead} bytes ahead of the first reading");
        drop(stream);
        until(&|| shared.strong_count() == 0);
        assert_eq!(shared.strong_count(), 0);
    }
}
