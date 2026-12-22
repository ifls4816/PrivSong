//! Covers: kept on disk so they don't come over the network again, and decoded in memory at the
//! size they're shown at, the least recently shown leaving first.

use super::{app, library::Library};
use crate::data::http;
use crate::data::storage;
use crate::netease::crypto::md5_hex;
use gpui_kit::*;
use image::{Frame, RgbaImage, imageops};
use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::Arc;
use std::time::{Instant, SystemTime};

const MEMORY_LIMIT: usize = 160 * 1024 * 1024;
const DISK_LIMIT: u64 = 400 * 1024 * 1024;
const LOADERS: usize = 8;

enum Entry {
    Waiting(Vec<EntityId>),
    Ready { image: Arc<RenderImage>, bytes: usize, used: u64, since: Instant },
    Missing,
}

#[derive(Clone, PartialEq, Eq, Hash)]
struct Key {
    url: String,
    /// Decoded to at most this many pixels a side; 0 is the blurred backdrop.
    size: u32,
}

pub struct Artwork {
    entries: HashMap<Key, Entry>,
    /// Asked for and not started. The newest goes first: that's what is on screen now.
    queue: Vec<Key>,
    loading: usize,
    bytes: usize,
    clock: u64,
}

fn file_of(url: &str) -> PathBuf {
    storage::artwork_dir().join(md5_hex(url))
}

/// The cover's file, from disk or the server. Blocks.
pub fn fetch(url: &str, authorization: Option<String>) -> Option<Vec<u8>> {
    let file = file_of(url);
    if let Ok(bytes) = std::fs::read(&file) {
        return Some(bytes);
    }
    let mut request = http::client().get(url);
    if let Some(authorization) = authorization {
        request = request.header("X-Emby-Authorization", authorization);
    }
    let response = request.send().ok().filter(|response| response.status().is_success())?;
    let bytes = response.bytes().ok()?.to_vec();
    // Only what decodes is worth keeping.
    image::guess_format(&bytes).ok()?;
    let temporary = file.with_extension(format!("{:?}", std::thread::current().id()).replace(['(', ')'], ""));
    if std::fs::write(&temporary, &bytes).is_ok() {
        let _ = std::fs::rename(&temporary, &file);
    }
    Some(bytes)
}

/// The Emby token goes only to the server it belongs to.
pub fn authorization(library: &Library, url: &str) -> Option<String> {
    let session = library.session.as_ref().filter(|session| url.starts_with(&session.server_url))?;
    Some(library.client.authorization_header(Some(&session.access_token)))
}

fn decode(bytes: &[u8], size: u32) -> Option<RgbaImage> {
    let image = image::load_from_memory(bytes).ok()?;
    Some(if size == 0 {
        backdrop(image.thumbnail_exact(48, 48).to_rgba8())
    } else if image.width().max(image.height()) > size {
        image.resize_to_fill(size.min(image.width()), size.min(image.height()), imageops::FilterType::CatmullRom).to_rgba8()
    } else {
        image.to_rgba8()
    })
}

/// The cover as the player page's backdrop: blurred until only its colours are left, richer, and
/// dark enough for white text. Tiny, since the GPU smooths it out over the window.
fn backdrop(image: RgbaImage) -> RgbaImage {
    let mut image = imageops::blur(&image, 7.);
    for pixel in image.pixels_mut() {
        let [r, g, b, _] = pixel.0.map(|channel| channel as f32);
        let grey = 0.299 * r + 0.587 * g + 0.114 * b;
        let mixed = [r, g, b].map(|channel| grey + (channel - grey) * 1.5);
        // A light cover is brought down further than a dark one.
        let level = 0.299 * mixed[0] + 0.587 * mixed[1] + 0.114 * mixed[2];
        let scale = if level > 78. { 78. / level } else { 1. };
        let [r, g, b] = mixed.map(|channel| (channel * scale).clamp(0., 255.) as u8);
        pixel.0 = [r, g, b, 255];
    }
    image
}

/// GPUI draws BGRA.
fn render_image(mut image: RgbaImage) -> Arc<RenderImage> {
    image.pixels_mut().for_each(|pixel| pixel.0.swap(0, 2));
    Arc::new(RenderImage::new(vec![Frame::new(image)]))
}

impl Artwork {
    pub fn new() -> Self {
        let _ = std::fs::create_dir_all(storage::artwork_dir());
        std::thread::spawn(trim_disk);
        Self { entries: HashMap::new(), queue: Vec::new(), loading: 0, bytes: 0, clock: 0 }
    }

    /// When a cover that `get` gave came in.
    pub fn arrived(&self, url: &str, size: u32) -> Option<Instant> {
        match self.entries.get(&Key { url: url.to_string(), size }) {
            Some(Entry::Ready { since, .. }) => Some(*since),
            _ => None,
        }
    }

