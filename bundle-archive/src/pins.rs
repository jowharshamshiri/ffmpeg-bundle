//! The released archives a repository has committed to, and which of them a
//! build may link.

use crate::toolchain::Version;

/// One released archive.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Pin {
    pub target: String,
    pub url: String,
    pub size: u64,
    pub sha256: String,
    /// The library, source and recipe it was built from, as
    /// [`crate::Identity`] writes them.
    pub library: String,
    pub source: String,
    pub recipe: String,
    /// The oldest glibc a program that links it can be built against.
    pub glibc: Option<Version>,
    /// The oldest macOS it is compiled for.
    pub macos: Option<Version>,
}

impl Pin {
    /// The archive's file name: the end of its address.
    pub fn file(&self) -> &str {
        self.url.rsplit('/').next().expect("a split has a last part")
    }
}

/// The build a library is wanted for.
#[derive(Debug, Clone)]
pub struct Build<'a> {
    pub target: &'a str,
    pub library: &'a str,
    pub source: &'a str,
    pub recipe: &'a str,
    /// The C flags, less the sysroot.
    pub flags: &'a str,
    /// The C library it is built against, on Linux: the sysroot's, or the
    /// machine's; or why that could not be told.
    pub glibc: Result<Version, String>,
    /// The oldest macOS it is for, where the build names one.
    pub macos: Option<Version>,
}

/// Where a build's library comes from.
#[derive(Debug, PartialEq, Eq)]
pub enum Choice<'a> {
    Archive(&'a Pin),
    /// Built from source, and why there is no archive for this build.
    Source(String),
}

/// The archives a repository pins.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct Pins(Vec<Pin>);

impl Pins {
    /// A `[target]` line, then its `key = value` lines, for each archive. A
    /// file with none pins none.
    pub fn parse(text: &str) -> Result<Self, String> {
        let mut sections: Vec<(String, Vec<(String, String)>)> = Vec::new();
        for (index, line) in text.lines().enumerate() {
            let (line, at) = (line.trim(), index + 1);
            if line.is_empty() || line.starts_with('#') {
                continue;
            }
            if let Some(target) = line.strip_prefix('[').and_then(|l| l.strip_suffix(']')) {
                if sections.iter().any(|(t, _)| t == target) {
                    return Err(format!("line {at}: [{target}] is there twice"));
                }
                sections.push((target.to_string(), Vec::new()));
                continue;
            }
            let (key, value) = line
                .split_once('=')
                .map(|(k, v)| (k.trim().to_string(), v.trim().to_string()))
                .ok_or_else(|| format!("line {at}: '{line}' is not key = value"))?;
            let (target, fields) = sections
                .last_mut()
                .ok_or_else(|| format!("line {at}: '{key}' comes before any [target]"))?;
            if fields.iter().any(|(k, _)| *k == key) {
                return Err(format!("line {at}: [{target}] has `{key}` twice"));
            }
            fields.push((key, value));
        }
        sections.into_iter().map(|(target, fields)| pin(target, fields)).collect::<Result<_, _>>().map(Self)
    }

    /// The archive `build` links, or why it builds from source.
    ///
    /// A pin made from another version or recipe is no archive of this
    /// build's: linking it would give the build a library it did not ask for.
    pub fn choose(&self, build: &Build) -> Choice<'_> {
        let Some(pin) = self.0.iter().find(|pin| pin.target == build.target) else {
            return Choice::Source(format!("no archive is released for {}", build.target));
        };
        for (what, released, wanted) in [
            ("version", pin.library.as_str(), build.library),
            ("source", &pin.source, build.source),
            ("recipe", &pin.recipe, build.recipe),
        ] {
            if released != wanted {
                return Choice::Source(format!(
                    "the released archive for {} is of another {what} ({released}, and this build \
                     is of {wanted})",
                    build.target
                ));
            }
        }
        if !build.flags.is_empty() {
            return Choice::Source(format!(
                "this build has C flags of its own ({}), and the released archive was not compiled \
                 with them",
                build.flags
            ));
        }
        if let Some(floor) = pin.glibc {
            match &build.glibc {
                Ok(have) if *have >= floor => {}
                Ok(have) => {
                    return Choice::Source(format!(
                        "this build is against glibc {have}, and the released archive needs {floor} \
                         or newer"
                    ))
                }
                Err(why) => return Choice::Source(format!("the glibc this build is against is not known: {why}")),
            }
        }
        if let (Some(floor), Some(wanted)) = (pin.macos, build.macos) {
            if wanted < floor {
                return Choice::Source(format!(
                    "this build is for macOS {wanted}, and the released archive needs {floor} or \
                     newer"
                ));
            }
        }
        Choice::Archive(pin)
    }
}

fn pin(target: String, fields: Vec<(String, String)>) -> Result<Pin, String> {
    const KEYS: [&str; 8] = ["url", "size", "sha256", "library", "source", "recipe", "glibc", "macos"];
    if let Some((key, _)) = fields.iter().find(|(key, _)| !KEYS.contains(&key.as_str())) {
        return Err(format!("[{target}] has the unknown key `{key}`"));
    }
    let optional = |key: &str| fields.iter().find(|(k, _)| k == key).map(|(_, value)| value.clone());
    let required = |key: &str| {
        optional(key).filter(|value| !value.is_empty()).ok_or_else(|| format!("[{target}] has no `{key}`"))
    };
    let version = |key: &str| {
        optional(key).map(|v| Version::parse(&v)).transpose().map_err(|e| format!("[{target}] `{key}`: {e}"))
    };

    let (url, size, sha256) = (required("url")?, required("size")?, required("sha256")?);
    if !url.starts_with("https://") || !url.ends_with(".tar.gz") {
        return Err(format!("[{target}] `url` is not the https:// address of a .tar.gz: {url}"));
    }
    if sha256.len() != 64 || !sha256.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f')) {
        return Err(format!("[{target}] `sha256` is not a lowercase SHA-256: {sha256}"));
    }
    let pin = Pin {
        size: size.parse().map_err(|_| format!("[{target}] `size` is not a number of bytes: {size}"))?,
        library: required("library")?,
        source: required("source")?,
        recipe: required("recipe")?,
        glibc: version("glibc")?,
        macos: version("macos")?,
        url,
        sha256,
        target,
    };
    // What an archive needs of the system is part of the promise a pin makes,
    // so one that leaves it out is refused, not taken as needing nothing.
    if pin.target.contains("-linux-gnu") && pin.glibc.is_none() {
        return Err(format!("[{}] has no `glibc`, the oldest its archive links with", pin.target));
    }
    if pin.target.contains("-apple-darwin") && pin.macos.is_none() {
        return Err(format!("[{}] has no `macos`, the oldest its archive is for", pin.target));
    }
    Ok(pin)
}
