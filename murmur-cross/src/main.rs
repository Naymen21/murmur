//! Murmur for Windows and Linux: hold (or tap) a shortcut, talk, and the cleaned-up text is
//! pasted where you're typing. Everything runs on this computer.
#![cfg_attr(all(windows, not(debug_assertions)), windows_subsystem = "windows")]

mod audio;
mod cleanup;
mod config;
mod engine;
mod paste;
mod pill;
mod surface;
#[cfg(not(target_os = "linux"))]
mod tray;
mod wav;

use config::Config;
use engine::{EngineEvent, Job};
use global_hotkey::hotkey::{Code, HotKey};
use global_hotkey::{GlobalHotKeyEvent, GlobalHotKeyManager, HotKeyState};
use pill::Phase;
use std::collections::VecDeque;
use std::rc::Rc;
use std::sync::mpsc::Sender;
use std::time::{Duration, Instant};
use winit::application::ApplicationHandler;
use winit::dpi::{PhysicalPosition, PhysicalSize};
use winit::event::{ElementState, MouseButton, WindowEvent};
use winit::event_loop::{ActiveEventLoop, ControlFlow, EventLoop, EventLoopProxy};
use winit::window::{Window, WindowId, WindowLevel};

enum UserEvent {
    HotKey(GlobalHotKeyEvent),
    Engine(EngineEvent),
    Delivered(Result<bool, String>),
    #[cfg(not(target_os = "linux"))]
    Menu(tray_icon::menu::MenuId),
}

#[derive(PartialEq)]
enum State {
    Idle,
    Recording,
    Processing,
}

/// Hold the shortcut longer than this and releasing it stops recording (push-to-talk).
const HOLD: Duration = Duration::from_millis(400);
const METER_FRAME: Duration = Duration::from_millis(50);
const WAVE_FRAME: Duration = Duration::from_millis(40);
const FLASH: Duration = Duration::from_millis(1500);

struct App {
    cfg: Config,
    proxy: EventLoopProxy<UserEvent>,
    engine: Sender<Job>,
    hotkeys: GlobalHotKeyManager,
    main_key: Option<HotKey>,
    esc_key: HotKey,
    esc_registered: bool,

    window: Option<Rc<Window>>,
    surface: Option<surface::Surface>,
    #[cfg(not(target_os = "linux"))]
    tray: Option<tray::Tray>,

    state: State,
    recorder: Option<audio::Recorder>,
    pressed_at: Option<Instant>,
    key_down: bool,
    job: u64,

    phase: Phase,
    phase_started: Instant,
    hover: bool,
    levels: VecDeque<f32>,
    next_frame: Option<Instant>,
    flash_until: Option<Instant>,
    visible: bool,
}

fn log(msg: &str) {
    eprintln!("murmur: {msg}");
    use std::io::Write;
    let path = config::dir().join("murmur.log");
    // Keep the log small: start over once it passes 256 KB.
    if std::fs::metadata(&path).is_ok_and(|m| m.len() > 256 * 1024) {
        let _ = std::fs::remove_file(&path);
    }
    if let Ok(mut f) = std::fs::OpenOptions::new().create(true).append(true).open(path) {
        let secs = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map_or(0, |d| d.as_secs());
        let _ = writeln!(f, "[{secs}] {msg}");
    }
}

impl App {
    fn new(cfg: Config, proxy: EventLoopProxy<UserEvent>) -> App {
        let p = proxy.clone();
        let engine = engine::spawn(
            engine::Settings {
                model: cfg.model.clone(),
                language: cfg.whisper_language(),
                threads: cfg.threads(),
                prompt: cfg.vocabulary.join(", "),
                unload_after: Duration::from_secs(cfg.unload_after_secs.max(10)),
            },
            move |e| {
                let _ = p.send_event(UserEvent::Engine(e));
            },
        );
        let hotkeys = GlobalHotKeyManager::new().expect("global hotkey manager");
        let p = proxy.clone();
        GlobalHotKeyEvent::set_event_handler(Some(move |e: GlobalHotKeyEvent| {
            let _ = p.send_event(UserEvent::HotKey(e));
        }));
        #[cfg(not(target_os = "linux"))]
        {
            let p = proxy.clone();
            tray_icon::menu::MenuEvent::set_event_handler(Some(move |e: tray_icon::menu::MenuEvent| {
                let _ = p.send_event(UserEvent::Menu(e.id));
            }));
        }

        let mut app = App {
            cfg,
            proxy,
            engine,
            hotkeys,
            main_key: None,
            esc_key: HotKey::new(None, Code::Escape),
            esc_registered: false,
            window: None,
            surface: None,
            #[cfg(not(target_os = "linux"))]
            tray: None,
            state: State::Idle,
            recorder: None,
            pressed_at: None,
            key_down: false,
            job: 0,
            phase: Phase::Idle,
            phase_started: Instant::now(),
            hover: false,
            levels: VecDeque::from(vec![0.0; pill::BARS]),
            next_frame: None,
            flash_until: None,
            visible: false,
        };
        app.register_hotkey();
        app
    }

