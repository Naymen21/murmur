//! Reads a WAV file (16-bit PCM or 32-bit float, any rate, any channel count) for `--transcribe`.

pub fn read_16k_mono(path: &str) -> Result<Vec<f32>, String> {
    let data = std::fs::read(path).map_err(|e| e.to_string())?;
    parse(&data)
}

fn u16_at(b: &[u8], i: usize) -> u16 {
    u16::from_le_bytes([b[i], b[i + 1]])
}
fn u32_at(b: &[u8], i: usize) -> u32 {
    u32::from_le_bytes([b[i], b[i + 1], b[i + 2], b[i + 3]])
}

pub fn parse(b: &[u8]) -> Result<Vec<f32>, String> {
    if b.len() < 12 || &b[0..4] != b"RIFF" || &b[8..12] != b"WAVE" {
        return Err("not a WAV file".into());
    }
    let mut fmt: Option<(u16, u16, u32, u16)> = None;
    let mut i = 12;
    while i + 8 <= b.len() {
        let id = &b[i..i + 4];
        let len = u32_at(b, i + 4) as usize;
        let body = i + 8;
        let end = (body + len).min(b.len());
        if id == b"fmt " && len >= 16 {
            let mut format = u16_at(b, body);
            if format == 0xFFFE && len >= 26 {
                format = u16_at(b, body + 24); // WAVE_FORMAT_EXTENSIBLE: sub-format GUID starts with the format tag
            }
            fmt = Some((format, u16_at(b, body + 2), u32_at(b, body + 4), u16_at(b, body + 14)));
        } else if id == b"data" {
            let (format, channels, rate, bits) = fmt.ok_or("WAV data before format")?;
            let channels = channels.max(1) as usize;
            let raw = &b[body..end];
            let mono: Vec<f32> = match (format, bits) {
                (1, 16) => raw
                    .chunks_exact(2 * channels)
                    .map(|f| f.chunks_exact(2).map(|s| i16::from_le_bytes([s[0], s[1]]) as f32 / 32768.0).sum::<f32>() / channels as f32)
                    .collect(),
                (3, 32) => raw
                    .chunks_exact(4 * channels)
                    .map(|f| f.chunks_exact(4).map(|s| f32::from_le_bytes([s[0], s[1], s[2], s[3]])).sum::<f32>() / channels as f32)
                    .collect(),
                _ => return Err(format!("unsupported WAV format {format} with {bits} bits (use 16-bit PCM or 32-bit float)")),
            };
            return Ok(crate::audio::resample_to_16k(&mono, rate));
        }
        i = body + len + (len & 1);
    }
    Err("WAV file has no audio data".into())
}

#[cfg(test)]
mod tests {
    #[test]
    fn parses_pcm16_stereo() {
        let samples: [i16; 4] = [16384, 16384, -16384, -16384];
        let mut b = Vec::new();
        b.extend_from_slice(b"RIFF");
        b.extend_from_slice(&(36u32 + 8).to_le_bytes());
        b.extend_from_slice(b"WAVEfmt ");
        b.extend_from_slice(&16u32.to_le_bytes());
        b.extend_from_slice(&1u16.to_le_bytes()); // PCM
        b.extend_from_slice(&2u16.to_le_bytes()); // stereo
        b.extend_from_slice(&16000u32.to_le_bytes());
        b.extend_from_slice(&(16000u32 * 4).to_le_bytes());
        b.extend_from_slice(&4u16.to_le_bytes());
        b.extend_from_slice(&16u16.to_le_bytes());
        b.extend_from_slice(b"data");
        b.extend_from_slice(&8u32.to_le_bytes());
        for s in samples {
            b.extend_from_slice(&s.to_le_bytes());
        }
        let out = super::parse(&b).unwrap();
        assert_eq!(out, vec![0.5, -0.5]);
    }
}
