//! A released archive, brought to this machine once and unpacked.

use crate::identity::sha256_hex;
use crate::pins::Pin;
use std::path::{Path, PathBuf};
use std::process::Command;

/// Brings the file at an address to a path.
pub trait Fetch {
    fn fetch(&self, url: &str, to: &Path) -> Result<(), String>;
}

/// `curl`, which macOS and Windows ship and the source recipes need as well.
pub struct Curl;

impl Fetch for Curl {
    fn fetch(&self, url: &str, to: &Path) -> Result<(), String> {
        // Cargo does not tell a build script about `--offline`; the variable
        // that sets the same thing is the one sign there is.
        if std::env::var("CARGO_NET_OFFLINE").is_ok_and(|v| v == "true") {
            return Err("CARGO_NET_OFFLINE is true, so nothing is downloaded".to_string());
        }
        let run = Command::new("curl")
            .args(["--fail", "--location", "--silent", "--show-error", "--proto", "=https"])
            .args(["--retry", "3", "--retry-connrefused", "--connect-timeout", "30", "--output"])
            .arg(to)
            .arg(url)
            .output()
            .map_err(|e| format!("cannot run curl: {e}"))?;
        if run.status.success() {
            return Ok(());
        }
        Err(format!("curl failed ({}): {}", run.status, String::from_utf8_lossy(&run.stderr).trim()))
    }
}

/// Where this machine keeps the archives, for every worktree on it:
/// `STATIC_BUNDLES_CACHE_DIR`, or `static-bundles` in the user's own cache
/// folder. `env` reads a variable.
pub fn cache_root(env: impl Fn(&str) -> Option<String>) -> Result<PathBuf, String> {
    let set = |name: &str| env(name).filter(|value| !value.trim().is_empty()).map(PathBuf::from);
    let absolute = |name: &str, path: PathBuf| {
        if path.is_absolute() {
            Ok(path)
        } else {
            Err(format!("{name} is not an absolute path: {}", path.display()))
        }
    };
    if let Some(named) = set("STATIC_BUNDLES_CACHE_DIR") {
        return absolute("STATIC_BUNDLES_CACHE_DIR", named);
    }
    let (name, below) = if cfg!(windows) {
        ("LOCALAPPDATA", "static-bundles")
    } else if cfg!(target_os = "macos") {
        ("HOME", "Library/Caches/static-bundles")
    } else if set("XDG_CACHE_HOME").is_some() {
        ("XDG_CACHE_HOME", "static-bundles")
    } else {
        ("HOME", ".cache/static-bundles")
    };
    let base = set(name).ok_or_else(|| {
        format!("neither STATIC_BUNDLES_CACHE_DIR nor {name} is set, so there is nowhere to keep the released archives")
    })?;
    Ok(absolute(name, base)?.join(below))
}

/// The unpacked archive `pin` names, under `cache`: the one already there, or
/// downloaded, checked against its pinned SHA-256 and unpacked.
///
/// `source_variable` is the variable that asks for a build from source
/// instead, which an archive that cannot be had names: the way on is the
/// reader's to choose, and never taken for them.
///
/// The directory is named for the archive's own digest and appears by rename,
/// so it is always the whole of the archive the pin names. Two builds that
/// arrive together both download, and the first to finish is the one kept.
pub fn obtain(pin: &Pin, cache: &Path, fetch: &dyn Fetch, source_variable: &str) -> Result<PathBuf, String> {
    let file = pin.file();
    let dir = cache.join(format!("{}-{}", file.trim_end_matches(".tar.gz"), &pin.sha256[..16]));
    if dir.is_dir() {
        return Ok(dir);
    }
    let failed = |what: &str, path: &Path, e: std::io::Error| format!("cannot {what} {}: {e}", path.display());
    std::fs::create_dir_all(cache).map_err(|e| failed("create", cache, e))?;

    let kept = cache.join(file);
    let archive = if kept.is_file() {
        // Put there by hand, on a machine that cannot reach the release.
        kept.clone()
    } else {
        let partial = cache.join(format!("{file}.{}.partial", std::process::id()));
        fetch.fetch(&pin.url, &partial).map_err(|why| {
            let _ = std::fs::remove_file(&partial);
            format!(
                "cannot download {}: {why}\n\
                 On a machine that cannot reach it, put that file at {} (SHA-256 {}). To build the \
                 library from source instead, set {source_variable}=1.",
                pin.url,
                kept.display(),
                pin.sha256
            )
        })?;
        partial
    };

    let bytes = std::fs::read(&archive).map_err(|e| failed("read", &archive, e))?;
    let (digest, size) = (sha256_hex(&bytes), bytes.len() as u64);
    if digest != pin.sha256 || size != pin.size {
        // A download that is not the archive is of no use. A file somebody put
        // there is theirs, and is left for them to look at.
        if archive != kept {
            std::fs::remove_file(&archive).map_err(|e| failed("remove", &archive, e))?;
        }
        return Err(format!(
            "{} is not the archive this version pins: {} has the SHA-256 {digest} and {size} bytes, \
             and {} with {} bytes was expected. To build the library from source instead, set \
             {source_variable}=1.",
            file,
            if archive == kept { kept.display().to_string() } else { pin.url.clone() },
            pin.sha256,
            pin.size
        ));
    }

    let unpacking = cache.join(format!("{file}.{}.unpacking", std::process::id()));
    if unpacking.exists() {
        std::fs::remove_dir_all(&unpacking).map_err(|e| failed("remove", &unpacking, e))?;
    }
    tar::Archive::new(flate2::read::GzDecoder::new(&bytes[..]))
        .unpack(&unpacking)
        .map_err(|e| failed("unpack into", &unpacking, e))?;
    if let Err(e) = std::fs::rename(&unpacking, &dir) {
        // Another build got there first with the same archive.
        std::fs::remove_dir_all(&unpacking).map_err(|e| failed("remove", &unpacking, e))?;
        if !dir.is_dir() {
            return Err(failed("publish", &dir, e));
        }
    }
    if archive != kept {
        std::fs::remove_file(&archive).map_err(|e| failed("remove", &archive, e))?;
    }
    Ok(dir)
}
