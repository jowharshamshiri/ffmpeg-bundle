//! Making the archive a release carries.

use crate::identity::sha256_hex;
use flate2::{Compression, GzBuilder};
use std::path::{Path, PathBuf};

/// The start of a path under somebody's home folder, as each platform and
/// MSYS2 write one.
const HOME_PATHS: [&[u8]; 6] =
    [b"/Users/", b"/home/", b"/root/", b":\\Users\\", b":/Users/", b"/c/Users/"];

/// macOS's folder for everybody, which is among the home folders and is nobody's.
const SHARED: &[u8] = b"/Users/Shared/";

/// What every archive holds beside its library.
const REQUIRED: [&str; 4] = ["build.txt", "include", "lib", "licences"];

/// Pack the tree at `dist` into `to`, and answer its SHA-256 and size.
///
/// Refused when the tree lacks something every archive holds, or when a file
/// in it names a path under a home folder: an archive is public, and such a
/// path names whoever built it. Entries are in order with no time or owner,
/// so the same tree is always the same archive.
pub fn pack(dist: &Path, to: &Path) -> Result<(String, u64), String> {
    let failed = |path: &Path, e: std::io::Error| format!("cannot read {}: {e}", path.display());
    for name in REQUIRED {
        if !dist.join(name).exists() {
            return Err(format!("{} has no {name}, which every archive holds", dist.display()));
        }
    }
    let (mut files, mut pending): (Vec<PathBuf>, _) = (Vec::new(), vec![dist.to_path_buf()]);
    while let Some(dir) = pending.pop() {
        for entry in std::fs::read_dir(&dir).map_err(|e| failed(&dir, e))? {
            let path = entry.map_err(|e| failed(&dir, e))?.path();
            let kind = std::fs::symlink_metadata(&path).map_err(|e| failed(&path, e))?.file_type();
            if kind.is_dir() {
                pending.push(path);
            } else if kind.is_file() {
                files.push(path);
            } else {
                return Err(format!("{} is neither a file nor a directory", path.display()));
            }
        }
    }
    let mut named: Vec<(String, PathBuf)> = files
        .into_iter()
        .map(|path| {
            let name = path.strip_prefix(dist).expect("it was found under dist");
            (name.to_string_lossy().replace('\\', "/"), path)
        })
        .collect();
    named.sort();

    let mut builder = tar::Builder::new(GzBuilder::new().mtime(0).write(Vec::new(), Compression::best()));
    for (name, path) in &named {
        let bytes = std::fs::read(path).map_err(|e| failed(path, e))?;
        if let Some(found) = home_path(&bytes) {
            return Err(format!(
                "{name} holds the path '{found}', which is under a home folder: build in a \
                 directory outside one"
            ));
        }
        let mut header = tar::Header::new_gnu();
        header.set_size(bytes.len() as u64);
        header.set_mode(0o644);
        header.set_mtime(0);
        header.set_uid(0);
        header.set_gid(0);
        header.set_entry_type(tar::EntryType::Regular);
        builder.append_data(&mut header, name, &bytes[..]).map_err(|e| format!("cannot pack {name}: {e}"))?;
    }
    let packed = builder
        .into_inner()
        .and_then(|gz| gz.finish())
        .map_err(|e| format!("cannot finish {}: {e}", to.display()))?;
    std::fs::write(to, &packed).map_err(|e| format!("cannot write {}: {e}", to.display()))?;
    Ok((sha256_hex(&packed), packed.len() as u64))
}

/// The first path under a home folder in `bytes`, as far as it can be read.
fn home_path(bytes: &[u8]) -> Option<String> {
    (0..bytes.len())
        .find(|&at| {
            let rest = &bytes[at..];
            HOME_PATHS.iter().any(|home| rest.starts_with(home)) && !rest.starts_with(SHARED)
        })
        .map(|at| bytes[at..].iter().take(120).take_while(|b| b.is_ascii_graphic()).map(|&b| b as char).collect())
}
