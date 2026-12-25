//! What a built library is known by.

use sha2::{Digest, Sha256};
use std::path::{Path, PathBuf};

/// The lowercase hexadecimal SHA-256 of `bytes`.
pub fn sha256_hex(bytes: &[u8]) -> String {
    Sha256::digest(bytes).iter().map(|b| format!("{b:02x}")).collect()
}

/// Everything a built library depends on, none of it a path of the machine
/// that builds it: the same on every machine and with every Rust release.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Identity {
    /// The library and its version: `ffmpeg n7.1`.
    pub library: String,
    /// The exact source: a digest, or a revision.
    pub source: String,
    /// The recipe that builds it: a digest of its files, or its repository and
    /// the revision that first builds this library.
    pub recipe: String,
    /// The Rust target.
    pub target: String,
    /// The oldest macOS it is compiled for; empty on another platform.
    pub macos: String,
    /// The C flags it is compiled with, less the sysroot.
    pub flags: String,
    /// The digest of the sysroot's headers; empty when it is compiled against
    /// the headers of the machine that builds it.
    pub sysroot: String,
}

impl Identity {
    /// The identity as text: one line for each input, in a fixed order. This
    /// is what is hashed, and what an archive's `build.txt` begins with.
    pub fn text(&self) -> String {
        let mut text = String::from("format = 1\n");
        for (key, value) in [
            ("library", &self.library),
            ("source", &self.source),
            ("recipe", &self.recipe),
            ("target", &self.target),
            ("macos", &self.macos),
            ("flags", &self.flags),
            ("sysroot", &self.sysroot),
        ] {
            assert!(
                !value.contains(['\n', '\r']),
                "the identity's `{key}` is more than one line: {value:?}"
            );
            text.push_str(format!("{key} = {value}").trim_end());
            text.push('\n');
        }
        text
    }

    /// The identity `text` begins with, as [`Identity::text`] wrote it.
    pub fn parse(text: &str) -> Result<Self, String> {
        let mut lines = text.lines();
        let mut next = |key: &str| {
            lines
                .next()
                .and_then(|line| line.strip_prefix(key)?.strip_prefix(" ="))
                .map(|value| value.trim().to_string())
                .ok_or_else(|| format!("`{key}` is not where an identity has it"))
        };
        let format = next("format")?;
        if format != "1" {
            return Err(format!("the identity is of format {format}, and this reads format 1"));
        }
        Ok(Self {
            library: next("library")?,
            source: next("source")?,
            recipe: next("recipe")?,
            target: next("target")?,
            macos: next("macos")?,
            flags: next("flags")?,
            sysroot: next("sysroot")?,
        })
    }

    /// The digest of [`Identity::text`].
    pub fn digest(&self) -> String {
        sha256_hex(self.text().as_bytes())
    }

    /// The first 16 digits of the digest, as directories and archives are
    /// named.
    pub fn short(&self) -> String {
        self.digest()[..16].to_string()
    }
}

/// One digest of `files`, each under `root`, by name and content.
///
/// Line endings are not content: git checks a text file out with CRLF on a
/// Windows machine set up that way, and the recipe is the same recipe.
pub fn digest_files(root: &Path, files: &[&str]) -> Result<String, String> {
    let mut names: Vec<&str> = files.to_vec();
    names.sort_unstable();
    let mut listing = String::new();
    for name in names {
        let path: PathBuf = root.join(name);
        let bytes = std::fs::read(&path).map_err(|e| format!("cannot read {}: {e}", path.display()))?;
        listing.push_str(&format!("{} {name}\n", sha256_hex(&unix_lines(&bytes))));
    }
    Ok(sha256_hex(listing.as_bytes()))
}

fn unix_lines(bytes: &[u8]) -> Vec<u8> {
    let mut out = Vec::with_capacity(bytes.len());
    let mut rest = bytes.iter().copied().peekable();
    while let Some(byte) = rest.next() {
        if byte == b'\r' && rest.peek() == Some(&b'\n') {
            continue;
        }
        out.push(byte);
    }
    out
}
