//! Files the app keeps in PrivSong-data, beside the program: settings, and per account the library,
//! queue, history and audiobook progress. Each Windows user has a folder of their own in there.

use super::models::{PlaybackQuality, ServerSession, SourceKind};
use crate::platform::{folder, secret};
use serde::{Deserialize, Serialize, de::DeserializeOwned};
use std::io::{ErrorKind, Write};
use std::path::{Path, PathBuf};
use std::sync::LazyLock;
use std::sync::mpsc::{Sender, channel};
use std::time::Duration;

/// PRIVSONG_DATA_DIR names another folder, for tests.
fn chosen() -> Option<PathBuf> {
    std::env::var_os("PRIVSONG_DATA_DIR").map(PathBuf::from)
}

/// Beside the program, so the two move together and nothing goes into the user's profile.
fn shared() -> PathBuf {
    std::env::current_exe().unwrap_or_default().with_file_name("PrivSong-data")
}

static ROOT: LazyLock<PathBuf> =
    LazyLock::new(|| chosen().unwrap_or_else(|| shared().join(folder::user_sid().unwrap_or_else(|_| "user".into()))));

pub fn root() -> &'static Path {
    &ROOT
}

/// Makes the folder and tries it out. A program on a read-only drive can't keep anything, and it's
/// better to say so than to forget everything at each start.
pub fn prepare() -> std::io::Result<()> {
    if chosen().is_some() {
        std::fs::create_dir_all(root())?;
    } else {
        std::fs::create_dir_all(shared())?;
        folder::private(root(), &folder::user_sid()?)?;
        adopt(&shared(), root());
    }
    check(root())
}

fn check(folder: &Path) -> std::io::Result<()> {
    let probe = folder.join("probe.tmp");
    std::fs::write(&probe, [])?;
    std::fs::remove_file(probe)?;
    // Starting without them would look like being signed out, and the next save would make it so.
    for name in ["settings.json", "netease.json"] {
        read_bytes(&folder.join(name))?;
    }
    Ok(())
}

/// Moves in what an earlier version kept in the folder all users share, if it's this user's: only they
/// can open what's sealed in it. Copied, since a file that is moved keeps the access list it had.
fn adopt(shared: &Path, own: &Path) {
    let sealed = |file: &str, field: &str| -> Option<String> {
        let values: serde_json::Value = serde_json::from_slice(&std::fs::read(shared.join(file)).ok()?).ok()?;
        secret::open(values.get(field)?.as_str()?)
    };
    if own.join("settings.json").exists() || sealed("settings.json", "tokenSealed").or_else(|| sealed("netease.json", "credentialsSealed")).is_none() {
        return;
    }
    let Ok(entries) = std::fs::read_dir(shared) else { return };
    let mut files: Vec<PathBuf> = entries.flatten().map(|entry| entry.path()).filter(|path| path.is_file()).collect();
    // The settings last: until they're here this starts over.
    files.sort_by_key(|path| path.ends_with("settings.json"));
    let kept = files.iter().filter(|path| path.extension().is_some_and(|kind| kind == "json"));
    for file in kept {
        let name = file.file_name().expect("it's a file");
        if std::fs::copy(file, own.join(name)).is_err() {
            return;
        }
    }
    for file in &files {
        let _ = std::fs::remove_file(file);
    }
    // Covers are fetched again.
    let covers = shared.join("artwork");
    std::thread::spawn(move || std::fs::remove_dir_all(covers));
}

pub fn path(name: &str) -> PathBuf {
    ROOT.join(name)
}

pub fn artwork_dir() -> PathBuf {
    ROOT.join("artwork")
}

/// Tries `work` again for up to a second: a virus scanner or a backup may be holding the file.
fn persist<T>(mut work: impl FnMut() -> std::io::Result<T>) -> std::io::Result<T> {
    for _ in 0..20 {
        match work() {
            Err(error) if error.kind() != ErrorKind::NotFound => std::thread::sleep(Duration::from_millis(50)),
            result => return result,
        }
    }
    work()
}

/// None when there is no such file, which is not the same as one that can't be read.
fn read_bytes(path: &Path) -> std::io::Result<Option<Vec<u8>>> {
    match persist(|| std::fs::read(path)) {
        Ok(bytes) => Ok(Some(bytes)),
        Err(error) if error.kind() == ErrorKind::NotFound => Ok(None),
        Err(error) => Err(error),
    }
}

/// What a file holds. One that makes no sense is put aside before something new takes its place.
pub fn read_json<T: DeserializeOwned>(path: &Path) -> Option<T> {
    let bytes = read_bytes(path).inspect_err(|error| log::error!("reading {} failed: {error}", path.display())).ok()??;
    serde_json::from_slice(&bytes)
        .inspect_err(|error| {
            log::error!("{} makes no sense: {error}", path.display());
            let _ = std::fs::write(path.with_extension("broken"), &bytes);
        })
        .ok()
}

