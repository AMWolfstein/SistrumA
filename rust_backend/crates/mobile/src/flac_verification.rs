//! UniFFI entry point for duplicate cleanup's complete FLAC verification.

use crate::cancellation::RequestLease;
use crate::tags::{check_lease, open_audio_file};
use mornye_core::media::flac_verification;
use std::sync::Arc;

#[derive(Debug, thiserror::Error)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Error))]
#[cfg_attr(feature = "uniffi", uniffi(flat_error))]
pub enum FlacVerificationError {
    #[error("{message}")]
    Failed { message: String },
}

impl From<String> for FlacVerificationError {
    fn from(message: String) -> Self {
        Self::Failed { message }
    }
}

/// Verifies a whole FLAC file for duplicate cleanup: every declared sample
/// must decode and a stored STREAMINFO checksum must match. Returns
/// `{"flac_audio_valid": bool}`. CPU-bound: call it off the main thread.
#[cfg_attr(feature = "uniffi", uniffi::export)]
pub fn verify_flac_audio(
    path: String,
    lease: Option<Arc<RequestLease>>,
) -> Result<String, FlacVerificationError> {
    let check = || check_lease(lease.as_deref());
    check()?;
    let valid = flac_verification::verify_flac_audio(open_audio_file(&path)?, &check)
        .map_err(|error| error.to_string())?;
    Ok(serde_json::json!({"flac_audio_valid": valid}).to_string())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn duplicate_verification_never_accepts_a_partial_flac_header() {
        let path = std::env::temp_dir().join(format!("duplicate-{}.flac", std::process::id()));
        std::fs::write(&path, b"fLaC").expect("write");
        let result = verify_flac_audio(path.to_string_lossy().into_owned(), None);
        let _ = std::fs::remove_file(path);
        assert!(result.is_err());
    }
}
