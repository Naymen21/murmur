# Murmur for Windows and Linux

The core of Murmur, rebuilt to run outside macOS:

1. Press the shortcut (**Ctrl+Shift+Space** by default). Tap it to start and stop, or hold it while you talk and let go.
2. A small pill shows a live level meter while you talk.
3. Whisper turns your speech into text on this computer.
4. Rule-based cleanup removes fillers, resolves "no wait…" corrections and fixes punctuation.
5. The text is pasted into the app you're typing in, and your clipboard is put back.

Press **Esc** while recording to cancel. Click the pill to start or stop.

Nothing goes to the cloud. The one network request is the first-run download of the Whisper model.

## Why this stack

| Piece | Choice | Why |
|---|---|---|
| Language | Rust, one native binary | No Python, no PyTorch, no runtime to install. |
| Speech | [whisper.cpp](https://github.com/ggerganov/whisper.cpp) via `whisper-rs`, quantized `ggml` model | Runs well on the CPU. `small.en-q5_1` is a 190 MB file. The Mac app's PyTorch Whisper small uses about 1.3 GB. |
| Pill | `winit` window drawn with `tiny-skia` | No web view and no GPU context. Tauri would add WebView2 or WebKitGTK, costing roughly 50–100 MB and an extra process just to draw a 136-pixel pill. |
| Shortcut | `global-hotkey` | Reports press and release, so both tap-to-toggle and hold-to-talk work. |
| Mic | `cpal` | The input stream exists only while you're dictating. |
| Paste | `arboard` + `enigo` | Clipboard, then Ctrl+V. |
| Tray | `tray-icon` (Windows only) | On Linux a tray needs GTK, so there is no tray there. Right-click the pill to quit. |

### Staying light

- **Idle:** the event loop sleeps until an OS event arrives. No timers, no polling, no microphone stream. The Whisper thread blocks on a channel.
- **Memory:** the model loads when you start talking, so it's ready by the time you stop. It is freed after 5 idle minutes (`unload_after_secs`). Measured on an Apple-silicon Mac (macOS dev build): about 65 MB when idle (most of it the system's windowing and tray libraries) and a peak of about 480 MB while `small.en-q5_1` is loaded and transcribing. `base.en-q5_1` should be well under half that. Windows and Linux numbers are still to be measured (see below).
- **CPU:** Whisper uses at most 4 threads, and the pill redraws at 20–25 fps only while it animates. On the same Mac, a 5-second clip took 0.8 s to transcribe with `small.en-q5_1`, and cleanup took about 20 µs. Idle, the app used 0.01 s of CPU in 30 s.
- **Cleanup** is plain string rules, measured in microseconds. It has no model.

### Cleanup, and why there's no AI model by default

Apple's on-device model doesn't exist on Windows or Linux. The rules in [src/cleanup.rs](src/cleanup.rs) cover the common cases:

- fillers: um, uh, "you know,", "I mean,", ", like,"
- corrections: "by Friday, no sorry, by Thursday" → "by Thursday"; "Let's order pizza. No wait, let's get tacos." → "Let's get tacos."; "… scratch that"
- stutters: "the the"
- capitals, a final "." or "?", and your dictionary spellings

Whisper already punctuates well, so this covers most of what the Mac's AI cleanup did in the default "Clean" style. A local LLM such as Qwen2.5-0.5B through llama.cpp could handle more styles (formal, bullets). It would add about 400 MB of RAM and 0.5–1 s per dictation, which goes against the "very light" goal, so it is left out. If it's added later, it should be opt-in and use the same unload-when-idle pattern as Whisper.

## Build