    fn register_hotkey(&mut self) {
        match self.cfg.hotkey.parse::<HotKey>() {
            Ok(key) => match self.hotkeys.register(key) {
                Ok(()) => self.main_key = Some(key),
                Err(e) => self.report(&format!("Couldn't use the shortcut {} ({e}). Pick another in settings.", self.cfg.hotkey)),
            },
            Err(e) => self.report(&format!("\"{}\" isn't a shortcut Murmur understands ({e})", self.cfg.hotkey)),
        }
    }

    fn report(&mut self, msg: &str) {
        log(msg);
        #[cfg(not(target_os = "linux"))]
        if let Some(t) = &self.tray {
            t.set_status(Some(msg));
        }
    }

    // MARK: Hotkey: tap to toggle, hold to talk

    fn on_hotkey(&mut self, e: GlobalHotKeyEvent) {
        if e.id == self.esc_key.id() {
            if e.state == HotKeyState::Pressed {
                self.cancel();
            }
            return;
        }
        if self.main_key.map(|k| k.id()) != Some(e.id) {
            return;
        }
        match e.state {
            HotKeyState::Pressed => {
                if self.key_down {
                    return; // key repeat
                }
                self.key_down = true;
                match self.state {
                    State::Idle => {
                        self.pressed_at = Some(Instant::now());
                        self.start();
                    }
                    State::Recording => {
                        self.pressed_at = None;
                        self.stop();
                    }
                    State::Processing => {}
                }
            }
            HotKeyState::Released => {
                self.key_down = false;
                if let Some(t) = self.pressed_at.take() {
                    if t.elapsed() > HOLD && self.state == State::Recording {
                        self.stop();
                    }
                }
            }
        }
    }

    fn toggle(&mut self) {
        self.pressed_at = None;
        match self.state {
            State::Idle => self.start(),
            State::Recording => self.stop(),
            State::Processing => {}
        }
    }

    // MARK: Recording flow

    fn start(&mut self) {
        if self.state != State::Idle {
            return;
        }
        match audio::Recorder::start() {
            Ok(r) => self.recorder = Some(r),
            Err(e) => {
                self.report(&e);
                self.flash(Phase::Error);
                return;
            }
        }
        // Load Whisper while you talk, so it's ready the moment you stop.
        let _ = self.engine.send(Job::Preload);
        if self.hotkeys.register(self.esc_key).is_ok() {
            self.esc_registered = true;
        }
        self.state = State::Recording;
        self.levels.iter_mut().for_each(|l| *l = 0.0);
        self.set_phase(Phase::Listening);
        #[cfg(not(target_os = "linux"))]
        if let Some(t) = &self.tray {
            t.set_recording(true);
        }
    }

    fn release_esc(&mut self) {
        if self.esc_registered {
            let _ = self.hotkeys.unregister(self.esc_key);
            self.esc_registered = false;
        }
        #[cfg(not(target_os = "linux"))]
        if let Some(t) = &self.tray {
            t.set_recording(false);
        }
    }

    fn stop(&mut self) {
        if self.state != State::Recording {
            return;
        }
        self.release_esc();
        let samples = self.recorder.take().map(|r| r.finish()).unwrap_or_default();
        // Skip near-silent clips: Whisper tends to invent text ("Thank you.") for silence.
        let peak = samples.iter().fold(0.0f32, |m, s| m.max(s.abs()));
        if samples.len() < 16000 * 3 / 10 || peak < 0.02 {
            self.state = State::Idle;
            self.flash(Phase::Error);
            log("No speech heard");
            return;
        }
        self.state = State::Processing;
        self.job += 1;
        let _ = self.engine.send(Job::Transcribe { id: self.job, samples });
        self.set_phase(Phase::Thinking);
    }

    fn cancel(&mut self) {
        if self.state != State::Recording {
            return;
        }
        self.release_esc();
        self.recorder = None;
        self.state = State::Idle;
        self.set_phase(Phase::Idle);
    }