    /// The cover at `url`, `size` pixels a side, or None while it loads; `view` is drawn again
    /// once it's there.
    pub fn get(&mut self, url: &str, size: u32, view: EntityId, cx: &mut Context<Self>) -> Option<Arc<RenderImage>> {
        self.clock += 1;
        let key = Key { url: url.to_string(), size };
        match self.entries.get_mut(&key) {
            Some(Entry::Ready { image, used, .. }) => {
                *used = self.clock;
                return Some(image.clone());
            }
            Some(Entry::Missing) => return None,
            Some(Entry::Waiting(views)) => {
                if !views.contains(&view) {
                    views.push(view);
                }
                // Asked for again while still queued: it's on screen, so it moves up.
                if let Some(at) = self.queue.iter().position(|queued| *queued == key) {
                    self.queue.remove(at);
                    self.queue.push(key);
                }
            }
            None => {
                self.entries.insert(key.clone(), Entry::Waiting(vec![view]));
                self.queue.push(key);
            }
        }
        self.pump(cx);
        None
    }

    fn pump(&mut self, cx: &mut Context<Self>) {
        // Rows scrolled past long ago aren't worth fetching any more.
        if self.queue.len() > 200 {
            for key in self.queue.drain(..self.queue.len() - 120) {
                self.entries.remove(&key);
            }
        }
        while self.loading < LOADERS {
            let Some(key) = self.queue.pop() else { return };
            self.loading += 1;
            cx.spawn(async move |this, cx| {
                let wanted = key.clone();
                let Ok(authorization) = this.read_with(cx, |_, cx| authorization(app(cx).library.read(cx), &wanted.url)) else { return };
                let image = http::run(move || {
                    let bytes = fetch(&wanted.url, authorization)?;
                    let image = decode(&bytes, wanted.size)?;
                    Some((image.len(), render_image(image)))
                })
                .await;
                let _ = this.update(cx, |this, cx| this.loaded(key, image, cx));
            })
            .detach();
        }
    }

    fn loaded(&mut self, key: Key, image: Option<(usize, Arc<RenderImage>)>, cx: &mut Context<Self>) {
        self.loading -= 1;
        let entry = match image {
            Some((bytes, image)) => {
                self.bytes += bytes;
                Entry::Ready { image, bytes, used: self.clock, since: Instant::now() }
            }
            None => Entry::Missing,
        };
        if let Some(Entry::Waiting(views)) = self.entries.insert(key, entry) {
            views.into_iter().for_each(|view| cx.notify_view(view));
        }
        self.trim_memory(cx);
        self.pump(cx);
    }

    fn trim_memory(&mut self, cx: &mut Context<Self>) {
        if self.bytes <= MEMORY_LIMIT {
            return;
        }
        let mut ready: Vec<(u64, Key)> = self
            .entries
            .iter()
            .filter_map(|(key, entry)| match entry {
                Entry::Ready { used, .. } => Some((*used, key.clone())),
                _ => None,
            })
            .collect();
        ready.sort_by_key(|(used, _)| *used);
        for (_, key) in ready {
            if self.bytes <= MEMORY_LIMIT * 3 / 4 {
                break;
            }
            if let Some(Entry::Ready { image, bytes, .. }) = self.entries.remove(&key) {
                self.bytes -= bytes;
                cx.drop_image(image, None);
            }
        }
    }

    /// After a refresh, covers that failed get another chance.
    pub fn retry_missing(&mut self) {
        self.entries.retain(|_, entry| !matches!(entry, Entry::Missing));
    }
}

trait NotifyView {
    fn notify_view(&mut self, view: EntityId);
}

impl NotifyView for Context<'_, Artwork> {
    fn notify_view(&mut self, view: EntityId) {
        App::notify(self, view);
    }
}

/// Deletes the covers unused for longest once the folder outgrows its limit.
fn trim_disk() {
    let Ok(folder) = std::fs::read_dir(storage::artwork_dir()) else { return };
    let mut files: Vec<(SystemTime, u64, PathBuf)> = folder
        .flatten()
        .filter_map(|file| {
            let about = file.metadata().ok()?;
            Some((about.accessed().or(about.modified()).ok()?, about.len(), file.path()))
        })
        .collect();
    let mut total: u64 = files.iter().map(|(_, size, _)| size).sum();
    files.sort();
    for (_, size, path) in files {
        if total <= DISK_LIMIT {
            return;
        }
        if std::fs::remove_file(path).is_ok() {
            total -= size;
        }
    }
}

#[cfg(test)]
mod tests {
    // By name: gpui has a `test` macro of its own.
    use super::{RgbaImage, backdrop, decode};

    #[test]
    fn backdrops_are_dark_enough_for_white_text() {
        for colour in [[255, 255, 255, 255], [250, 240, 60, 255], [10, 10, 12, 255], [255, 0, 0, 255]] {
            let image = backdrop(RgbaImage::from_pixel(48, 48, image::Rgba(colour)));
            let [r, g, b, a] = image.get_pixel(24, 24).0.map(|channel| channel as f32);
            assert!(0.299 * r + 0.587 * g + 0.114 * b <= 90. && a == 255., "{colour:?} became {r} {g} {b}");
        }
    }

    #[test]
    fn covers_shrink_to_the_size_shown() {
        let mut png = std::io::Cursor::new(Vec::new());
        RgbaImage::from_pixel(300, 200, image::Rgba([1, 2, 3, 255])).write_to(&mut png, image::ImageFormat::Png).unwrap();
        assert_eq!(decode(png.get_ref(), 100).unwrap().dimensions(), (100, 100));
        assert_eq!(decode(png.get_ref(), 400).unwrap().dimensions(), (300, 200));
        assert!(decode(b"nonsense", 100).is_none());
    }
}