/// Writes beside the file, then swaps it in: a crash or a power cut midway leaves the old file whole.
fn write_bytes(path: &Path, bytes: &[u8]) -> std::io::Result<()> {
    let temporary = path.with_extension("tmp");
    let mut file = std::fs::File::create(&temporary)?;
    file.write_all(bytes)?;
    // On the disk before the name changes, or a power cut could leave the name on an empty file.
    file.sync_all()?;
    drop(file);
    persist(|| std::fs::rename(&temporary, path))
}

type Contents = Box<dyn FnOnce() -> std::io::Result<Vec<u8>> + Send>;

enum Job {
    Write(PathBuf, Contents),
    Flush(Sender<()>),
}

/// One thread writes everything, in the order it was asked to: a slow save never lands after a
/// newer one, and never holds up the UI. Of several saves of a file that wait, only the last counts.
static WRITER: LazyLock<Sender<Job>> = LazyLock::new(|| {
    let (sender, jobs) = channel::<Job>();
    std::thread::spawn(move || {
        while let Ok(first) = jobs.recv() {
            let (mut files, mut waiting): (Vec<(PathBuf, Contents)>, Vec<Sender<()>>) = Default::default();
            for job in std::iter::once(first).chain(jobs.try_iter()) {
                match job {
                    Job::Write(path, contents) => {
                        files.retain(|(other, _)| *other != path);
                        files.push((path, contents));
                    }
                    Job::Flush(done) => waiting.push(done),
                }
            }
            for (path, contents) in files {
                if let Err(error) = contents().and_then(|bytes| write_bytes(&path, &bytes)) {
                    log::warn!("saving {} failed: {error}", path.display());
                }
            }
            for done in waiting {
                let _ = done.send(());
            }
        }
    });
    sender
});

pub fn write_json<T: Serialize + Send + 'static>(path: PathBuf, value: T) {
    let contents = Box::new(move || serde_json::to_vec(&value).map_err(std::io::Error::other));
    let _ = WRITER.send(Job::Write(path, contents));
}

/// Only completed cover downloads have a 32-digit hex name. Never follow links.
fn cache_files(folder: &Path, snapshot: &Path, clear: bool) -> std::io::Result<u64> {
    let mut bytes = 0;
    let measured = |file: &Path| -> std::io::Result<u64> {
        let metadata = match file.symlink_metadata() {
            Ok(info) if info.is_file() => info,
            Ok(_) => return Ok(0),
            Err(e) if e.kind() == ErrorKind::NotFound => return Ok(0),
            Err(e) => return Err(e),
        };
        if clear {
            std::fs::remove_file(file)?;
            Ok(0)
        } else {
            Ok(metadata.len())
        }
    };
    if folder.try_exists()? && folder.symlink_metadata()?.is_dir() {
        for entry in std::fs::read_dir(folder)? {
            let entry = entry?;
            let name = entry.file_name();
            let name = name.to_string_lossy();
            if name.len() == 32 && name.bytes().all(|b| b.is_ascii_hexdigit()) {
                bytes += measured(&entry.path())?;
            }
        }
    }
    Ok(bytes + measured(snapshot)?)
}

pub fn manage_cache(snapshot: &Path, clear: bool) -> std::io::Result<u64> {
    flush();
    cache_files(&artwork_dir(), snapshot, clear)
}