    fn on_engine(&mut self, e: EngineEvent) {
        match e {
            EngineEvent::Downloading(frac) => {
                if self.state != State::Recording {
                    self.set_phase(Phase::Downloading(frac));
                }
            }
            EngineEvent::Ready => {
                #[cfg(not(target_os = "linux"))]
                if let Some(t) = &self.tray {
                    t.set_status(None);
                }
                if matches!(self.phase, Phase::Downloading(_)) {
                    self.set_phase(if self.state == State::Processing { Phase::Thinking } else { Phase::Idle });
                }
            }
            EngineEvent::Failed(msg) => {
                self.report(&msg);
                if self.state != State::Recording {
                    self.flash(Phase::Error);
                }
            }
            EngineEvent::Transcribed { id, result } => {
                if id != self.job || self.state != State::Processing {
                    return;
                }
                match result {
                    Ok(raw) => {
                        let text = if self.cfg.cleanup {
                            cleanup::clean(&raw, &self.cfg.vocabulary)
                        } else {
                            cleanup::minimal(&raw)
                        };
                        if text.is_empty() {
                            self.state = State::Idle;
                            log("No speech heard");
                            self.flash(Phase::Error);
                            return;
                        }
                        let p = self.proxy.clone();
                        paste::deliver(text, self.cfg.paste, self.cfg.restore_clipboard, move |r| {
                            let _ = p.send_event(UserEvent::Delivered(r));
                        });
                    }
                    Err(msg) => {
                        self.state = State::Idle;
                        self.report(&msg);
                        self.flash(Phase::Error);
                    }
                }
            }
        }
    }

    fn on_delivered(&mut self, r: Result<bool, String>) {
        self.state = State::Idle;
        match r {
            Ok(true) => self.set_phase(Phase::Idle),
            Ok(false) => self.flash(Phase::Done), // copied only
            Err(e) => {
                self.report(&e);
                self.flash(Phase::Error);
            }
        }
    }

    // MARK: Pill

    fn flash(&mut self, phase: Phase) {
        self.set_phase(phase);
        self.flash_until = Some(Instant::now() + FLASH);
    }

    fn set_phase(&mut self, phase: Phase) {
        self.phase = phase;
        self.phase_started = Instant::now();
        self.flash_until = None;
        self.next_frame = match phase {
            Phase::Listening | Phase::Thinking => Some(Instant::now()),
            _ => None,
        };
        self.render();
    }

    /// Where the pill goes for the current size and position setting.
    fn place(&self, size: PhysicalSize<u32>) -> PhysicalPosition<i32> {
        let Some(window) = &self.window else { return PhysicalPosition::new(0, 0) };
        let (ax, ay, aw, ah) = surface::work_area(window).unwrap_or((0, 0, 1280, 720));
        let margin = (6.0 * window.scale_factor()) as i32;
        let (w, h) = (size.width as i32, size.height as i32);
        let xs = [ax + margin, ax + (aw - w) / 2, ax + aw - w - margin];
        let ys = [ay + margin, ay + (ah - h) / 2, ay + ah - h - margin];
        let (col, row) = match self.cfg.pill_position.as_str() {
            "top-left" => (0, 0),
            "top" => (1, 0),
            "top-right" => (2, 0),
            "left" => (0, 1),
            "right" => (2, 1),
            "bottom-left" => (0, 2),
            "bottom-right" => (2, 2),
            _ => (1, 2),
        };
        PhysicalPosition::new(xs[col], ys[row])
    }

    fn render(&mut self) {
        let Some(window) = self.window.clone() else { return };
        let show = self.phase != Phase::Idle || self.cfg.show_idle_pill;
        let Some(surface) = self.surface.as_mut() else { return };
        if !show {
            if self.visible {
                surface.set_visible(false);
                self.visible = false;
            }
            return;
        }
        let scale = window.scale_factor() as f32;
        let levels: Vec<f32> = self.levels.iter().copied().collect();
        let t = self.phase_started.elapsed().as_secs_f32();
        let Some(pm) = pill::draw(self.phase, self.hover, &levels, t, scale) else { return };
        let size = PhysicalSize::new(pm.width(), pm.height());
        let pos = self.place(size);
        let surface = self.surface.as_mut().unwrap();
        surface.present(&pm, pos);
        if !self.visible {
            surface.set_visible(true);
            self.visible = true;
        }
    }

    fn open_settings(&self) {
        let path = config::path();
        let result = if cfg!(windows) {
            std::process::Command::new("notepad.exe").arg(&path).spawn()
        } else if cfg!(target_os = "macos") {
            std::process::Command::new("open").arg("-t").arg(&path).spawn()
        } else {
            std::process::Command::new("xdg-open").arg(&path).spawn()
        };
        if let Err(e) = result {
            log(&format!("Couldn't open {}: {e}", path.display()));
        }
    }

