//! What a file under a Dolby name holds. The name says nothing, so reading goes
//! by the first bytes. Nothing here decides what may be written.

use super::containers::OggPage;
use super::{id3, read_prefix};
use std::io::{Read, Seek, SeekFrom};

/// The container of a file under a Dolby name, told by its first bytes; the
/// name itself when nothing can be told. Raw AC-3 and E-AC-3 report "raw_ac3"
/// and "raw_eac3".
pub(super) fn dolby_named_container<'a>(
    source: &mut (impl Read + Seek),
    header: &[u8],
    format: &'a str,
) -> Result<&'a str, String> {
    if header.len() >= 8
        && matches!(
            &header[4..8],
            b"ftyp" | b"moov" | b"mdat" | b"free" | b"skip" | b"wide"
        )
    {
        return Ok("m4a");
    }
    let offset = id3::v2_tag_length(header).unwrap_or(0);
    let mut start = [0; 12];
    let count = read_prefix(source, offset, &mut start)?;
    let start = &start[..count];
    // The stream version (bsid) tells AC-3 from E-AC-3.
    if count >= 6 && start.starts_with(&[0x0b, 0x77]) {
        match start[5] >> 3 {
            0..=10 => return Ok("raw_ac3"),
            11..=16 => return Ok("raw_eac3"),
            _ => {}
        }
    }
    Ok(match start {
        [b'f', b'L', b'a', b'C', ..] => "flac",
        [b'O', b'g', b'g', b'S', ..] => ogg_codec(source)?.unwrap_or(format),
        [b'R', b'I', b'F', b'F', _, _, _, _, b'W', b'A', b'V', b'E'] => "wav",
        [
            b'F',
            b'O',
            b'R',
            b'M',
            _,
            _,
            _,
            _,
            b'A',
            b'I',
            b'F',
            b'F' | b'C',
        ] => "aiff",
        [b'M', b'A', b'C', b' ', ..] => "ape",
        [b'w', b'v', b'p', b'k', ..] => "wv",
        [b'M', b'P', b'C', b'K', ..] | [b'M', b'P', b'+', ..] => "mpc",
        // A sync word alone is too common: the second frame must be there.
        _ if two_frames(source, offset, adts_frame)? => "adts",
        _ if two_frames(source, offset, mp3_frame)? => "mp3",
        _ => format,
    })
}

fn exact<const N: usize>(
    source: &mut (impl Read + Seek),
    offset: u64,
) -> Result<Option<[u8; N]>, String> {
    let mut data = [0; N];
    Ok((read_prefix(source, offset, &mut data)? == N).then_some(data))
}

/// A frame's length and the header bits every frame of its stream repeats.
type Frame = fn(&[u8; 7]) -> Option<(u64, [u8; 2])>;

fn two_frames(source: &mut (impl Read + Seek), offset: u64, frame: Frame) -> Result<bool, String> {
    let Some((first, stream)) = exact::<7>(source, offset)?.and_then(|header| frame(&header))
    else {
        return Ok(false);
    };
    Ok(exact::<7>(source, offset + first)?
        .and_then(|header| frame(&header))
        .is_some_and(|(_, next)| next == stream))
}

fn adts_frame(header: &[u8; 7]) -> Option<(u64, [u8; 2])> {
    let length = (u64::from(header[3] & 0x03) << 11)
        | (u64::from(header[4]) << 3)
        | u64::from(header[5] >> 5);
    // A frame is longer than its header, which a checksum makes two bytes longer.
    let empty = if header[1] & 1 == 0 { 9 } else { 7 };
    (crate::media::is_adts_frame(header) && (header[2] >> 2) & 0x0f < 13 && length > empty)
        .then_some((length, [header[1], header[2] & 0xfc]))
}

/// MPEG audio Layer III with a stated bit rate.
fn mp3_frame(header: &[u8; 7]) -> Option<(u64, [u8; 2])> {
    let version = (header[1] >> 3) & 3;
    let rate = usize::from((header[2] >> 2) & 3);
    let bitrate = usize::from(header[2] >> 4);
    if header[0] != 0xff
        || header[1] & 0xe0 != 0xe0
        || (header[1] >> 1) & 3 != 1
        || version == 1
        || rate == 3
        || bitrate == 0
        || bitrate == 15
    {
        return None;
    }
    let (bitrates, slots): ([u64; 14], u64) = if version == 3 {
        (
            [
                32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320,
            ],
            144,
        )
    } else {
        (
            [8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160],
            72,
        )
    };
    // MPEG 2.5 quarters and MPEG 2 halves the MPEG 1 sample rates.
    let samples = [44_100, 48_000, 32_000][rate]
        >> match version {
            3 => 0,
            2 => 1,
            _ => 2,
        };
    let padding = u64::from((header[2] >> 1) & 1);
    Some((
        slots * bitrates[bitrate - 1] * 1000 / samples + padding,
        [header[1], header[2] & 0x0c],
    ))
}

/// The codec of an Ogg stream, told by its first page.
fn ogg_codec(source: &mut (impl Read + Seek)) -> Result<Option<&'static str>, String> {
    source
        .seek(SeekFrom::Start(0))
        .map_err(|error| error.to_string())?;
    Ok(match OggPage::read(source) {
        Ok(Some(first)) if first.data.starts_with(b"OpusHead") => Some("opus"),
        Ok(Some(first)) if first.data.starts_with(b"\x01vorbis") => Some("ogg"),
        _ => None,
    })
}
