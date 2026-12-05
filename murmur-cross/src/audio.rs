//! Microphone capture. The input stream only exists while you're dictating, so the mic
//! (and its privacy indicator) is off the rest of the time.

use cpal::traits::{DeviceTrait, HostTrait, StreamTrait};
use cpal::{SampleFormat, Stream};
use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::{Arc, Mutex};

pub struct Recorder {
    stream: Stream,
    buffer: Arc<Mutex<Vec<f32>>>,
    rate: u32,
    /// Latest input level, 0...1, stored as f32 bits.
    level: Arc<AtomicU32>,
}

impl Recorder {
    pub fn start() -> Result<Recorder, String> {
        let host = cpal::default_host();
        let device = host.default_input_device().ok_or("No microphone found")?;
        let config = device.default_input_config().map_err(|e| format!("Microphone: {e}"))?;
        let rate = config.sample_rate().0;
        let channels = config.channels() as usize;
        let format = config.sample_format();
        let stream_config: cpal::StreamConfig = config.into();

        let buffer = Arc::new(Mutex::new(Vec::with_capacity(rate as usize * 30)));
        let level = Arc::new(AtomicU32::new(0));
        let err = |e: cpal::StreamError| eprintln!("murmur: audio error: {e}");

        macro_rules! build {
            ($t:ty, $to_f32:expr) => {{
                let buffer = buffer.clone();
                let level = level.clone();
                device.build_input_stream(
                    &stream_config,
                    move |data: &[$t], _| {
                        let to_f32 = $to_f32;
                        let mut sum = 0.0f32;
                        let mut frames = 0usize;
                        let mut buf = buffer.lock().unwrap();
                        for frame in data.chunks(channels) {
                            let mono = frame.iter().map(|&s| to_f32(s)).sum::<f32>() / channels as f32;
                            buf.push(mono);
                            sum += mono * mono;
                            frames += 1;
                        }
                        drop(buf);
                        if frames > 0 {
                            let rms = (sum / frames as f32).sqrt();
                            // Speech RMS is roughly 0.01-0.2; map it to a meter that moves.
                            let shown = (rms * 6.0).sqrt().min(1.0);
                            level.store(shown.to_bits(), Ordering::Relaxed);
                        }
                    },
                    err,
                    None,
                )
            }};
        }

        let stream = match format {
            SampleFormat::F32 => build!(f32, |s: f32| s),
            SampleFormat::I16 => build!(i16, |s: i16| s as f32 / 32768.0),
            SampleFormat::U16 => build!(u16, |s: u16| (s as f32 - 32768.0) / 32768.0),
            SampleFormat::I32 => build!(i32, |s: i32| s as f32 / 2147483648.0),
            other => return Err(format!("Unsupported microphone format {other:?}")),
        }
        .map_err(|e| format!("Microphone: {e}"))?;
        stream.play().map_err(|e| format!("Microphone: {e}"))?;
        Ok(Recorder { stream, buffer, rate, level })
    }

    pub fn level(&self) -> f32 {
        f32::from_bits(self.level.load(Ordering::Relaxed))
    }

    /// Stops the microphone and returns 16 kHz mono samples for Whisper.
    pub fn finish(self) -> Vec<f32> {
        drop(self.stream);
        let samples = std::mem::take(&mut *self.buffer.lock().unwrap());
        resample_to_16k(&samples, self.rate)
    }
}

/// Resamples by averaging each output sample's window of input samples (a box filter, which also
/// keeps high frequencies from folding back into the speech band). Good enough for speech.
pub fn resample_to_16k(input: &[f32], rate: u32) -> Vec<f32> {
    if rate == 16000 || input.is_empty() {
        return input.to_vec();
    }
    let ratio = rate as f64 / 16000.0;
    let out_len = (input.len() as f64 / ratio) as usize;
    let mut out = Vec::with_capacity(out_len);
    for k in 0..out_len {
        let start = (k as f64 * ratio) as usize;
        let end = (((k + 1) as f64 * ratio) as usize).clamp(start + 1, input.len());
        let window = &input[start..end];
        out.push(window.iter().sum::<f32>() / window.len() as f32);
    }
    out
}

#[cfg(test)]
mod tests {
    #[test]
    fn resample_length() {
        let v = vec![0.5f32; 48000];
        let out = super::resample_to_16k(&v, 48000);
        assert_eq!(out.len(), 16000);
        assert!((out[100] - 0.5).abs() < 1e-6);
        assert_eq!(super::resample_to_16k(&v, 44100).len(), 17414);
    }
}
