//! What this account did here: songs played, searches, and the order its playlists are kept in.

use super::storage;
use serde::{Deserialize, Serialize};
use std::path::PathBuf;

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct AccountActivity {
    pub played: Vec<String>,
    pub searches: Vec<String>,
    pub playlist_order: Vec<String>,
    #[serde(skip)]
    file: Option<PathBuf>,
}

impl AccountActivity {
    pub fn load(account_id: Option<&str>) -> Self {
        let Some(id) = account_id else { return Self::default() };
        let file = storage::path(&format!("activity-{id}.json"));
        Self { file: Some(file.clone()), ..storage::read_json(&file).unwrap_or_default() }
    }

    fn save(&self) {
        if let Some(file) = &self.file {
            storage::write_json(file.clone(), self.clone());
        }
    }

    pub fn record_playback(&mut self, id: &str) {
        self.played.retain(|played| played != id);
        self.played.insert(0, id.to_string());
        self.played.truncate(100);
        self.save();
    }

    pub fn record_search(&mut self, term: &str) {
        let term = term.trim();
        if term.is_empty() {
            return;
        }
        self.forget(term);
        self.searches.insert(0, term.to_string());
        self.searches.truncate(20);
        self.save();
    }

    fn forget(&mut self, term: &str) {
        let term = term.to_lowercase();
        self.searches.retain(|search| search.to_lowercase() != term);
    }

    pub fn remove_search(&mut self, term: &str) {
        self.forget(term);
        self.save();
    }

    pub fn clear_searches(&mut self) {
        self.searches.clear();
        self.save();
    }

    pub fn set_playlist_order(&mut self, ids: Vec<String>) {
        self.playlist_order = ids;
        self.save();
    }
}
