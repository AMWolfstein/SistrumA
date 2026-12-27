//! Backend audio tag editing: FLAC fields, file metadata, M4A freeform atoms, and AC-4 metadata.

use super::Backend;
use crate::files::{ExtensionFiles, FilePath};
use cap_std::fs::{File, OpenOptions};
use mornye_core::tags::{
    embed_flac_metadata, rewrite_ac4_config, rewrite_ac4_metadata, rewrite_audio_tags,
    rewrite_flac_tags_if_changed, rewrite_m4a_freeform,
};
use serde_json::{Value, json};
use std::cell::RefCell;
use std::collections::BTreeMap;
use std::io::{Read, Seek};

impl Backend {
    pub fn rewrite_split_artist_tags(
        &self,
        path: &str,
        artist: &str,
        album_artist: &str,
        check: &dyn Fn() -> Result<(), String>,
    ) -> Result<String, String> {
        let fields = BTreeMap::from([
            ("ARTIST".into(), artist.into()),
            ("ALBUMARTIST".into(), album_artist.into()),
        ]);
        self.embed_flac_fields_response(
            path,
            &fields,
            "split_vorbis",
            (
                "Failed to rewrite artist tags",
                "Split artist tags written successfully",
            ),
            check,
        )
    }

    pub(super) fn embed_flac_fields_response(
        &self,
        path: &str,
        fields: &BTreeMap<String, String>,
        artist_mode: &str,
        messages: (&str, &str),
        check: &dyn Fn() -> Result<(), String>,
    ) -> Result<String, String> {
        let _operation = self.enter()?;
        let failure = RefCell::new(None::<String>);
        let check = || {
            if let Some(error) = failure.borrow().as_ref() {
                return Err(error.clone());
            }
            self.check().and_then(|()| check()).inspect_err(|error| {
                *failure.borrow_mut() = Some(error.clone());
            })
        };
        check()?;
        self.environment()
            .native_files()?
            .resolve_legacy(path)?
            .native_display()?;
        if let Err(error) = self.rewrite_tag_file(path, &check, |source, output, _| {
            dolby_read_only(path, source)?;
            embed_flac_metadata(source, output, fields, artist_mode, None, &check)?;
            Ok(true)
        }) {
            check()?;
            return Ok(
                crate::download::native_error_response(&format!("{}: {error}", messages.0))
                    .to_string(),
            );
        }
        Ok(json!({"success":true,"message":messages.1}).to_string())
    }

