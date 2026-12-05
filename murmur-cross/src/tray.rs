//! The tray (notification area) icon and its menu. Windows and macOS only: on Linux the tray
//! needs GTK, which would roughly double the app's memory, so there you right-click the pill.

use crate::config::Config;
use tray_icon::menu::{CheckMenuItem, Menu, MenuId, MenuItem, PredefinedMenuItem, Submenu};
use tray_icon::{Icon, TrayIcon, TrayIconBuilder};

pub const POSITIONS: [(&str, &str); 8] = [
    ("top-left", "Top left"),
    ("top", "Top centre"),
    ("top-right", "Top right"),
    ("left", "Left"),
    ("right", "Right"),
    ("bottom-left", "Bottom left"),
    ("bottom", "Bottom centre"),
    ("bottom-right", "Bottom right"),
];

pub enum Action {
    Toggle,
    Cleanup(bool),
    Paste(bool),
    Position(&'static str),
    OpenSettings,
    Quit,
}

pub struct Tray {
    icon: TrayIcon,
    toggle: MenuItem,
    cleanup: CheckMenuItem,
    paste: CheckMenuItem,
    positions: Vec<(CheckMenuItem, &'static str)>,
    settings: MenuItem,
    quit: MenuItem,
}

impl Tray {
    pub fn new(cfg: &Config) -> Result<Tray, String> {
        let toggle = MenuItem::new("Start dictation", true, None);
        let cleanup = CheckMenuItem::new("Clean up text", true, cfg.cleanup, None);
        let paste = CheckMenuItem::new("Paste into the active app", true, cfg.paste, None);
        let positions: Vec<(CheckMenuItem, &'static str)> = POSITIONS
            .iter()
            .map(|(key, title)| (CheckMenuItem::new(*title, true, cfg.pill_position == *key, None), *key))
            .collect();
        let position_menu = Submenu::new("Pill position", true);
        for (item, _) in &positions {
            position_menu.append(item).map_err(|e| e.to_string())?;
        }
        let settings = MenuItem::new("Edit settings (restart to apply)…", true, None);
        let quit = MenuItem::new("Quit Murmur", true, None);

        let menu = Menu::new();
        menu.append_items(&[
            &toggle,
            &PredefinedMenuItem::separator(),
            &cleanup,
            &paste,
            &position_menu,
            &PredefinedMenuItem::separator(),
            &settings,
            &quit,
        ])
        .map_err(|e| e.to_string())?;

        let (rgba, w, h) = crate::pill::tray_icon_rgba();
        let icon = Icon::from_rgba(rgba, w, h).map_err(|e| e.to_string())?;
        let icon = TrayIconBuilder::new()
            .with_menu(Box::new(menu))
            .with_tooltip("Murmur")
            .with_icon(icon)
            .build()
            .map_err(|e| e.to_string())?;
        Ok(Tray { icon, toggle, cleanup, paste, positions, settings, quit })
    }

    /// Maps a menu click to an action, updating check marks.
    pub fn action(&self, id: &MenuId) -> Option<Action> {
        if id == self.toggle.id() {
            return Some(Action::Toggle);
        }
        if id == self.cleanup.id() {
            return Some(Action::Cleanup(self.cleanup.is_checked()));
        }
        if id == self.paste.id() {
            return Some(Action::Paste(self.paste.is_checked()));
        }
        if id == self.settings.id() {
            return Some(Action::OpenSettings);
        }
        if id == self.quit.id() {
            return Some(Action::Quit);
        }
        let key = self.positions.iter().find(|(item, _)| item.id() == id).map(|(_, k)| *k)?;
        for (item, k) in &self.positions {
            item.set_checked(*k == key);
        }
        Some(Action::Position(key))
    }

    pub fn set_recording(&self, recording: bool) {
        self.toggle.set_text(if recording { "Stop dictation" } else { "Start dictation" });
    }

    pub fn set_status(&self, status: Option<&str>) {
        let tip = match status {
            Some(s) => format!("Murmur: {s}"),
            None => "Murmur".to_string(),
        };
        let _ = self.icon.set_tooltip(Some(tip));
    }
}
