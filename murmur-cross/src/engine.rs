//! Whisper (whisper.cpp) on a worker thread.
//!
//! The model is loaded when you start talking (so it's ready by the time you stop) and freed
//! after a few idle minutes. Nothing runs between dictations: the thread just waits on a channel.

use std::io::{Read, Write};
use std::path::PathBuf;
use std::sync::mpsc::{self, RecvTimeoutError, Sender};
use std::time::Duration;
use whisper_rs::{FullParams, SamplingStrategy, WhisperContext, WhisperContextParameters};

pub enum Job {
    /// Make sure the model is downloaded and loaded.
    Preload,
    Transcribe { id: u64, samples: Vec<f32> },
}

pub enum EngineEvent {
    /// Downloading the model for the first time: fraction done, 0...1.
    Downloading(f32),
    Ready,
    Transcribed { id: u64, result: Result<String, String> },
    Failed(String),
}

pub struct Settings {
    pub model: String,
    pub language: Option<String>,
    pub threads: usize,
    pub prompt: String,
    pub unload_after: Duration,
}

pub fn spawn(settings: Settings, notify: impl Fn(EngineEvent) + Send + 'static) -> Sender<Job> {
    let (tx, rx) = mpsc::channel::<Job>();
    std::thread::Builder::new()
        .name("whisper".into())
        .spawn(move || {
            whisper_rs::install_logging_hooks();
            let mut ctx: Option<WhisperContext> = None;
            loop {
                // With no model loaded there's nothing to time out: sleep until the next job.
                let next = if ctx.is_some() {
                    rx.recv_timeout(settings.unload_after)
                } else {
                    rx.recv().map_err(|_| RecvTimeoutError::Disconnected)
                };
                let job = match next {
                    Ok(job) => job,
                    Err(RecvTimeoutError::Timeout) => {
                        // Idle: give the memory back. The thread itself costs nothing while it waits.
                        ctx = None;
                        continue;
                    }
                    Err(RecvTimeoutError::Disconnected) => break,
                };
                if ctx.is_none() {
                    match load(&settings, &notify) {
                        Ok(c) => {
                            ctx = Some(c);
                            notify(EngineEvent::Ready);
                        }
                        Err(e) => {
                            if let Job::Transcribe { id, .. } = job {
                                notify(EngineEvent::Transcribed { id, result: Err(e) });
                            } else {
                                notify(EngineEvent::Failed(e));
                            }
                            continue;
                        }
                    }
                }
                if let (Job::Transcribe { id, samples }, Some(c)) = (job, ctx.as_ref()) {
                    let result = transcribe(c, &settings, &samples);
                    notify(EngineEvent::Transcribed { id, result });
                }
            }
        })
        .expect("start whisper thread");
    tx
}

fn model_path(model: &str) -> Result<PathBuf, String> {
    if model.is_empty() || !model.chars().all(|c| c.is_ascii_alphanumeric() || "._-".contains(c)) {
        return Err(format!("Invalid model name \"{model}\" in settings"));
    }
    Ok(crate::config::models_dir().join(format!("ggml-{model}.bin")))
}

fn load(settings: &Settings, notify: &impl Fn(EngineEvent)) -> Result<WhisperContext, String> {
    let path = model_path(&settings.model)?;
    if !path.exists() {
        download(&settings.model, &path, notify)?;
    }
    let path_str = path.to_str().ok_or("Model path isn't valid UTF-8")?;
    WhisperContext::new_with_params(path_str, WhisperContextParameters::default())
        .map_err(|e| format!("Couldn't load Whisper model: {e}"))
}

/// One-time download from the whisper.cpp model repository on Hugging Face.
fn download(model: &str, dest: &PathBuf, notify: &impl Fn(EngineEvent)) -> Result<(), String> {
    let url = format!("https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-{model}.bin");
    std::fs::create_dir_all(dest.parent().unwrap()).map_err(|e| e.to_string())?;
    let part = dest.with_extension("part");
    let fail = |e: String| format!("Couldn't download the Whisper model ({model}): {e}");

    let resp = ureq::get(&url).call().map_err(|e| fail(e.to_string()))?;
    let total: u64 = resp.header("Content-Length").and_then(|s| s.parse().ok()).unwrap_or(0);
    let mut reader = resp.into_reader();
    let mut file = std::fs::File::create(&part).map_err(|e| fail(e.to_string()))?;
    let mut buf = vec![0u8; 256 * 1024];
    let mut done: u64 = 0;
    let mut last_shown = -1i32;
    notify(EngineEvent::Downloading(0.0));
    loop {
        let n = reader.read(&mut buf).map_err(|e| fail(e.to_string()))?;
        if n == 0 {
            break;
        }
        file.write_all(&buf[..n]).map_err(|e| fail(e.to_string()))?;
        done += n as u64;
        if total > 0 {
            let pct = (done * 100 / total) as i32;
            if pct != last_shown {
                last_shown = pct;
                notify(EngineEvent::Downloading(pct as f32 / 100.0));
            }
        }
    }
    file.flush().map_err(|e| fail(e.to_string()))?;
    drop(file);
    if total > 0 && done != total {
        let _ = std::fs::remove_file(&part);
        return Err(fail("the download was cut short".into()));
    }
    std::fs::rename(&part, dest).map_err(|e| fail(e.to_string()))
}

fn transcribe(ctx: &WhisperContext, settings: &Settings, samples: &[f32]) -> Result<String, String> {
    let mut state = ctx.create_state().map_err(|e| e.to_string())?;
    let mut params = FullParams::new(SamplingStrategy::Greedy { best_of: 1 });
    params.set_n_threads(settings.threads as i32);
    params.set_language(Some(settings.language.as_deref().unwrap_or("auto")));
    if !settings.prompt.is_empty() {
        params.set_initial_prompt(&settings.prompt);
    }
    params.set_no_context(true);
    params.set_temperature(0.0);
    params.set_suppress_blank(true);
    params.set_no_speech_thold(0.6);
    params.set_print_special(false);
    params.set_print_progress(false);
    params.set_print_realtime(false);
    params.set_print_timestamps(false);

    // Whisper works on 30 s windows; pad short clips with a little silence so they don't get cut.
    let mut audio = samples.to_vec();
    if audio.len() < 16000 {
        audio.resize(16000 + 1600, 0.0);
    }
    state.full(params, &audio).map_err(|e| format!("Whisper: {e}"))?;
    let n = state.full_n_segments().map_err(|e| e.to_string())?;
    let mut text = String::new();
    for i in 0..n {
        let seg = state.full_get_segment_text(i).map_err(|e| e.to_string())?;
        let seg = seg.trim();
        if !seg.is_empty() {
            if !text.is_empty() {
                text.push(' ');
            }
            text.push_str(seg);
        }
    }
    Ok(text)
}