    /// Preserve the application facade, including native-editor fallback to
    /// FFmpeg. Permission and lifecycle failures must never become success.
    pub fn edit_file_metadata(
        &self,
        path: &str,
        metadata_json: &str,
        check: &dyn Fn() -> Result<(), String>,
    ) -> Result<Value, String> {
        let _operation = self.enter()?;
        let failure = RefCell::new(None::<String>);
        let check = || {
            if let Some(error) = failure.borrow().as_ref() {
                return Err(error.clone());
            }
            self.check().and_then(|()| check()).inspect_err(|error| {
                *failure.borrow_mut() = Some(error.clone());
            })
        };
        check()?;
        let decoded: Option<BTreeMap<String, Option<String>>> = serde_json::from_str(metadata_json)
            .map_err(|error| format!("invalid metadata JSON: {error}"))?;
        let null_fields = decoded.is_none();
        let fields: BTreeMap<String, String> = decoded
            .unwrap_or_default()
            .into_iter()
            .map(|(key, value)| (key, value.unwrap_or_default()))
            .collect();
        let files = self.manager.environment().native_files()?;
        let target = files.resolve_legacy(path)?;
        target.native_display()?;
        if let Some(cover) = fields.get("cover_path").filter(|p| !p.trim().is_empty()) {
            files.resolve_legacy(cover.trim())?.native_display()?;
        }
        refuse_read_only(&target, path)?;
        let lower = path.to_lowercase();
        let suffix = |extensions: &[&str]| extensions.iter().any(|ext| lower.ends_with(ext));
        let m4a = suffix(&[".m4a", ".mp4", ".m4b"]);
        let mp4 = target
            .open(OpenOptions::new().read(true))
            .ok()
            .is_some_and(|mut file| {
                let mut header = [0; 12];
                file.read(&mut header)
                    .is_ok_and(|count| count >= 8 && &header[4..8] == b"ftyp")
            });
        check()?;
        let mut replay_gain = false;
        let only_replay_gain = fields.iter().all(|(key, _)| {
            let allowed = matches!(
                key.trim().to_lowercase().as_str(),
                "replaygain_track_gain"
                    | "replaygain_track_peak"
                    | "replaygain_album_gain"
                    | "replaygain_album_peak"
            );
            replay_gain |= allowed;
            allowed
        });
        let success = |method: &str| json!({"success":true,"method":method});
        if only_replay_gain && replay_gain && (m4a || mp4) {
            self.edit_m4a_freeform(path, &fields, true, &check)
                .map_err(|error| format!("failed to write M4A metadata: {error}"))?;
            return Ok(success("native_m4a_replaygain"));
        }
        let required = if suffix(&[".flac"]) {
            if mp4 {
                return Err("failed to write FLAC metadata: file is an MP4/M4A stream under a .flac name; rename it to .m4a".into());
            }
            Some(("flac", "native", "failed to write FLAC metadata"))
        } else if suffix(&[".wav"]) {
            Some(("wav", "native_wav", "failed to write WAV metadata"))
        } else if suffix(&[".aiff", ".aif", ".aifc"]) {
            Some(("aiff", "native_aiff", "failed to write AIFF metadata"))
        } else if suffix(&[".ape", ".wv", ".mpc"]) {
            Some(("ape", "native_ape", "failed to write APE tags"))
        } else {
            None
        };
        if let Some((format, method, prefix)) = required {
            self.edit_audio_tags(path, format, &fields, &check)
                .map_err(|error| format!("{prefix}: {error}"))?;
            return Ok(success(method));
        }
        for (applicable, format, method) in [
            (suffix(&[".mp3"]), "mp3", "native_mp3"),
            (suffix(&[".ogg", ".opus"]), "ogg", "native_ogg"),
            (m4a || mp4, "m4a", "native_m4a"),
        ] {
            if applicable {
                if self.edit_audio_tags(path, format, &fields, &check).is_ok() {
                    return Ok(success(method));
                }
                // Recheck capabilities after a failed attempt too: a revoked
                // grant or replaced symlink must not be handed to FFmpeg.
                let files = self.manager.environment().native_files()?;
                let target = files.resolve_legacy(path)?;
                target.native_display()?;
                refuse_read_only(&target, path)?;
                if let Some(cover) = fields.get("cover_path").filter(|p| !p.trim().is_empty()) {
                    files.resolve_legacy(cover.trim())?.native_display()?;
                }
            }
            check()?;
        }
        Ok(
            json!({"success":true,"method":"ffmpeg","fields":if null_fields { Value::Null } else { json!(fields) }}),
        )
    }

    /// Edit supported tag containers through the same file grants and output
    /// locks as downloads/lyrics. Platform descriptors are staged by the native
    /// adapter before calling this path-based, atomic publication operation.
    pub fn edit_audio_tags(
        &self,
        path: &str,
        format: &str,
        fields: &BTreeMap<String, String>,
        check: &dyn Fn() -> Result<(), String>,
    ) -> Result<(), String> {
        let _operation = self.enter()?;
        let check = || self.check().and_then(|()| check());
        check()?;
        if !matches!(
            format,
            "flac"
                | "mp3"
                | "m4a"
                | "mp4"
                | "m4b"
                | "ogg"
                | "opus"
                | "wav"
                | "aiff"
                | "aif"
                | "aifc"
                | "ape"
                | "wv"
                | "mpc"
        ) {
            return Err(format!("unsupported tag writer: {format}"));
        }
        self.rewrite_tag_file(path, &check, |source, output, files| {
            dolby_read_only(path, source)?;
            let cover = read_cover(
                files,
                fields.get("cover_path").map(|p| p.trim()),
                matches!(format, "wav" | "aiff" | "aif" | "aifc"),
                &check,
            )?;
            if format == "flac" {
                return rewrite_flac_tags_if_changed(
                    source,
                    output,
                    fields,
                    cover.as_deref(),
                    &check,
                );
            }
            rewrite_audio_tags(source, output, format, fields, cover.as_deref(), &check)?;
            Ok(true)
        })
        .map(|_| ())
    }

