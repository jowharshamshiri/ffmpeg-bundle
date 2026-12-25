//! What a build compiles against: its C flags, and its C library.

use crate::identity::sha256_hex;
use std::fmt;
use std::path::{Path, PathBuf};

/// A release of a platform, compared by number: 2.35 is newer than 2.4.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub struct Version {
    pub major: u32,
    pub minor: u32,
}

impl Version {
    /// `major`, `major.minor`, or `major.minor.patch`, whose patch is not
    /// kept: neither platform moves what it offers in one.
    pub fn parse(text: &str) -> Result<Self, String> {
        let wrong = || format!("'{text}' is not a version (major.minor)");
        let parts = text
            .trim()
            .split('.')
            .map(|part| part.parse::<u32>().map_err(|_| wrong()))
            .collect::<Result<Vec<_>, _>>()?;
        match parts[..] {
            [major] => Ok(Self { major, minor: 0 }),
            [major, minor] | [major, minor, _] => Ok(Self { major, minor }),
            _ => Err(wrong()),
        }
    }
}

impl fmt::Display for Version {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{}.{}", self.major, self.minor)
    }
}

/// A target's C flags, with the sysroot apart from the rest: the sysroot is
/// known by what is in it, and where it is says nothing about the library.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct CFlags {
    pub sysroot: Option<PathBuf>,
    /// The other flags, one space between each.
    pub rest: String,
}

impl CFlags {
    /// The last sysroot named is the one, as a compiler takes it.
    pub fn parse(flags: &str) -> Result<Self, String> {
        let (mut sysroot, mut rest) = (None, Vec::new());
        let mut words = flags.split_whitespace();
        while let Some(word) = words.next() {
            let named = if word == "--sysroot" {
                Some(words.next().unwrap_or(""))
            } else {
                word.strip_prefix("--sysroot=")
            };
            match named {
                Some(path) => sysroot = Some(path),
                None => rest.push(word),
            }
        }
        let sysroot = sysroot
            .map(|named| {
                let path = PathBuf::from(named);
                if path.is_absolute() && path.join("usr/include/features.h").is_file() {
                    Ok(path)
                } else {
                    Err(format!(
                        "the C flags name the sysroot '{named}', which is not the absolute path of \
                         a directory with a C library's headers (usr/include/features.h)"
                    ))
                }
            })
            .transpose()?;
        Ok(Self { sysroot, rest: rest.join(" ") })
    }

    /// The digest of the sysroot's headers, or nothing where none is named.
    pub fn sysroot_digest(&self) -> Result<String, String> {
        self.sysroot.as_deref().map_or(Ok(String::new()), headers_digest)
    }
}

/// Every file under `sysroot`'s `usr/include`, by path and content, as one
/// digest. What a static library is compiled against decides what it refers
/// to, and nothing else of a sysroot does, so the same headers in another
/// place are the same sysroot.
fn headers_digest(sysroot: &Path) -> Result<String, String> {
    let root = sysroot.join("usr/include");
    let failed = |path: &Path, e: std::io::Error| format!("cannot read {}: {e}", path.display());
    let (mut lines, mut pending) = (Vec::new(), vec![root.clone()]);
    while let Some(dir) = pending.pop() {
        for entry in std::fs::read_dir(&dir).map_err(|e| failed(&dir, e))? {
            let path = entry.map_err(|e| failed(&dir, e))?.path();
            let kind = std::fs::symlink_metadata(&path).map_err(|e| failed(&path, e))?.file_type();
            if kind.is_dir() {
                pending.push(path);
                continue;
            }
            let name = path.strip_prefix(&root).expect("it was found under the root").to_string_lossy();
            lines.push(if kind.is_symlink() {
                let to = std::fs::read_link(&path).map_err(|e| failed(&path, e))?;
                format!("link {name} {}\n", to.to_string_lossy())
            } else {
                let bytes = std::fs::read(&path).map_err(|e| failed(&path, e))?;
                format!("file {name} {}\n", sha256_hex(&bytes))
            });
        }
    }
    lines.sort();
    Ok(sha256_hex(lines.concat().as_bytes()))
}

/// The glibc whose headers are under `root`: a sysroot, or `/`.
pub fn glibc_of(root: &Path) -> Result<Version, String> {
    let path = root.join("usr/include/features.h");
    let text = std::fs::read(&path).map_err(|e| format!("cannot read {}: {e}", path.display()))?;
    let text = String::from_utf8_lossy(&text);
    let number = |name: &str| {
        text.lines().find_map(|line| {
            let mut words = line.trim_start().strip_prefix('#')?.split_whitespace();
            (words.next()? == "define" && words.next()? == name).then(|| words.next()?.parse::<u32>().ok())?
        })
    };
    match (number("__GLIBC__"), number("__GLIBC_MINOR__")) {
        (Some(major), Some(minor)) => Ok(Version { major, minor }),
        _ => Err(format!("{} is not a glibc's: it defines no __GLIBC__ and __GLIBC_MINOR__", path.display())),
    }
}