    #[cfg(not(target_os = "linux"))]
    fn on_menu(&mut self, id: tray_icon::menu::MenuId, el: &ActiveEventLoop) {
        let Some(action) = self.tray.as_ref().and_then(|t| t.action(&id)) else { return };
        match action {
            tray::Action::Toggle => self.toggle(),
            tray::Action::Cleanup(on) => {
                self.cfg.cleanup = on;
                self.cfg.save();
            }
            tray::Action::Paste(on) => {
                self.cfg.paste = on;
                self.cfg.save();
            }
            tray::Action::Position(p) => {
                self.cfg.pill_position = p.to_string();
                self.cfg.save();
                self.render();
            }
            tray::Action::OpenSettings => self.open_settings(),
            tray::Action::Quit => el.exit(),
        }
    }
}

impl ApplicationHandler<UserEvent> for App {
    fn resumed(&mut self, el: &ActiveEventLoop) {
        if self.window.is_some() {
            return;
        }
        let attrs = Window::default_attributes()
            .with_title("Murmur")
            .with_decorations(false)
            .with_resizable(false)
            .with_window_level(WindowLevel::AlwaysOnTop)
            .with_visible(false)
            .with_active(false)
            .with_inner_size(PhysicalSize::new(40u32, 14u32));
        #[cfg(windows)]
        let attrs = {
            use winit::platform::windows::WindowAttributesExtWindows;
            attrs.with_skip_taskbar(true)
        };
        #[cfg(target_os = "linux")]
        let attrs = {
            use winit::platform::x11::{WindowAttributesExtX11, WindowType};
            // On X11: no window-manager frame, never focused, above other windows.
            attrs.with_override_redirect(true).with_x11_window_type(vec![WindowType::Notification])
        };
        let window = match el.create_window(attrs) {
            Ok(w) => Rc::new(w),
            Err(e) => {
                log(&format!("Couldn't create the pill window: {e}"));
                el.exit();
                return;
            }
        };
        match surface::Surface::new(window.clone()) {
            Ok(s) => self.surface = Some(s),
            Err(e) => log(&format!("Couldn't draw the pill: {e}")),
        }
        self.window = Some(window);

        #[cfg(not(target_os = "linux"))]
        match tray::Tray::new(&self.cfg) {
            Ok(t) => self.tray = Some(t),
            Err(e) => log(&format!("Couldn't create the tray icon: {e}")),
        }

        // First run: fetch the model now rather than on the first dictation.
        let model_file = config::models_dir().join(format!("ggml-{}.bin", self.cfg.model));
        if !model_file.exists() {
            let _ = self.engine.send(Job::Preload);
        }
        self.render();
    }

    fn user_event(&mut self, el: &ActiveEventLoop, event: UserEvent) {
        match event {
            UserEvent::HotKey(e) => self.on_hotkey(e),
            UserEvent::Engine(e) => self.on_engine(e),
            UserEvent::Delivered(r) => self.on_delivered(r),
            #[cfg(not(target_os = "linux"))]
            UserEvent::Menu(id) => self.on_menu(id, el),
        }
        let _ = el;
    }

    fn window_event(&mut self, el: &ActiveEventLoop, _id: WindowId, event: WindowEvent) {
        match event {
            WindowEvent::MouseInput { state: ElementState::Released, button: MouseButton::Left, .. } => self.toggle(),
            #[cfg(target_os = "linux")]
            WindowEvent::MouseInput { state: ElementState::Released, button: MouseButton::Right, .. } => el.exit(),
            WindowEvent::CursorEntered { .. } if !self.hover => {
                self.hover = true;
                if self.phase == Phase::Idle {
                    self.render();
                }
            }
            WindowEvent::CursorLeft { .. } if self.hover => {
                self.hover = false;
                if self.phase == Phase::Idle {
                    self.render();
                }
            }
            WindowEvent::ScaleFactorChanged { .. } | WindowEvent::RedrawRequested => self.render(),
            WindowEvent::CloseRequested => el.exit(),
            _ => {}
        }
    }