    pub fn edit_m4a_freeform(
        &self,
        path: &str,
        fields: &BTreeMap<String, String>,
        replay_gain_only: bool,
        check: &dyn Fn() -> Result<(), String>,
    ) -> Result<bool, String> {
        let _operation = self.enter()?;
        let check = || self.check().and_then(|()| check());
        check()?;
        let applicable = if replay_gain_only {
            [
                "replaygain_track_gain",
                "replaygain_track_peak",
                "replaygain_album_gain",
                "replaygain_album_peak",
            ]
            .iter()
            .any(|key| fields.contains_key(*key))
        } else {
            fields.contains_key("isrc") || fields.contains_key("label")
        };
        if !applicable {
            return Ok(false);
        }
        self.rewrite_tag_file(path, &check, |source, output, _| {
            dolby_read_only(path, source)?;
            rewrite_m4a_freeform(source, output, fields, replay_gain_only, &check)
        })
    }

    pub fn ensure_ac4_config(
        &self,
        path: &str,
        reference: &str,
        check: &dyn Fn() -> Result<(), String>,
    ) -> Result<(), String> {
        let _operation = self.enter()?;
        let check = || self.check().and_then(|()| check());
        check()?;
        self.rewrite_tag_file(path, &check, |source, output, files| {
            rewrite_ac4_config(
                source,
                output,
                || {
                    files
                        .resolve_legacy(reference)?
                        .open(OpenOptions::new().read(true))
                        .map_err(|error| error.to_string())
                },
                &check,
            )
        })
        .map(|_| ())
    }

    pub fn write_ac4_metadata(
        &self,
        path: &str,
        metadata_json: &str,
        cover_path: &str,
        check: &dyn Fn() -> Result<(), String>,
    ) -> Result<bool, String> {
        let _operation = self.enter()?;
        let check = || self.check().and_then(|()| check());
        check()?;
        self.rewrite_tag_file(path, &check, |source, output, files| {
            rewrite_ac4_metadata(
                source,
                output,
                metadata_json,
                || read_cover(files, Some(cover_path), false, &check),
                &check,
            )
        })
    }

    // Callers hold the root operation guard and supply the combined root/lease check.
    pub(super) fn rewrite_tag_file(
        &self,
        path: &str,
        check: &dyn Fn() -> Result<(), String>,
        edit: impl FnOnce(&mut File, &mut File, &ExtensionFiles) -> Result<bool, String>,
    ) -> Result<bool, String> {
        let files = self.manager.environment().native_files()?;
        let target = files.resolve_legacy(path)?;
        let _lock = files.lock(&target, check)?;
        target.native_display()?;
        target.require_parent()?;
        let mut source = target
            .open(OpenOptions::new().read(true).write(true))
            .map_err(|e| e.to_string())?;
        let permissions = source.metadata().map_err(|e| e.to_string())?.permissions();
        let mut stage = target.stage_existing_parent().map_err(|e| e.to_string())?;
        stage
            .file
            .set_permissions(permissions)
            .map_err(|e| e.to_string())?;
        let changed = edit(&mut source, &mut stage.file, &files)?;
        check()?;
        drop(source);
        if changed {
            stage.publish(check)?;
        }
        Ok(changed)
    }
}

fn dolby_named(path: &str) -> bool {
    let lower = path.to_lowercase();
    [".ac3", ".ec3", ".eac3", ".ac4"]
        .iter()
        .any(|extension| lower.ends_with(extension))
}

/// A Dolby extension says nothing about the container. Under one, only an MP4,
/// told by its `ftyp` box, takes a tag; a file that holds anything else is
/// read-only.
fn dolby_read_only(path: &str, file: &mut File) -> Result<(), String> {
    if !dolby_named(path) {
        return Ok(());
    }
    let mut header = [0; 8];
    let mp4 = file.read_exact(&mut header).is_ok() && &header[4..] == b"ftyp";
    file.rewind().map_err(|error| error.to_string())?;
    if !mp4 {
        return Err(format!(
            "read-only: {path} has a Dolby extension but is not an MP4, so its tags cannot be changed"
        ));
    }
    Ok(())
}