/// Waits for what was asked for so far to be on disk; called on the way out.
pub fn flush() {
    let (done, wait) = channel();
    if WRITER.send(Job::Flush(done)).is_ok() {
        let _ = wait.recv_timeout(Duration::from_secs(5));
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum ThemeChoice {
    #[default]
    System,
    Light,
    Dark,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct WindowPlace {
    pub x: f32,
    pub y: f32,
    pub width: f32,
    pub height: f32,
    pub maximized: bool,
}

/// The signed-in account and the app's settings. The session is sealed with DPAPI: only this Windows
/// account can open it, the counterpart of the Keychain and the Android Keystore. The server's address
/// is in there with the token, so the token never goes to another one.
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Settings {
    pub device_id: String,
    /// For the sign-in form, as the two below: the service last signed in with.
    pub source: SourceKind,
    pub server_url: String,
    pub username: String,
    session_sealed: Option<String>,
    /// How earlier versions kept the session.
    #[serde(skip_serializing_if = "Option::is_none")]
    user_id: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    token_sealed: Option<String>,
    /// Away from home, or when the server isn't on this network.
    pub quality: PlaybackQuality,
    /// While the server answers at its address on this network.
    pub local_quality: PlaybackQuality,
    pub theme: ThemeChoice,
    pub animations: bool,
    pub volume: f32,
    pub muted: bool,
    pub close_to_tray: bool,
    /// The note that the app keeps playing in the tray has been shown.
    pub tray_hint_shown: bool,
    pub sidebar_collapsed: bool,
    pub window: Option<WindowPlace>,
    /// Where the server last answered on this network: (account, server id, address).
    pub local_server: Option<(String, String, String)>,
}

impl Default for Settings {
    fn default() -> Self {
        Self {
            device_id: uuid::Uuid::new_v4().to_string(),
            source: SourceKind::default(),
            server_url: String::new(),
            username: String::new(),
            session_sealed: None,
            user_id: None,
            token_sealed: None,
            quality: PlaybackQuality::Lossless,
            local_quality: PlaybackQuality::Lossless,
            theme: ThemeChoice::System,
            animations: true,
            volume: 1.0,
            muted: false,
            close_to_tray: true,
            tray_hint_shown: false,
            sidebar_collapsed: false,
            window: None,
            local_server: None,
        }
    }
}

impl Settings {
    pub fn load() -> Self {
        let file = path("settings.json");
        let mut settings: Self = read_json(&file).unwrap_or_else(|| {
            let settings = Self::default();
            settings.save();
            settings
        });
        if let Some(session) = settings.earlier_session() {
            settings.set_session(&session);
            settings.save();
        }
        settings
    }

    fn earlier_session(&self) -> Option<ServerSession> {
        Some(ServerSession {
            kind: SourceKind::Emby,
            server_url: self.server_url.clone(),
            user_id: self.user_id.clone()?,
            username: self.username.clone(),
            access_token: secret::open(self.token_sealed.as_deref()?)?,
        })
    }

    pub fn save(&self) {
        write_json(path("settings.json"), self.clone());
    }

    pub fn session(&self) -> Option<ServerSession> {
        serde_json::from_str(&secret::open(self.session_sealed.as_deref()?)?).ok()
    }

    pub fn set_session(&mut self, session: &ServerSession) {
        self.clear_session();
        self.source = session.kind;
        self.server_url = session.server_url.clone();
        self.username = session.username.clone();
        self.session_sealed = serde_json::to_string(session).ok().and_then(|text| secret::seal(&text));
    }

    /// Signing out keeps the server and user name, so the sign-in form comes back filled in.
    pub fn clear_session(&mut self) {
        (self.session_sealed, self.user_id, self.token_sealed) = (None, None, None);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn cache_cleanup_leaves_other_accounts_and_playback_alone() {
        let root = scratch();
        let art = root.join("artwork");
        std::fs::create_dir(&art).unwrap();
        let library = root.join("library-a.json");
        let cover = art.join("a".repeat(32));
        let keep = [root.join("library-b.json"), root.join("queue.json"), root.join("progress.json"), art.join("download.tmp")];
        for path in keep.iter().chain([&library, &cover]) {
            std::fs::write(path, b"abc").unwrap();
        }
        assert_eq!(cache_files(&art, &library, false).unwrap(), 6);
        assert_eq!(cache_files(&art, &library, true).unwrap(), 0);
        assert!(!cover.exists() && !library.exists());
        assert_eq!(cache_files(&art, &library, false).unwrap(), 0);
        assert!(keep.iter().all(|path| path.exists()));
        std::fs::remove_dir_all(root).unwrap();
    }

    fn scratch() -> PathBuf {
        let folder = std::env::temp_dir().join(format!("privsong-{}", uuid::Uuid::new_v4()));
        std::fs::create_dir(&folder).unwrap();
        folder
    }

    #[test]
    fn the_folder_is_the_users_own_beside_the_program_and_must_take_files() {
        if chosen().is_none() {
            assert_eq!(root().parent().unwrap(), std::env::current_exe().unwrap().with_file_name("PrivSong-data"));
            assert_eq!(root().file_name().unwrap().to_str().unwrap(), folder::user_sid().unwrap());
        }
        let folder = scratch();
        check(&folder).unwrap();
        assert_eq!(std::fs::read_dir(&folder).unwrap().count(), 0);
        assert!(check(&folder.join("missing")).is_err());
        std::fs::remove_dir_all(folder).unwrap();
    }

    #[test]
    fn a_file_that_cant_be_read_is_not_taken_for_a_missing_one() {
        use std::os::windows::fs::OpenOptionsExt;
        let folder = scratch();
        let file = folder.join("settings.json");
        assert_eq!(read_json::<Settings>(&file).map(|settings| settings.volume), None);
        write_bytes(&file, br#"{"volume":0.5}"#).unwrap();
        // Held by another program for a moment, then for good.
        let held = std::fs::OpenOptions::new().read(true).share_mode(0).open(&file).unwrap();
        std::thread::spawn(move || {
            std::thread::sleep(Duration::from_millis(200));
            drop(held);
        });
        assert_eq!(read_json::<Settings>(&file).map(|settings| settings.volume), Some(0.5));
        let held = std::fs::OpenOptions::new().read(true).share_mode(0).open(&file).unwrap();
        assert!(check(&folder).is_err());
        drop(held);
        check(&folder).unwrap();
        // Nonsense is put aside rather than lost under the next save.
        std::fs::write(&file, "{\"volume\":").unwrap();
        assert!(read_json::<Settings>(&file).is_none());
        assert_eq!(std::fs::read_to_string(folder.join("settings.broken")).unwrap(), "{\"volume\":");
        std::fs::remove_dir_all(folder).unwrap();
    }

    #[test]
    fn the_last_of_many_saves_is_what_stays() {
        let folder = scratch();
        let (one, two) = (folder.join("one.json"), folder.join("two.json"));
        for value in 0..500 {
            write_json(one.clone(), value);
            write_json(two.clone(), -value);
        }
        flush();
        assert_eq!((read_json(&one), read_json(&two)), (Some(499), Some(-499)));
        assert_eq!(std::fs::read_dir(&folder).unwrap().count(), 2);
        std::fs::remove_dir_all(folder).unwrap();
    }

    #[test]
    fn an_earlier_versions_files_move_in_for_the_user_they_belong_to() {
        let folder = scratch();
        let (shared, own) = (folder.join("shared"), folder.join("own"));
        std::fs::create_dir_all(shared.join("artwork")).unwrap();
        std::fs::create_dir(&own).unwrap();
        let settings = |token: &str| serde_json::json!({"serverUrl": "https://a/", "username": "me", "userId": "1", "tokenSealed": token}).to_string();
        for (name, text) in [("queue-1.json", "{}"), ("privsong.log", "x"), ("artwork/a", "x")] {
            std::fs::write(shared.join(name), text).unwrap();
        }
        // Sealed by somebody else, so it's theirs.
        std::fs::write(shared.join("settings.json"), settings("AAAA")).unwrap();
        adopt(&shared, &own);
        assert_eq!(std::fs::read_dir(&own).unwrap().count(), 0);
        assert!(shared.join("settings.json").exists());

        std::fs::write(shared.join("settings.json"), settings(&secret::seal("token").unwrap())).unwrap();
        adopt(&shared, &own);
        let moved: Settings = read_json(&own.join("settings.json")).unwrap();
        assert_eq!(moved.earlier_session().unwrap().access_token, "token");
        assert!(own.join("queue-1.json").exists() && !shared.join("settings.json").exists() && !shared.join("privsong.log").exists());
        // Only once: what turns up there later isn't trusted over the user's own.
        std::fs::write(shared.join("settings.json"), settings(&secret::seal("other").unwrap())).unwrap();
        adopt(&shared, &own);
        assert_eq!(read_json::<Settings>(&own.join("settings.json")).unwrap().earlier_session().unwrap().access_token, "token");
        std::thread::sleep(Duration::from_millis(100));
        std::fs::remove_dir_all(folder).unwrap();
    }

    #[test]
    fn a_session_survives_saving_with_its_token_sealed() {
        let session = ServerSession {
            kind: SourceKind::Fnos,
            server_url: "https://a/".into(),
            user_id: "1".into(),
            username: "me".into(),
            access_token: "secret-token".into(),
        };
        let mut settings = Settings::default();
        settings.set_session(&session);
        let text = serde_json::to_string(&settings).unwrap();
        assert!(!text.contains("secret-token"));
        let mut restored: Settings = serde_json::from_str(&text).unwrap();
        // Another address written over the one shown can't lead the token there.
        restored.server_url = "https://evil/".into();
        assert_eq!(restored.session(), Some(session));
        restored.server_url = "https://a/".into();
        restored.clear_session();
        assert_eq!(restored.session(), None);
        assert_eq!((restored.source, restored.server_url.as_str()), (SourceKind::Fnos, "https://a/"));
    }

    #[test]
    fn a_session_from_before_there_was_a_choice_is_embys() {
        let sealed = secret::seal(r#"{"server_url":"https://a/","user_id":"1","username":"me","access_token":"t"}"#).unwrap();
        let settings: Settings = serde_json::from_value(serde_json::json!({ "serverUrl": "https://a/", "username": "me", "sessionSealed": sealed })).unwrap();
        let session = settings.session().unwrap();
        assert_eq!((session.kind, session.access_token.as_str(), settings.source), (SourceKind::Emby, "t", SourceKind::Emby));
        // What the account's files are named after stays the same.
        assert_eq!(session.account_id(), format!("{:x}", crate::data::models::java_hash("https://a#1") as u32));
    }
}
