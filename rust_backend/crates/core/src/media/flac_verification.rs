//! Complete FLAC verification for duplicate cleanup: every declared sample
//! must decode and the STREAMINFO checksum, when present, must match.
//!
//! A duplicate copy is only deleted after the retained file's audio is verified in full.
//! The STREAMINFO checksum is optional in the format, so a missing one still
//! requires every declared sample to decode successfully; a present one must
//! match the decoded audio.

use md5::{Digest, Md5};
use std::fs::File;
use std::io::{BufReader, Read, Seek, SeekFrom};

#[derive(Debug, PartialEq, Eq)]
pub enum FlacVerificationError {
    Failed(String),
}

impl std::fmt::Display for FlacVerificationError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Failed(message) => write!(f, "FLAC verification: {message}"),
        }
    }
}

impl std::error::Error for FlacVerificationError {}

impl From<String> for FlacVerificationError {
    fn from(message: String) -> Self {
        Self::Failed(message)
    }
}

/// What the stream as a whole gathers while its samples decode.
struct StreamDetail {
    /// The running checksum of the decoded audio, for a stream that stores
    /// one to compare.
    digest: Option<Md5>,
    stored: [u8; 16],
    bytes_per_sample: usize,
    frames: u64,
    buffer: Vec<u8>,
}

impl StreamDetail {
    fn new(stored: [u8; 16], bits: u32) -> Self {
        Self {
            digest: Some(Md5::new()),
            stored,
            bytes_per_sample: bits.div_ceil(8) as usize,
            frames: 0,
            buffer: Vec::new(),
        }
    }

    /// The checksum covers the samples interleaved, each sign-extended to
    /// whole bytes, little-endian.
    fn block(&mut self, block: &claxon::Block) {
        self.frames += u64::from(block.duration());
        let Some(digest) = &mut self.digest else {
            return;
        };
        let duration = block.duration() as usize;
        let num_channels = block.channels() as usize;
        let bps = self.bytes_per_sample;
        let total_bytes = duration * num_channels * bps;
        self.buffer.clear();
        self.buffer.reserve(total_bytes);

        if num_channels == 2 && bps == 2 {
            let left = block.channel(0);
            let right = block.channel(1);
            for (&l, &r) in left[..duration].iter().zip(&right[..duration]) {
                let lb = (l as i16).to_le_bytes();
                let rb = (r as i16).to_le_bytes();
                self.buffer.extend_from_slice(&[lb[0], lb[1], rb[0], rb[1]]);
            }
        } else if num_channels == 2 && bps == 3 {
            let left = block.channel(0);
            let right = block.channel(1);
            for (&l, &r) in left[..duration].iter().zip(&right[..duration]) {
                let lb = l.to_le_bytes();
                let rb = r.to_le_bytes();
                self.buffer
                    .extend_from_slice(&[lb[0], lb[1], lb[2], rb[0], rb[1], rb[2]]);
            }
        } else if num_channels <= 8 {
            let mut channels: [&[i32]; 8] = [&[]; 8];
            for (ch, slot) in channels.iter_mut().enumerate().take(num_channels) {
                *slot = block.channel(ch as u32);
            }
            let active = &channels[..num_channels];
            for frame in 0..duration {
                for channel in active {
                    self.buffer
                        .extend_from_slice(&channel[frame].to_le_bytes()[..bps]);
                }
            }
        } else {
            let channels: Vec<&[i32]> = (0..block.channels()).map(|ch| block.channel(ch)).collect();
            for frame in 0..duration {
                for channel in &channels {
                    self.buffer
                        .extend_from_slice(&channel[frame].to_le_bytes()[..bps]);
                }
            }
        }
        digest.update(&self.buffer);
    }
}

fn starts_with_flac(file: &mut File) -> Result<bool, FlacVerificationError> {
    let mut head = [0u8; 4];
    let mut read = 0;
    while read < head.len() {
        match file.read(&mut head[read..]) {
            Ok(0) => break,
            Ok(n) => read += n,
            Err(error) => return Err(error.to_string().into()),
        }
    }
    file.seek(SeekFrom::Start(0))
        .map_err(|error| error.to_string())?;
    Ok(read == head.len() && &head == b"fLaC")
}