/// [`dolby_read_only`] for a file not yet open. Other names are not opened.
pub(super) fn refuse_read_only(target: &FilePath, path: &str) -> Result<(), String> {
    if !dolby_named(path) {
        return Ok(());
    }
    let mut file = target
        .open(OpenOptions::new().read(true))
        .map_err(|error| error.to_string())?;
    dolby_read_only(path, &mut file)
}

fn read_cover(
    files: &ExtensionFiles,
    path: Option<&str>,
    required: bool,
    check: &dyn Fn() -> Result<(), String>,
) -> Result<Option<Vec<u8>>, String> {
    let Some(path) = path.filter(|path| !path.trim().is_empty()) else {
        return Ok(None);
    };
    let path = files.resolve_legacy(path)?;
    // Go ignores a missing/unreadable cover while applying tags.
    let mut file = match path.open(OpenOptions::new().read(true)) {
        Ok(file) => file,
        Err(error) if required => return Err(format!("read cover art: {error}")),
        Err(_) => return Ok(None),
    };
    if file.metadata().map_err(|e| e.to_string())?.len() > 64 * 1024 * 1024 {
        return Err("cover exceeds 64 MiB".into());
    }
    let mut data = Vec::new();
    let mut buffer = [0; 65536];
    loop {
        check()?;
        let count = file.read(&mut buffer).map_err(|e| e.to_string())?;
        if count == 0 {
            break;
        }
        if data.len() + count > 64 * 1024 * 1024 {
            return Err("cover exceeds 64 MiB".into());
        }
        data.extend_from_slice(&buffer[..count]);
    }
    if required && data.is_empty() {
        return Err("cover art is empty".into());
    }
    Ok(Some(data))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::RuntimeLimits;
    use mornye_core::tags::read_file_metadata;
    use std::io::Cursor;

    const NAMES: [&str; 4] = ["song.ac4", "song.AC3", "song.ec3", "song.eac3"];
    const TITLE: &str = r#"{"title":"Edited"}"#;
    const GAIN: &str = r#"{"replaygain_track_gain":"-1.00 dB"}"#;

    fn atom(kind: &[u8; 4], payload: &[u8]) -> Vec<u8> {
        let length = (payload.len() + 8) as u32;
        [&length.to_be_bytes()[..], kind, payload].concat()
    }

    fn movie() -> Vec<u8> {
        let stsd = atom(
            b"stsd",
            &[&b"\0\0\0\0\0\0\0\x01"[..], &atom(b"mp4a", &[0; 28])].concat(),
        );
        let head = atom(b"ftyp", b"M4A \0\0\0\0");
        let movie = |offset: u32| {
            let offsets = [&[0; 4], &1_u32.to_be_bytes()[..], &offset.to_be_bytes()].concat();
            let table = [&stsd[..], &atom(b"stco", &offsets)].concat();
            let media = [
                atom(b"hdlr", b"\0\0\0\0\0\0\0\0soun"),
                atom(b"minf", &atom(b"stbl", &table)),
            ]
            .concat();
            atom(b"moov", &atom(b"trak", &atom(b"mdia", &media)))
        };
        // The samples follow the movie and the eight bytes of their box.
        let offset = (head.len() + movie(0).len() + 8) as u32;
        [head, movie(offset), atom(b"mdat", &[0; 16])].concat()
    }

    fn flac() -> Vec<u8> {
        let mut data = b"fLaC\x80\0\0\x22".to_vec();
        let mut info = [0; 34];
        let packed = (44_100_u64 << 44) | (15_u64 << 36) | 8192;
        info[10..18].copy_from_slice(&packed.to_be_bytes());
        data.extend(info);
        // Two frames of 4096 samples: header, a constant subframe, checksum.
        for number in [0, 1] {
            let mut frame = vec![0xff, 0xf8, 0xc9, 0x08, number];
            frame.push(crc(&frame, 0x07, 8) as u8);
            frame.extend([0, 0x12, 0x34]);
            frame.extend((crc(&frame, 0x8005, 16) as u16).to_be_bytes());
            data.extend(frame);
        }
        data
    }

    fn crc(data: &[u8], polynomial: u32, width: u32) -> u32 {
        data.iter().fold(0, |value, byte| {
            (0..8).fold(value ^ (u32::from(*byte) << (width - 8)), |value, _| {
                let carry = value & (1 << (width - 1)) != 0;
                (value << 1) ^ if carry { polynomial } else { 0 }
            })
        })
    }

    fn frames(header: &[u8], length: usize) -> Vec<u8> {
        let mut frame = vec![0; length];
        frame[..header.len()].copy_from_slice(header);
        frame.repeat(4)
    }

    const AUDIO: &[u8] = b"audio-payload-that-must-survive-an-edit";

    fn ogg_page(flags: u8, sequence: u32, packets: &[&[u8]]) -> Vec<u8> {
        let mut page = b"OggS\0".to_vec();
        page.push(flags);
        page.extend(u64::from(sequence / 2 * 48_000).to_le_bytes());
        page.extend(1_u32.to_le_bytes());
        page.extend(sequence.to_le_bytes());
        page.extend([0; 4]);
        page.push(packets.len() as u8);
        page.extend(packets.iter().map(|packet| packet.len() as u8));
        page.extend(packets.concat());
        let checksum = ogg_crc(&page);
        page[22..26].copy_from_slice(&checksum.to_le_bytes());
        page
    }

    fn ogg_crc(page: &[u8]) -> u32 {
        page.iter().fold(0_u32, |value, byte| {
            (0..8).fold(value ^ (u32::from(*byte) << 24), |value, _| {
                let carry = value & 0x8000_0000 != 0;
                (value << 1) ^ if carry { 0x04c1_1db7 } else { 0 }
            })
        })
    }

    fn comments(prefix: &[u8], framing: &[u8]) -> Vec<u8> {
        [prefix, &6_u32.to_le_bytes(), b"vendor", &[0; 4], framing].concat()
    }

    fn opus() -> Vec<u8> {
        let head = b"OpusHead\x01\x02\x38\x01\x80\xbb\0\0\0\0\0";
        [
            ogg_page(2, 0, &[head]),
            ogg_page(0, 1, &[&comments(b"OpusTags", b"")]),
            ogg_page(4, 2, &[AUDIO]),
        ]
        .concat()
    }

    fn vorbis() -> Vec<u8> {
        let mut head = b"\x01vorbis\0\0\0\0\x01".to_vec();
        head.extend(44_100_u32.to_le_bytes());
        head.extend([0; 12]);
        head.extend([0xb8, 1]);
        [
            ogg_page(2, 0, &[&head]),
            ogg_page(0, 1, &[&comments(b"\x03vorbis", &[1]), b"\x05vorbis-setup"]),
            ogg_page(4, 2, &[AUDIO]),
        ]
        .concat()
    }

    fn chunk(id: &[u8; 4], data: &[u8], size: [u8; 4]) -> Vec<u8> {
        let padding: &[u8] = if data.len() % 2 == 1 { &[0] } else { &[] };
        [&id[..], &size, data, padding].concat()
    }

    fn wav() -> Vec<u8> {
        let little = |id, data: &[u8]| chunk(id, data, (data.len() as u32).to_le_bytes());
        let format = [1, 0, 1, 0, 0x44, 0xac, 0, 0, 0x88, 0x58, 1, 0, 2, 0, 16, 0];
        let body = [
            b"WAVE".to_vec(),
            little(b"fmt ", &format),
            // One byte of silence makes whole 16-bit frames.
            little(b"data", &[AUDIO, &[0]].concat()),
        ]
        .concat();
        little(b"RIFF", &body)
    }

    fn aiff() -> Vec<u8> {
        let big = |id, data: &[u8]| chunk(id, data, (data.len() as u32).to_be_bytes());
        let format = [
            0, 1, 0, 0, 0, 20, 0, 16, 0x40, 0x0e, 0xac, 0x44, 0, 0, 0, 0, 0, 0,
        ];
        let body = [
            b"AIFF".to_vec(),
            big(b"COMM", &format),
            big(b"SSND", &[&[0; 8], AUDIO, &[0]].concat()),
        ]
        .concat();
        big(b"FORM", &body)
    }

    fn monkeys_audio() -> Vec<u8> {
        let mut data = b"MAC \x96\x0f\0\0".to_vec();
        for size in [52, 24, 4, 0, AUDIO.len() as u32, 0, 0] {
            data.extend(size.to_le_bytes());
        }
        data.extend([0; 16]);
        data.extend([0xd0, 7, 0, 0, 0, 0x20, 1, 0, 100, 0, 0, 0, 1, 0, 0, 0]);
        data.extend([16, 0, 2, 0, 0x44, 0xac, 0, 0]);
        data.extend([0; 4]);
        data.extend(AUDIO);
        data
    }

    fn wavpack() -> Vec<u8> {
        let mut data = b"wvpk".to_vec();
        data.extend((24 + AUDIO.len() as u32).to_le_bytes());
        data.extend([0x10, 4]);
        data.extend([0; 2]);
        // The total, the index, this block's samples, both ends of the
        // channel group, and its checksum.
        for value in [4096_u32, 0, 4096, 0x1800, 0] {
            data.extend(value.to_le_bytes());
        }
        data.extend(AUDIO);
        data
    }

    fn musepack() -> Vec<u8> {
        let mut data = b"MPCKSH\x0c".to_vec();
        data.extend([0; 9]);
        data.extend(b"AP");
        data.push(3 + AUDIO.len() as u8);
        data.extend(AUDIO);
        data.extend(b"SE\x03");
        data
    }

    /// Saves into a file in a download folder.
    struct Library {
        _root: tempfile::TempDir,
        path: std::path::PathBuf,
        backend: Backend,
    }

    impl Library {
        fn new() -> Self {
            let root = tempfile::tempdir().unwrap();
            let path = std::fs::canonicalize(root.path()).unwrap().join("library");
            std::fs::create_dir_all(&path).unwrap();
            let backend = Backend::new(
                &root.path().join("sources"),
                &root.path().join("data"),
                "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=",
                "1",
                RuntimeLimits::default(),
            )
            .unwrap();
            backend
                .environment()
                .set_allowed_download_directories(std::slice::from_ref(&path))
                .unwrap();
            Self {
                _root: root,
                path,
                backend,
            }
        }

        fn file(&self, name: &str, data: &[u8]) -> String {
            let path = self.path.join(name);
            std::fs::write(&path, data).unwrap();
            path.to_str().unwrap().into()
        }

        fn edit(&self, path: &str, fields: &str) -> Result<Value, String> {
            self.backend.edit_file_metadata(path, fields, &|| Ok(()))
        }

        fn reenrich(&self, path: &str) -> Result<String, String> {
            let request = json!({"file_path": path, "search_online": false,
                "track_name": "Edited", "artist_name": "Artist"});
            self.backend.reenrich_file(&request.to_string(), &|| Ok(()))
        }
    }

    fn refused<T: std::fmt::Debug>(result: Result<T, String>, label: &str) {
        let error = result.expect_err(label);
        assert!(error.contains("read-only: "), "{label}: {error}");
    }

    #[test]
    fn other_containers_under_dolby_names_are_read_only() {
        let library = Library::new();
        for (data, codec) in [
            (flac(), "flac"),
            (opus(), "opus"),
            // The reader calls any Ogg stream Opus, whatever its name.
            (vorbis(), "opus"),
            (wav(), "pcm"),
            (aiff(), "pcm"),
            (monkeys_audio(), "ape"),
            (wavpack(), "wv"),
            (musepack(), "mpc"),
            (frames(&[0xff, 0xfb, 0x90, 0x00], 417), "mp3"),
            (
                frames(&[0xff, 0xf1, 0x50, 0x80, 0x2e, 0x7f, 0xfc], 371),
                "aac",
            ),
            (frames(&[0x0b, 0x77, 0, 0, 0x1c, 8 << 3], 768), "ac3"),
            (frames(&[0x0b, 0x77, 0, 0, 0x1c, 16 << 3], 768), "eac3"),
        ] {
            for name in NAMES {
                let label = format!("{codec} as {name}");
                let read = read_file_metadata(&mut Cursor::new(&data), name, "", &|| Ok(()))
                    .expect(&label);
                assert_eq!(read["audio_codec"], codec, "{label}");
                let path = library.file(name, &data);
                refused(library.edit(&path, TITLE), &label);
                refused(library.edit(&path, GAIN), &label);
                refused(library.reenrich(&path), &label);
                assert_eq!(std::fs::read(&path).unwrap(), data, "{label}");
            }
        }
        // The writers behind the save refuse on their own.
        let data = flac();
        let path = library.file("song.ac4", &data);
        let fields = BTreeMap::from([("isrc".into(), "X".into())]);
        refused(
            library
                .backend
                .edit_audio_tags(&path, "flac", &fields, &|| Ok(())),
            "tags",
        );
        refused(
            library
                .backend
                .edit_m4a_freeform(&path, &fields, false, &|| Ok(())),
            "freeform",
        );
        let response = library
            .backend
            .rewrite_split_artist_tags(&path, "A; B", "A", &|| Ok(()))
            .unwrap();
        assert!(response.contains("read-only: "), "{response}");
        assert_eq!(std::fs::read(&path).unwrap(), data);
    }

    #[test]
    fn an_mp4_under_a_dolby_name_is_still_written() {
        let library = Library::new();
        for name in NAMES {
            let path = library.file(name, &movie());
            assert_eq!(library.edit(&path, TITLE).unwrap()["method"], "native_m4a");
            let mut written = Cursor::new(std::fs::read(&path).unwrap());
            let read = read_file_metadata(&mut written, name, "", &|| Ok(())).unwrap();
            assert_eq!(read["title"], "Edited", "{name}");
            let gain = library.edit(&path, GAIN).unwrap();
            assert_eq!(gain["method"], "native_m4a_replaygain", "{name}");
            let plan = library.reenrich(&path).unwrap();
            assert!(plan.contains(r#""method":"ffmpeg""#), "{plan}");
        }
    }

    /// The app's FFmpeg writers decide on this file: the backend only
    /// returns a plan and leaves the bytes alone.
    #[test]
    fn opus_in_an_mp4_under_a_dolby_name_is_planned_but_not_written() {
        let library = Library::new();
        let mut data = movie();
        let codec = data.windows(4).position(|name| name == b"mp4a").unwrap();
        data[codec..codec + 4].copy_from_slice(b"Opus");
        for name in NAMES {
            let read = read_file_metadata(&mut Cursor::new(&data), name, "", &|| Ok(())).unwrap();
            assert_eq!(read["format"], "opus", "{name}");
            let path = library.file(name, &data);
            let plan = library.reenrich(&path).unwrap();
            assert!(plan.contains(r#""method":"ffmpeg""#), "{plan}");
            assert_eq!(std::fs::read(&path).unwrap(), data, "{name}");
        }
    }

    #[test]
    fn a_dolby_file_replaced_while_the_save_waits_is_refused() {
        let library = Library::new();
        for fields in [TITLE, GAIN] {
            let path = library.file("song.ac4", &movie());
            let files = library.backend.environment().native_files().unwrap();
            let target = files.resolve_legacy(&path).unwrap();
            let lock = files.lock(&target, &|| Ok(())).unwrap();
            let (checked, checks) = std::sync::mpsc::channel();
            std::thread::scope(|scope| {
                let save = scope.spawn(|| {
                    library.backend.edit_file_metadata(&path, fields, &move || {
                        let _ = checked.send(());
                        Ok(())
                    })
                });
                // A save that waits for the lock keeps checking for cancellation.
                for _ in 0..20 {
                    checks.recv().unwrap();
                }
                std::fs::write(&path, flac()).unwrap();
                drop(lock);
                refused(save.join().unwrap(), fields);
            });
            assert_eq!(std::fs::read(&path).unwrap(), flac());
        }
    }
}
