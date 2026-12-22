//! The home endpoint's secret key, kept in a file readable only by its owner, so the endpoint
//! id, and the ticket in every pairing document, stay the same across restarts.

use anyhow::{Context, Result, bail};
use iroh::SecretKey;
use std::{
    fs,
    io::Write,
    os::unix::fs::{OpenOptionsExt, PermissionsExt},
    path::Path,
};

/// Loads the key, or creates one in a new 0600 file. A file others can read is refused.
pub fn load_or_create(path: &Path) -> Result<SecretKey> {
    match fs::metadata(path) {
        Ok(meta) => {
            if meta.permissions().mode() & 0o077 != 0 {
                bail!("the key file can be read by others; make it 0600");
            }
            let text = fs::read_to_string(path).context("can't read the key file")?;
            let bytes = decode_hex(text.trim()).context("the key file doesn't hold a key")?;
            Ok(SecretKey::from_bytes(&bytes))
        }
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => {
            let key = SecretKey::generate();
            let mut file = fs::OpenOptions::new()
                .write(true)
                .create_new(true)
                .mode(0o600)
                .open(path)
                .context("can't create the key file")?;
            let hex: String = key.to_bytes().iter().map(|b| format!("{b:02x}")).collect();
            writeln!(file, "{hex}")?;
            Ok(key)
        }
        Err(e) => Err(e).context("can't read the key file"),
    }
}

fn decode_hex(s: &str) -> Result<[u8; 32]> {
    if s.len() != 64 {
        bail!("wrong length")
    }
    let mut out = [0u8; 32];
    for (i, b) in out.iter_mut().enumerate() {
        *b = u8::from_str_radix(&s[i * 2..i * 2 + 2], 16)?;
    }
    Ok(out)
}
