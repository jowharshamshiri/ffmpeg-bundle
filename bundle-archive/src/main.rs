//! `bundle-archive DIST OUT URL [KEY=VALUE...]`: pack the tree a build from
//! source left at DIST into OUT, for the release whose files are under URL.
//!
//! Each KEY=VALUE is recorded in the archive's `build.txt` after what it was
//! built from. `macos=12.0`, the oldest macOS it is for, is needed on that
//! platform. Beside the archive is a file of the same name ending in
//! `.pin`: the entry `archives.txt` pins it with.

use bundle_archive::{pack, Identity, Version};
use std::path::Path;

fn main() {
    let arguments: Vec<String> = std::env::args().skip(1).collect();
    if let Err(e) = run(&arguments) {
        eprintln!("bundle-archive: {e}");
        std::process::exit(1);
    }
}

fn run(arguments: &[String]) -> Result<(), String> {
    let [dist, out, url, facts @ ..] = arguments else {
        return Err("usage: bundle-archive DIST OUT URL [KEY=VALUE...]".to_string());
    };
    let facts = facts
        .iter()
        .map(|fact| fact.split_once('=').ok_or_else(|| format!("'{fact}' is not KEY=VALUE")))
        .collect::<Result<Vec<_>, _>>()?;
    let described = Path::new(dist).join("build.txt");
    let text = std::fs::read_to_string(&described)
        .map_err(|e| format!("cannot read {}: {e}", described.display()))?;
    let identity = Identity::parse(&text).map_err(|e| format!("{}: {e}", described.display()))?;
    let written = |key: &str| {
        text.lines().find_map(|line| line.split_once(" = ").filter(|(k, _)| *k == key).map(|(_, v)| v.to_string()))
    };

    // What the archive needs of the system it is linked on.
    let needs = if identity.target.contains("-linux-gnu") {
        if identity.sysroot.is_empty() {
            return Err(format!(
                "{dist} was compiled against the headers of the machine that built it: a released \
                 archive is compiled against a sysroot, whose glibc is the oldest it links with"
            ));
        }
        let glibc = written("glibc").ok_or("build.txt does not say which glibc it was compiled against")?;
        Some(("glibc", glibc))
    } else if identity.target.contains("-apple-darwin") {
        let (_, macos) = facts.iter().find(|(key, _)| *key == "macos").ok_or("macos=VERSION is not given")?;
        Version::parse(macos)?;
        Some(("macos", macos.to_string()))
    } else {
        None
    };
    if !identity.flags.is_empty() {
        return Err(format!("{dist} was compiled with C flags of its own: {}", identity.flags));
    }

    let mut described_now = identity.text();
    match &needs {
        Some(("glibc", value)) => described_now.push_str(&format!("glibc = {value}\n")),
        // The identity's own `macos` is what the build asked for; this is what
        // the objects say.
        Some((_, value)) => described_now.push_str(&format!("oldest macos = {value}\n")),
        None => {}
    }
    for (key, value) in facts.iter().filter(|(key, _)| *key != "macos") {
        if value.contains(['\n', '\r']) {
            return Err(format!("{key} is more than one line"));
        }
        described_now.push_str(&format!("built {key} = {value}\n"));
    }
    std::fs::write(&described, described_now).map_err(|e| format!("cannot write {}: {e}", described.display()))?;

    let name = match identity.library.split_once(' ') {
        Some((library, version)) => format!("{library}-{version}"),
        None => format!("{}-{}", identity.library, identity.recipe),
    };
    let file = format!("{name}-{}-{}.tar.gz", identity.target, identity.short());
    let archive = Path::new(out).join(&file);
    let (sha256, size) = pack(Path::new(dist), &archive)?;
    let mut pin = format!(
        "[{}]\nurl = {}/{file}\nsize = {size}\nsha256 = {sha256}\nlibrary = {}\nsource = {}\nrecipe = {}\n",
        identity.target,
        url.trim_end_matches('/'),
        identity.library,
        identity.source,
        identity.recipe,
    );
    if let Some((key, value)) = needs {
        pin.push_str(&format!("{key} = {value}\n"));
    }
    bundle_archive::Pins::parse(&pin).map_err(|e| format!("the pin of {file} cannot be read back: {e}"))?;
    let beside = Path::new(out).join(format!("{file}.pin"));
    std::fs::write(&beside, pin).map_err(|e| format!("cannot write {}: {e}", beside.display()))?;
    println!("{file}");
    Ok(())
}
