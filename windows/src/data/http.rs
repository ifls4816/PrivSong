//! One HTTP client for the whole app. TLS and certificates are Windows' own (Schannel), and so is
//! the proxy, so the app reaches what the browser on this PC reaches. Calls block: run them with
//! [`run`], never on the UI thread.

use reqwest::blocking::{Client, Response};
use std::io::Read;
use std::sync::LazyLock;
use std::time::Duration;

static CLIENT: LazyLock<Client> = LazyLock::new(|| {
    Client::builder()
        .user_agent(concat!("PrivSong/", env!("CARGO_PKG_VERSION"), " (Windows)"))
        .connect_timeout(Duration::from_secs(10))
        .timeout(Duration::from_secs(30))
        .pool_idle_timeout(Duration::from_secs(60))
        .build()
        .expect("Schannel is part of Windows")
});

pub fn client() -> &'static Client {
    &CLIENT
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
    blocks: std::collections::HashMap<u64, Vec<u8>>,
}

impl HttpByteSource {
    pub fn new(url: String) -> Self {
        Self { url, blocks: Default::default() }
    }

    fn fetch(&self, offset: u64, length: usize) -> Result<Vec<u8>, String> {
        let range = format!("bytes={offset}-{}", offset + length as u64 - 1);
        let mut response = client().get(&self.url).header("Range", range).send().map_err(describe)?;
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