/// Verifies a complete FLAC stream for duplicate cleanup. A missing STREAMINFO
/// checksum still requires every declared sample to decode successfully; a
/// present checksum must match the decoded audio. Non-FLAC files return false;
/// a malformed or truncated FLAC stream returns false (or an error when the
/// header itself cannot be read).
pub fn verify_flac_audio(
    mut file: File,
    check: &dyn Fn() -> Result<(), String>,
) -> Result<bool, FlacVerificationError> {
    check()?;
    if !starts_with_flac(&mut file)? {
        return Ok(false);
    }
    let mut reader = claxon::FlacReader::new(BufReader::new(&mut file)).map_err(|error| {
        FlacVerificationError::Failed(format!("could not read FLAC header: {error}"))
    })?;
    let info = reader.streaminfo();
    let frames = info.samples.unwrap_or(0);
    let channels = info.channels;
    if frames == 0 || info.sample_rate == 0 {
        return Ok(false);
    }
    let mut stream = StreamDetail::new(info.md5sum, info.bits_per_sample);
    let mut blocks = reader.blocks();
    let mut buffer = Vec::new();
    loop {
        check()?;
        let block = match blocks.read_next_or_eof(buffer) {
            Ok(Some(block)) => block,
            Ok(None) => break,
            Err(_) => return Ok(false),
        };
        if block.channels() != channels || block.duration() == 0 {
            return Ok(false);
        }
        stream.block(&block);
        if stream.frames > frames {
            return Ok(false);
        }
        buffer = block.into_buffer();
    }
    Ok(stream.frames == frames
        && (stream.stored == [0; 16]
            || stream
                .digest
                .is_some_and(|md5| md5.finalize()[..] == stream.stored)))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::path::{Path, PathBuf};

    /// SplitMix64: deterministic noise without a dependency.
    struct Rng(u64);

    impl Rng {
        fn next_u64(&mut self) -> u64 {
            self.0 = self.0.wrapping_add(0x9E37_79B9_7F4A_7C15);
            let mut z = self.0;
            z = (z ^ (z >> 30)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
            z = (z ^ (z >> 27)).wrapping_mul(0x94D0_49BB_1331_11EB);
            z ^ (z >> 31)
        }

        /// Uniform in [0, 1).
        fn uniform(&mut self) -> f64 {
            (self.next_u64() >> 11) as f64 / (1u64 << 53) as f64
        }

        /// Standard normal via Box-Muller.
        fn normal(&mut self) -> f64 {
            let u1 = self.uniform().max(1e-300);
            let u2 = self.uniform();
            (-2.0 * u1.ln()).sqrt() * (2.0 * std::f64::consts::PI * u2).cos()
        }
    }

    fn full_band_noise(n: usize, seed: u64) -> Vec<f64> {
        let mut rng = Rng(seed);
        (0..n).map(|_| rng.normal() * 0.2).collect()
    }

    /// Maps [-1, 1) floats to integers of the given depth.
    fn quantize(y: &[f64], bits: u32) -> Vec<i32> {
        let full = 2f64.powi(bits as i32 - 1);
        y.iter()
            .map(|v| (v * full).round().clamp(-full, full - 1.0) as i32)
            .collect()
    }

    struct TempDir(PathBuf);

    impl TempDir {
        fn new(name: &str) -> Self {
            let path = std::env::temp_dir().join(format!(
                "mornye-flac-verify-{name}-{}-{}",
                std::process::id(),
                std::time::SystemTime::now()
                    .duration_since(std::time::UNIX_EPOCH)
                    .map_or(0, |d| d.as_nanos())
            ));
            std::fs::create_dir_all(&path).expect("temp dir");
            Self(path)
        }

        fn file(&self, name: &str) -> PathBuf {
            self.0.join(name)
        }
    }

    impl Drop for TempDir {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }

    struct BitWriter {
        bytes: Vec<u8>,
        bit: u32,
    }

    impl BitWriter {
        fn new() -> Self {
            Self {
                bytes: Vec::new(),
                bit: 0,
            }
        }

        fn put(&mut self, value: u64, width: u32) {
            for shift in (0..width).rev() {
                if self.bit == 0 {
                    self.bytes.push(0);
                }
                let last = self.bytes.len() - 1;
                self.bytes[last] |= (((value >> shift) & 1) as u8) << (7 - self.bit);
                self.bit = (self.bit + 1) % 8;
            }
        }
    }

    fn crc8(data: &[u8]) -> u8 {
        data.iter().fold(0u8, |mut crc, &byte| {
            crc ^= byte;
            for _ in 0..8 {
                crc = if crc & 0x80 != 0 {
                    (crc << 1) ^ 0x07
                } else {
                    crc << 1
                };
            }
            crc
        })
    }

    fn crc16(data: &[u8]) -> u16 {
        data.iter().fold(0u16, |mut crc, &byte| {
            crc ^= u16::from(byte) << 8;
            for _ in 0..8 {
                crc = if crc & 0x8000 != 0 {
                    (crc << 1) ^ 0x8005
                } else {
                    crc << 1
                };
            }
            crc
        })
    }

    /// FLAC's UTF-8-like coding of the frame number.
    fn utf8_number(value: u64) -> Vec<u8> {
        if value < 0x80 {
            return vec![value as u8];
        }
        let mut continuation = Vec::new();
        let mut rest = value;
        let mut payload_bits = 6; // bits left for the leading byte's payload
        while rest >= 1 << payload_bits {
            continuation.push(0x80 | (rest & 0x3F) as u8);
            rest >>= 6;
            payload_bits -= 1;
        }
        let count = continuation.len() + 1;
        let lead = (0xFFu16 << (8 - count)) as u8 | rest as u8;
        std::iter::once(lead)
            .chain(continuation.into_iter().rev())
            .collect()
    }

    /// Encodes `samples` (identical on every channel) as FLAC with verbatim
    /// subframes: no compression, but every CRC valid, so any decoder reads it.
    fn write_flac(path: &Path, samples: &[i32], sample_rate: u32, bits: u32, channels: u32) {
        const BLOCK: usize = 4096;
        let mut out = b"fLaC".to_vec();
        let mut info = BitWriter::new();
        info.put(BLOCK as u64, 16);
        info.put(BLOCK as u64, 16);
        info.put(0, 24);
        info.put(0, 24);
        info.put(u64::from(sample_rate), 20);
        info.put(u64::from(channels - 1), 3);
        info.put(u64::from(bits - 1), 5);
        info.put(samples.len() as u64, 36);
        info.put(0, 64);
        info.put(0, 64);
        out.extend_from_slice(&[0x80, 0, 0, 34]); // last metadata block, STREAMINFO
        out.extend_from_slice(&info.bytes);

        for (number, block) in samples.chunks(BLOCK).enumerate() {
            // Fixed blocking; 16-bit block size; sample rate from STREAMINFO;
            // independent channels; the depth spelled out, as encoders do.
            let depth_code = match bits {
                8 => 0b001,
                12 => 0b010,
                16 => 0b100,
                20 => 0b101,
                _ => 0b110, // 24
            };
            let mut frame = vec![
                0xFF,
                0xF8,
                0x70,
                (((channels - 1) << 4) | (depth_code << 1)) as u8,
            ];
            frame.extend(utf8_number(number as u64));
            frame.extend_from_slice(&((block.len() - 1) as u16).to_be_bytes());
            frame.push(crc8(&frame));
            let mut body = BitWriter::new();
            for _ in 0..channels {
                body.put(0b0000_0010, 8); // verbatim, no wasted bits
                for &sample in block {
                    body.put(u64::from(sample as u32) & ((1u64 << bits) - 1), bits);
                }
            }
            frame.extend(body.bytes);
            let crc = crc16(&frame);
            frame.extend_from_slice(&crc.to_be_bytes());
            out.extend(frame);
        }
        std::fs::write(path, out).expect("write flac");
    }

    /// Writes the checksum of `samples`, the same on every channel, into the
    /// stream header of the FLAC at `path`.
    fn store_checksum(path: &Path, samples: &[i32], bits: u32, channels: u32) {
        let mut digest = Md5::new();
        for sample in samples {
            for _ in 0..channels {
                digest.update(&sample.to_le_bytes()[..(bits / 8) as usize]);
            }
        }
        let mut bytes = std::fs::read(path).expect("flac");
        bytes[26..42].copy_from_slice(&digest.finalize());
        std::fs::write(path, bytes).expect("flac with checksum");
    }

    #[test]
    fn duplicate_survivor_needs_all_flac_samples_and_a_matching_checksum_when_present() {
        let dir = TempDir::new("duplicate-survivor");
        let path = dir.file("song.flac");
        let valid = || verify_flac_audio(File::open(&path).unwrap(), &|| Ok(())).unwrap();
        let samples = quantize(&full_band_noise(40_000, 3), 24);
        write_flac(&path, &samples, 96_000, 24, 2);
        assert!(valid());
        let mut bytes = std::fs::read(&path).unwrap();
        // A complete last block alone cannot establish the declared duration.
        bytes[25] ^= 1;
        std::fs::write(&path, &bytes).unwrap();
        assert!(!valid());
        bytes[25] ^= 1;
        std::fs::write(&path, &bytes).unwrap();
        store_checksum(&path, &samples, 24, 2);
        assert!(valid());
        let mut bytes = std::fs::read(&path).unwrap();
        bytes[30] ^= 1;
        std::fs::write(&path, &bytes).unwrap();
        assert!(!valid());
        bytes[30] ^= 1;
        bytes.truncate(bytes.len() - 5_000);
        std::fs::write(&path, &bytes).unwrap();
        assert!(!valid());
    }
}