You need [Rust](https://rustup.rs) (stable), CMake and a C/C++ compiler. whisper.cpp is compiled and linked statically.

**Windows:** install Visual Studio Build Tools (C++ workload), [CMake](https://cmake.org/download/) and [LLVM](https://github.com/llvm/llvm-project/releases). LLVM provides `libclang`, which `whisper-rs` needs; set `LIBCLANG_PATH=C:\Program Files\LLVM\bin` if it isn't found. Then:

```powershell
cd murmur-cross
cargo build --release
.\target\release\murmur.exe
```

**Windows installer:** [installer/murmur.iss](installer/murmur.iss) builds `MurmurSetup.exe` with [Inno Setup 6](https://jrsoftware.org/isinfo.php). It installs for the current user without asking for admin rights, adds a Start menu shortcut and an optional "start when I sign in", and opens Murmur at the end. Uninstalling from Settings → Apps also removes the speech model.

```powershell
cargo build --release
iscc /DAppVersion=1.1.0 installer\murmur.iss    # -> installer\Output\MurmurSetup.exe
```

CI builds the installer, installs it silently, checks that Murmur starts and keeps running, then uninstalls it.

**Linux (Debian/Ubuntu):**

```bash
sudo apt install cmake clang libclang-dev libasound2-dev libxdo-dev libx11-dev libxi-dev libxtst-dev libxkbcommon-dev libwayland-dev
cd murmur-cross
cargo build --release
./target/release/murmur
```

If the build fails in `whisper-rs-sys` with "attempt to compute … which would overflow", your libclang is newer than the bindings generator expects. Run `export WHISPER_DONT_GENERATE_BINDINGS=1` to use the bindings that ship with `whisper-rs-sys` (made for Linux x86-64), then build again.

**Tests and quick checks** (no microphone or window needed):

```bash
cargo test
./target/release/murmur --clean "um so we should, like, meet on Monday, no wait, Tuesday"
./target/release/murmur --transcribe some-clip.wav     # downloads the model the first time
```

[.github/workflows/murmur-cross.yml](../.github/workflows/murmur-cross.yml) builds and tests on Windows and Ubuntu runners for every push that touches `murmur-cross/`.

## Settings

Settings live in a JSON file, created on first run:

- Windows: `%APPDATA%\Murmur\settings.json`
- Linux: `~/.config/murmur/settings.json`

The tray menu (Windows) toggles cleanup and paste, moves the pill, and opens this file. Edits to the file take effect after a restart.

| Key | Default | |
|---|---|---|
| `hotkey` | `"Ctrl+Shift+Space"` | For example `"Ctrl+Alt+D"` or `"Super+Shift+Space"`. Avoid `Alt+Space`: on Windows it opens the window menu. |
| `model` | `"small.en-q5_1"` | Any `ggml-<name>.bin` from [the whisper.cpp model repo](https://huggingface.co/ggerganov/whisper.cpp/tree/main). Use `base.en-q5_1` for slower machines, or `small-q5_1` for other languages. |
| `language` | `"en"` | `"auto"` or a code such as `"de"`. Needs a model without `.en`. |
| `threads` | `0` | 0 means automatic, at most 4. |
| `unload_after_secs` | `300` | Frees the model's memory after this many idle seconds. |
| `cleanup`, `paste`, `restore_clipboard` | `true` | |
| `show_idle_pill` | `true` | When false, the pill only appears while you dictate. |
| `pill_position` | `"bottom"` | `top-left`, `top`, `top-right`, `left`, `right`, `bottom-left`, `bottom`, `bottom-right` |
| `vocabulary` | `[]` | Names and terms, spelled exactly. They are also given to Whisper as a hint. |

Models are stored in `%LOCALAPPDATA%\Murmur\models` (Windows) or `~/.local/share/murmur/models` (Linux). Errors go to `murmur.log` next to the settings file.

## Running it on macOS

It builds and runs on macOS too, which is handy for development; the Mac app stays the real Mac version. The pill's default bottom position sits behind the Dock there, because winit can't report the work area. Use `"pill_position": "top"` instead. Settings and models go in `~/Library/Application Support/Murmur Cross`, away from the Mac app's folder.

## Left out compared with the Mac app

History window, snippets, replacements, per-app styles, sounds, double-tap modifier keys, drag-to-move pill, Apple Speech engine. The pill position is set from the tray or the settings file instead of by dragging.

## Needs testing on real machines

Not yet tested on real Windows or Linux machines. Before a release, check:

**Windows 10/11**

- [ ] Hold-to-talk: whether `global-hotkey` reports the key release on Windows. If not, tapping still works, but holding won't stop on release.
- [ ] The pill never takes focus. Clicking it must leave the cursor in your app (`WS_EX_NOACTIVATE`).
- [ ] The pill's soft edges and transparent corners render correctly on 100%, 150% and 200% scaling, and on a second monitor.
- [ ] Paste works in Notepad, Word, Chrome, VS Code, Windows Terminal and an elevated (admin) app. Windows blocks input from normal apps to elevated ones, so the text will be copied but not pasted there.
- [ ] Clipboard restore doesn't race with slow apps. The restore delay is 600 ms in `paste.rs`.
- [ ] Mic permission: Settings → Privacy → Microphone → "Let desktop apps access your microphone".
- [ ] Defender or SmartScreen warnings on the unsigned exe.
- [ ] Memory (Task Manager): idle, while loaded, and after the 5-minute unload. Transcription speed of `small.en-q5_1` versus `base.en-q5_1` on a typical laptop.
- [ ] Battery: no wake-ups when idle (`powercfg /energy` or Process Explorer's context switches).

**Linux**

- [ ] X11 (GNOME on Xorg, KDE, XFCE): the shortcut, the pill (an override-redirect window that stays on top and never takes focus), and paste.
- [ ] Wayland: global shortcuts don't work through `global-hotkey`. The window can't be placed or kept on top, and paste needs `wtype` or `ydotool`. Options: run under XWayland (`WINIT_UNIX_BACKEND=x11`), bind a desktop shortcut to a future `murmur --toggle` command, or use the XDG GlobalShortcuts portal.
- [ ] The pill is opaque there (softbuffer has no per-pixel alpha), so it shows as a dark rectangle rather than a capsule. Check how it looks.
- [ ] PipeWire and PulseAudio mics through ALSA (`cpal`).
- [ ] The clipboard owner stays alive long enough for the paste on X11.