    fn about_to_wait(&mut self, el: &ActiveEventLoop) {
        let now = Instant::now();
        if self.flash_until.is_some_and(|t| now >= t) {
            self.set_phase(Phase::Idle);
        }
        if let Some(due) = self.next_frame {
            if now >= due {
                if self.phase == Phase::Listening {
                    let level = self.recorder.as_ref().map_or(0.0, |r| r.level());
                    self.levels.pop_front();
                    self.levels.push_back(level);
                }
                self.render();
                let frame = if self.phase == Phase::Listening { METER_FRAME } else { WAVE_FRAME };
                self.next_frame = Some(now + frame);
            }
        }
        // Sleep until the next frame or flash timeout; with neither, sleep until an event arrives.
        let wake = [self.next_frame, self.flash_until].into_iter().flatten().min();
        el.set_control_flow(match wake {
            Some(t) => ControlFlow::WaitUntil(t),
            None => ControlFlow::Wait,
        });
    }

    fn exiting(&mut self, _el: &ActiveEventLoop) {
        self.recorder = None;
    }
}

/// `murmur --transcribe clip.wav` prints the raw and cleaned text and how long each step took.
/// `murmur --clean "um some text"` runs only the cleanup.
fn cli(args: &[String]) -> Option<i32> {
    match args.first().map(String::as_str) {
        Some("--clean") => {
            let cfg = Config::load();
            println!("{}", cleanup::clean(&args[1..].join(" "), &cfg.vocabulary));
            Some(0)
        }
        Some("--transcribe") => {
            let Some(path) = args.get(1) else {
                eprintln!("usage: murmur --transcribe clip.wav");
                return Some(2);
            };
            let cfg = Config::load();
            let samples = match wav::read_16k_mono(path) {
                Ok(s) => s,
                Err(e) => {
                    eprintln!("{path}: {e}");
                    return Some(1);
                }
            };
            let (tx, rx) = std::sync::mpsc::channel();
            let engine = engine::spawn(
                engine::Settings {
                    model: cfg.model.clone(),
                    language: cfg.whisper_language(),
                    threads: cfg.threads(),
                    prompt: cfg.vocabulary.join(", "),
                    unload_after: Duration::from_secs(60),
                },
                move |e| {
                    let _ = tx.send(e);
                },
            );
            let t0 = Instant::now();
            let _ = engine.send(Job::Preload);
            let _ = engine.send(Job::Transcribe { id: 1, samples });
            let mut loaded = None;
            for e in rx {
                match e {
                    EngineEvent::Downloading(f) => eprint!("\rdownloading model {:>3.0}%", f * 100.0),
                    EngineEvent::Ready => loaded = Some(t0.elapsed()),
                    EngineEvent::Failed(m) => {
                        eprintln!("{m}");
                        return Some(1);
                    }
                    EngineEvent::Transcribed { result, .. } => {
                        let total = t0.elapsed();
                        match result {
                            Ok(raw) => {
                                let t1 = Instant::now();
                                let cleaned = cleanup::clean(&raw, &cfg.vocabulary);
                                let clean_time = t1.elapsed();
                                let load = loaded.unwrap_or_default();
                                println!("raw:     {raw}");
                                println!("cleaned: {cleaned}");
                                println!(
                                    "model {} ({} threads): load {:.2}s, transcribe {:.2}s, cleanup {}us",
                                    cfg.model,
                                    cfg.threads(),
                                    load.as_secs_f32(),
                                    (total - load).as_secs_f32(),
                                    clean_time.as_micros()
                                );
                                return Some(0);
                            }
                            Err(m) => {
                                eprintln!("{m}");
                                return Some(1);
                            }
                        }
                    }
                }
            }
            Some(1)
        }
        Some("--help") | Some("-h") => {
            println!("Murmur: local voice dictation.\n\n  murmur                      run (tray/pill)\n  murmur --transcribe a.wav   transcribe a file and print the result\n  murmur --clean \"text\"       run the cleanup on some text\n\nSettings: {}", config::path().display());
            Some(0)
        }
        _ => None,
    }
}

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    if let Some(code) = cli(&args) {
        std::process::exit(code);
    }

    let cfg = Config::load();
    #[allow(unused_mut)]
    let mut builder = EventLoop::<UserEvent>::with_user_event();
    #[cfg(target_os = "macos")]
    {
        use winit::platform::macos::{ActivationPolicy, EventLoopBuilderExtMacOS};
        builder.with_activation_policy(ActivationPolicy::Accessory);
    }
    let event_loop = match builder.build() {
        Ok(el) => el,
        Err(e) => {
            log(&format!("Couldn't start: {e}"));
            std::process::exit(1);
        }
    };
    event_loop.set_control_flow(ControlFlow::Wait);
    let mut app = App::new(cfg, event_loop.create_proxy());
    if let Err(e) = event_loop.run_app(&mut app) {
        log(&format!("Event loop ended with an error: {e}"));
    }
}
