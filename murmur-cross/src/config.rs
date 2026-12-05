//! Settings, stored as a small JSON file you can edit by hand:
//! Windows `%APPDATA%\Murmur\settings.json`, Linux `~/.config/murmur/settings.json`.

use serde::{Deserialize, Serialize};
use std::path::PathBuf;

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(default)]
pub struct Config {
    /// Shortcut: tap to start and stop, or hold to talk and release to finish.
    pub hotkey: String,
    /// Whisper model file name without "ggml-" and ".bin", from huggingface.co/ggerganov/whisper.cpp.
    /// "base.en-q5_1" (60 MB) is lighter; "small.en-q5_1" (190 MB) is more accurate.
    pub model: String,
    /// Spoken language ("en", "de", ...) or "auto". Models ending in ".en" only do English.
    pub language: String,
    /// CPU threads Whisper may use. 0 picks automatically (at most 4, to stay light on battery).
    pub threads: usize,
    /// Free the model's memory after this many idle seconds (it reloads while you talk next time).
    pub unload_after_secs: u64,
    /// Remove fillers, resolve "no wait..." corrections, fix punctuation.
    pub cleanup: bool,
    /// Paste into the focused app. When off, the text is only copied.
    pub paste: bool,
    /// Put back what was on the clipboard after pasting.
    pub restore_clipboard: bool,
    /// Show the small pill when idle (it always appears while you dictate).
    pub show_idle_pill: bool,
    /// top-left, top, top-right, left, right, bottom-left, bottom, bottom-right
    pub pill_position: String,
    /// Names and terms to spell exactly like this. Also given to Whisper as a hint.
    pub vocabulary: Vec<String>,
}

impl Default for Config {
    fn default() -> Self {
        Config {
            hotkey: if cfg!(target_os = "macos") { "Alt+Space" } else { "Ctrl+Shift+Space" }.into(),
            model: "small.en-q5_1".into(),
            language: "en".into(),
            threads: 0,
            unload_after_secs: 300,
            cleanup: true,
            paste: true,
            restore_clipboard: true,
            show_idle_pill: true,
            pill_position: "bottom".into(),
            vocabulary: Vec::new(),
        }
    }
}

/// Folder name. On macOS (a development build only) it stays out of the Mac app's own folder.
const NAME: &str = if cfg!(target_os = "linux") {
    "murmur"
} else if cfg!(target_os = "macos") {
    "Murmur Cross"
} else {
    "Murmur"
};

pub fn dir() -> PathBuf {
    dirs::config_dir().unwrap_or_else(std::env::temp_dir).join(NAME)
}

pub fn path() -> PathBuf {
    dir().join("settings.json")
}

pub fn models_dir() -> PathBuf {
    dirs::data_local_dir().unwrap_or_else(dir).join(NAME).join("models")
}

impl Config {
    /// Loads settings, writing the defaults on first run so there's a file to edit.
    pub fn load() -> Config {
        let p = path();
        match std::fs::read_to_string(&p) {
            Ok(s) => serde_json::from_str(&s).unwrap_or_else(|e| {
                eprintln!("murmur: {} is not valid JSON ({e}); using defaults", p.display());
                Config::default()
            }),
            Err(_) => {
                let c = Config::default();
                c.save();
                c
            }
        }
    }

    pub fn save(&self) {
        let _ = std::fs::create_dir_all(dir());
        if let Ok(s) = serde_json::to_string_pretty(self) {
            let _ = std::fs::write(path(), s);
        }
    }

    pub fn threads(&self) -> usize {
        if self.threads > 0 {
            return self.threads;
        }
        let n = std::thread::available_parallelism().map_or(4, |n| n.get());
        n.clamp(1, 4)
    }

    pub fn whisper_language(&self) -> Option<String> {
        match self.language.trim() {
            "" | "auto" => None,
            l => Some(l.to_string()),
        }
    }
}
