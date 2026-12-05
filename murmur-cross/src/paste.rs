//! Puts text into the focused app: clipboard, then Ctrl+V (Cmd+V on macOS), then the old
//! clipboard text is put back. Runs on its own short-lived thread so the pill stays responsive.

use arboard::Clipboard;
use enigo::{Direction, Enigo, Key, Keyboard, Settings};
use std::time::Duration;

/// Copies `text`; if `paste` is true, also sends the paste shortcut.
/// Calls `done` with true if a paste was sent, false if the text was only copied.
pub fn deliver(text: String, paste: bool, restore: bool, done: impl FnOnce(Result<bool, String>) + Send + 'static) {
    std::thread::spawn(move || done(run(&text, paste, restore)));
}

fn run(text: &str, paste: bool, restore: bool) -> Result<bool, String> {
    let mut clipboard = Clipboard::new().map_err(|e| format!("Clipboard: {e}"))?;
    let previous = if restore { clipboard.get_text().ok() } else { None };
    clipboard.set_text(text.to_string()).map_err(|e| format!("Clipboard: {e}"))?;
    if !paste {
        return Ok(false);
    }
    // Let the clipboard settle, and give the user a moment to let go of the shortcut keys.
    std::thread::sleep(Duration::from_millis(60));
    if let Err(e) = send_paste_keys() {
        return Err(format!("Copied, but couldn't paste: {e}"));
    }
    if let Some(prev) = previous {
        // Wait for the target app to read the clipboard before restoring it. Skip the restore
        // if something else was copied in the meantime.
        std::thread::sleep(Duration::from_millis(600));
        if clipboard.get_text().ok().as_deref() == Some(text) {
            let _ = clipboard.set_text(prev);
        }
    }
    // On Linux (X11) the clipboard is served by this process: keep it alive a little longer.
    #[cfg(target_os = "linux")]
    std::thread::sleep(Duration::from_millis(300));
    Ok(true)
}

fn send_paste_keys() -> Result<(), String> {
    #[cfg(target_os = "linux")]
    if std::env::var_os("WAYLAND_DISPLAY").is_some() {
        return wayland_paste();
    }
    let mut enigo = Enigo::new(&Settings::default()).map_err(|e| e.to_string())?;
    let modifier = if cfg!(target_os = "macos") { Key::Meta } else { Key::Control };
    #[cfg(windows)]
    let v = Key::Other(0x56); // VK_V: works whatever the keyboard layout
    #[cfg(not(windows))]
    let v = Key::Unicode('v');
    enigo.key(modifier, Direction::Press).map_err(|e| e.to_string())?;
    let r = enigo.key(v, Direction::Click);
    enigo.key(modifier, Direction::Release).map_err(|e| e.to_string())?;
    r.map_err(|e| e.to_string())
}

/// Wayland doesn't let apps send keys to other apps. `wtype` (wlroots compositors) or `ydotool`
/// can, if installed. Otherwise the text stays on the clipboard.
#[cfg(target_os = "linux")]
fn wayland_paste() -> Result<(), String> {
    use std::process::Command;
    let tries: [(&str, &[&str]); 2] = [
        ("wtype", &["-M", "ctrl", "v", "-m", "ctrl"]),
        ("ydotool", &["key", "29:1", "47:1", "47:0", "29:0"]),
    ];
    for (cmd, args) in tries {
        if let Ok(status) = Command::new(cmd).args(args).status() {
            if status.success() {
                return Ok(());
            }
        }
    }
    Err("on Wayland, install wtype or ydotool to paste automatically".into())
}
