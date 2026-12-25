//! What a build may link, what it refuses, and what a release may carry.

use bundle_archive::*;
use std::cell::Cell;
use std::path::{Path, PathBuf};

const LINUX: &str = "x86_64-unknown-linux-gnu";
const MAC: &str = "aarch64-apple-darwin";
const SOURCE: &str = "EXAMPLE_FROM_SOURCE";

/// A directory of the test's own, removed when it ends.
struct Scratch(PathBuf);

impl Scratch {
    fn new(name: &str) -> Self {
        let dir = std::env::temp_dir().join(format!("bundle-archive-{}-{name}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        Self(dir)
    }
    fn write(&self, name: &str, content: impl AsRef<[u8]>) -> PathBuf {
        let path = self.0.join(name);
        std::fs::create_dir_all(path.parent().unwrap()).unwrap();
        std::fs::write(&path, content).unwrap();
        path
    }
}

impl Drop for Scratch {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

/// A server that has one file, and counts how often it is asked.
struct Server {
    file: Option<PathBuf>,
    asked: Cell<u32>,
}

impl Fetch for Server {
    fn fetch(&self, _url: &str, to: &Path) -> Result<(), String> {
        self.asked.set(self.asked.get() + 1);
        let file = self.file.as_ref().ok_or("the network is unreachable")?;
        std::fs::copy(file, to).map(|_| ()).map_err(|e| e.to_string())
    }
}

fn server(file: Option<PathBuf>) -> Server {
    Server { file, asked: Cell::new(0) }
}

fn identity() -> Identity {
    Identity {
        library: "ffmpeg n7.1".into(),
        source: "aa".into(),
        recipe: "bb".into(),
        target: LINUX.into(),
        macos: String::new(),
        flags: String::new(),
        sysroot: "cc".into(),
    }
}

/// A tree as a recipe leaves it, packed: the archive, and the text that pins
/// it.
fn released(scratch: &Scratch) -> (PathBuf, String) {
    for (name, content) in [
        ("dist/lib/libexample.a", "!<arch>\n"),
        ("dist/include/example.h", "int example(void);\n"),
        ("dist/licences/LICENSE", "the licence\n"),
        ("dist/build.txt", &identity().text()),
    ] {
        scratch.write(name, content);
    }
    let archive = scratch.0.join("example.tar.gz");
    let (sha256, size) = pack(&scratch.0.join("dist"), &archive).unwrap();
    let pins = format!(
        "# a comment\n[{LINUX}]\nurl = https://example.invalid/v1/example.tar.gz\nsize = {size}\n\
         sha256 = {sha256}\nlibrary = ffmpeg n7.1\nsource = aa\nrecipe = bb\nglibc = 2.35\n"
    );
    (archive, pins)
}

fn build<'a>() -> Build<'a> {
    Build {
        target: LINUX,
        library: "ffmpeg n7.1",
        source: "aa",
        recipe: "bb",
        flags: "",
        glibc: Ok(Version { major: 2, minor: 39 }),
        macos: None,
    }
}

fn pinned<'a>(pins: &'a Pins, build: &Build) -> &'a Pin {
    match pins.choose(build) {
        Choice::Archive(pin) => pin,
        Choice::Source(why) => panic!("no archive: {why}"),
    }
}

fn refused(pins: &Pins, build: &Build) -> String {
    match pins.choose(build) {
        Choice::Archive(pin) => panic!("{} was taken", pin.url),
        Choice::Source(why) => why,
    }
}

/// TEST21910: the identity is these exact characters. The digest is written
/// down, not computed, so a change of Rust release, machine or this code that
/// moved it would fail here.
#[test]
fn test21910_the_identity_is_the_same_everywhere() {
    assert_eq!(
        identity().text(),
        "format = 1\nlibrary = ffmpeg n7.1\nsource = aa\nrecipe = bb\n\
         target = x86_64-unknown-linux-gnu\nmacos =\nflags =\nsysroot = cc\n"
    );
    assert_eq!(identity().digest(), "f00e45196161697f85625d4909212805ff5e4b1943d06ab3fc917f7c9d7ac8bb");
}

/// TEST21911: a recipe checked out with Windows line endings is the same
/// recipe, and one with a changed line is not.
#[test]
fn test21911_a_recipe_is_its_lines() {
    let scratch = Scratch::new("recipe");
    let digest = |content: &str| {
        scratch.write("build.sh", content);
        digest_files(&scratch.0, &["build.sh"]).unwrap()
    };
    let unix = digest("one\ntwo\n");
    assert_eq!(digest("one\r\ntwo\r\n"), unix);
    assert_ne!(digest("one\nthree\n"), unix);
}

/// TEST21912: a sysroot is known by its headers, wherever it is, and a flag
/// beside it is kept.
#[test]
fn test21912_a_sysroot_is_its_headers() {
    let scratch = Scratch::new("sysroot");
    for (name, minor) in [("old", 35), ("moved", 35), ("new", 39)] {
        scratch.write(
            &format!("{name}/usr/include/features.h"),
            format!("#define\t__GLIBC__\t2\n# define __GLIBC_MINOR__ {minor}\n"),
        );
    }
    let flags = |name: &str| CFlags::parse(&format!("-O2 --sysroot={}", scratch.0.join(name).display())).unwrap();
    let digest = |name: &str| flags(name).sysroot_digest().unwrap();
    assert_eq!(digest("old"), digest("moved"));
    assert_ne!(digest("old"), digest("new"));
    assert_eq!(flags("old").rest, "-O2");
    assert_eq!(glibc_of(&scratch.0.join("old")), Ok(Version { major: 2, minor: 35 }));
    let missing = CFlags::parse("--sysroot /absent").unwrap_err();
    assert!(missing.contains("/absent"), "{missing}");
}

/// TEST21913: a build links the archive of its own target, version and
/// recipe. One pinned from another recipe is not taken, and the reason names
/// what differs.
#[test]
fn test21913_a_stale_pin_is_not_linked() {
    let scratch = Scratch::new("stale");
    let pins = Pins::parse(&released(&scratch).1).unwrap();
    assert_eq!(pinned(&pins, &build()).target, LINUX);
    let recipe = refused(&pins, &Build { recipe: "changed", ..build() });
    assert!(recipe.contains("another recipe") && recipe.contains("changed"), "{recipe}");
    assert!(refused(&pins, &Build { library: "ffmpeg n8.0", ..build() }).contains("another version"));
    assert!(refused(&pins, &Build { source: "dd", ..build() }).contains("another source"));
    assert!(refused(&pins, &Build { target: MAC, ..build() }).contains(MAC));
    assert!(refused(&Pins::parse("# none yet\n").unwrap(), &build()).contains(LINUX));
}

/// TEST21914: an archive is linked by a build for the system it was made for
/// or a newer one, and by none that asks for something it was not compiled
/// with.
#[test]
fn test21914_an_archive_fits_the_system_it_was_made_for() {
    let scratch = Scratch::new("fits");
    let text = released(&scratch).1;
    let pins = Pins::parse(&text).unwrap();
    let glibc = |minor| Build { glibc: Ok(Version { major: 2, minor }), ..build() };
    pinned(&pins, &glibc(35));
    assert!(refused(&pins, &glibc(34)).contains("glibc 2.34"));
    // 2.4 is older than 2.35.
    refused(&pins, &glibc(4));
    assert!(refused(&pins, &Build { glibc: Err("no headers".into()), ..build() }).contains("no headers"));
    assert!(refused(&pins, &Build { flags: "-march=native", ..build() }).contains("-march=native"));

    let mac = Pins::parse(&text.replace(LINUX, MAC).replace("glibc = 2.35", "macos = 12.0")).unwrap();
    let macos = |macos| Build { target: MAC, glibc: Err("not Linux".into()), macos, ..build() };
    pinned(&mac, &macos(None));
    pinned(&mac, &macos(Some(Version { major: 13, minor: 0 })));
    assert!(refused(&mac, &macos(Some(Version { major: 11, minor: 0 }))).contains("macOS 11.0"));
}

/// TEST21915: a pin that is not whole is refused, naming the key.
#[test]
fn test21915_a_pin_is_whole_or_refused() {
    let scratch = Scratch::new("whole");
    let text = released(&scratch).1;
    for (from, to, named) in [
        ("glibc = 2.35\n", "", "`glibc`"),
        ("recipe = bb\n", "", "`recipe`"),
        ("recipe = bb", "recipe = bb\nrecipe = cc", "`recipe`"),
        ("recipe = bb", "recipes = bb", "`recipes`"),
        ("sha256 = ", "sha256 = X", "`sha256`"),
        ("https://", "http://", "`url`"),
    ] {
        let changed = text.replace(from, to);
        assert_ne!(changed, text);
        let error = Pins::parse(&changed).unwrap_err();
        assert!(error.contains(named), "{error}");
    }
}

/// TEST21916: an archive is downloaded once for a machine and is there whole
/// afterwards, with no network.
#[test]
fn test21916_an_archive_is_downloaded_once() {
    let scratch = Scratch::new("once");
    let (archive, text) = released(&scratch);
    let pins = Pins::parse(&text).unwrap();
    let pin = pinned(&pins, &build());
    let (cache, server) = (scratch.0.join("cache"), server(Some(archive)));
    let dir = obtain(pin, &cache, &server, SOURCE).unwrap();
    assert_eq!(std::fs::read_to_string(dir.join("lib/libexample.a")).unwrap(), "!<arch>\n");
    assert_eq!(std::fs::read_to_string(dir.join("build.txt")).unwrap(), identity().text());
    assert_eq!(obtain(pin, &cache, &server, SOURCE).unwrap(), dir);
    assert_eq!(server.asked.get(), 1);
    assert_eq!(std::fs::read_dir(&cache).unwrap().count(), 1, "something was left beside the archive");
}

/// TEST21917: a download that is not the pinned archive stops the build,
/// naming the file and both digests, and leaves nothing to be linked later.
#[test]
fn test21917_a_wrong_checksum_is_refused() {
    let scratch = Scratch::new("checksum");
    let (archive, text) = released(&scratch);
    let pins = Pins::parse(&text).unwrap();
    let pin = pinned(&pins, &build());
    let mut bytes = std::fs::read(&archive).unwrap();
    // The gzip header's operating-system byte: it unpacks just as well.
    bytes[9] ^= 1;
    let other = scratch.write("other.tar.gz", &bytes);
    let cache = scratch.0.join("cache");
    let error = obtain(pin, &cache, &server(Some(other)), SOURCE).unwrap_err();
    for part in ["example.tar.gz", &pin.sha256, &sha256_hex(&bytes), SOURCE] {
        assert!(error.contains(part), "no {part}: {error}");
    }
    assert_eq!(std::fs::read_dir(&cache).unwrap().count(), 0);
}

/// TEST21918: with no network the build stops, saying where the file goes,
/// what it is and how to build from source; the file put there is used, and
/// checked like a download.
#[test]
fn test21918_an_archive_can_be_put_in_place_by_hand() {
    let scratch = Scratch::new("offline");
    let (archive, text) = released(&scratch);
    let pins = Pins::parse(&text).unwrap();
    let pin = pinned(&pins, &build());
    let cache = scratch.0.join("cache");
    let place = cache.join("example.tar.gz");
    let error = obtain(pin, &cache, &server(None), SOURCE).unwrap_err();
    for part in [pin.url.as_str(), &pin.sha256, &place.display().to_string(), SOURCE, "unreachable"] {
        assert!(error.contains(part), "no {part}: {error}");
    }
    std::fs::write(&place, "something else").unwrap();
    obtain(pin, &cache, &server(None), SOURCE).unwrap_err();
    assert!(place.is_file(), "a file somebody put there was removed");
    std::fs::copy(archive, &place).unwrap();
    assert!(obtain(pin, &cache, &server(None), SOURCE).unwrap().join("lib/libexample.a").is_file());
}

/// TEST21919: an archive that names a path under a home folder is not made,
/// on any platform's spelling of one, and neither is one with no licences.
#[test]
fn test21919_a_home_path_is_not_released() {
    let scratch = Scratch::new("home");
    released(&scratch);
    let dist = scratch.0.join("dist");
    let to = scratch.0.join("refused.tar.gz");
    for home in ["/Users/someone/obj", "/home/someone/obj", "/root/obj", "C:\\Users\\someone\\obj", "/c/Users/someone"] {
        let object = scratch.write("dist/lib/other.a", [b"\0\x01--prefix=", home.as_bytes(), b"\0"].concat());
        let error = pack(&dist, &to).unwrap_err();
        assert!(error.contains("lib/other.a") && error.contains("someone") | error.contains("/root/obj"), "{error}");
        std::fs::remove_file(object).unwrap();
    }
    // macOS's folder for everybody names nobody, and excuses no other path.
    scratch.write("dist/lib/other.a", "--prefix=/Users/Shared/build");
    pack(&dist, &scratch.0.join("shared.tar.gz")).unwrap();
    let object = scratch.write("dist/lib/other.a", "/Users/Shared/build /Users/someone/build");
    assert!(pack(&dist, &to).unwrap_err().contains("/Users/someone/build"));
    std::fs::remove_file(object).unwrap();
    assert!(!to.exists());
    std::fs::remove_dir_all(dist.join("licences")).unwrap();
    assert!(pack(&dist, &to).unwrap_err().contains("licences"));
}

/// TEST21920: the same tree is the same archive.
#[test]
fn test21920_packing_is_repeatable() {
    let scratch = Scratch::new("repeat");
    let (first, _) = released(&scratch);
    let second = scratch.0.join("second.tar.gz");
    std::fs::write(scratch.0.join("dist/lib/libexample.a"), "!<arch>\n").unwrap();
    pack(&scratch.0.join("dist"), &second).unwrap();
    assert_eq!(std::fs::read(first).unwrap(), std::fs::read(second).unwrap());
}

/// TEST21922: the release command's packer names the archive by what is in
/// it, and writes the pin a build then takes it by. An archive compiled
/// against its builder's own C library is not made.
#[test]
fn test21922_the_packer_writes_the_pin() {
    let scratch = Scratch::new("packer");
    released(&scratch);
    let dist = scratch.0.join("dist");
    let run = |text: String| {
        scratch.write("dist/build.txt", text);
        std::process::Command::new(env!("CARGO_BIN_EXE_bundle-archive"))
            .args([dist.to_str().unwrap(), scratch.0.to_str().unwrap(), "https://example.invalid/v1", "tag=v1"])
            .output()
            .unwrap()
    };
    let made = run(format!("{}glibc = 2.35\n", identity().text()));
    assert!(made.status.success(), "{}", String::from_utf8_lossy(&made.stderr));
    let file = String::from_utf8(made.stdout).unwrap().trim().to_string();
    assert_eq!(file, format!("ffmpeg-n7.1-{LINUX}-{}.tar.gz", identity().short()));
    let pins = Pins::parse(&std::fs::read_to_string(scratch.0.join(format!("{file}.pin"))).unwrap()).unwrap();
    let pin = pinned(&pins, &build());
    assert_eq!(pin.glibc, Some(Version { major: 2, minor: 35 }));
    let dir = obtain(pin, &scratch.0.join("cache"), &server(Some(scratch.0.join(&file))), SOURCE).unwrap();
    let text = std::fs::read_to_string(dir.join("build.txt")).unwrap();
    assert_eq!(Identity::parse(&text), Ok(identity()));
    assert!(text.contains("built tag = v1\n"), "{text}");

    let own = Identity { sysroot: String::new(), ..identity() };
    let refused = run(format!("{}glibc = 2.39\n", own.text()));
    assert!(!refused.status.success());
    assert!(String::from_utf8_lossy(&refused.stderr).contains("sysroot"));
}

/// TEST21921: the machine's archives are where the variable says, or in the
/// user's cache folder, and a relative path is refused by name.
#[test]
fn test21921_the_cache_is_the_machines() {
    let root = std::env::temp_dir();
    let named = root.join("named").display().to_string();
    let only = |name: &'static str, value: String| move |asked: &str| (asked == name).then(|| value.clone());
    assert_eq!(cache_root(only("STATIC_BUNDLES_CACHE_DIR", named.clone())), Ok(PathBuf::from(&named)));
    let home = if cfg!(windows) { "LOCALAPPDATA" } else { "HOME" };
    let found = cache_root(only(home, named.clone())).unwrap();
    assert!(found.starts_with(&named) && found.ends_with("static-bundles"), "{found:?}");
    assert!(cache_root(only("STATIC_BUNDLES_CACHE_DIR", "here".into())).unwrap_err().contains("STATIC_BUNDLES_CACHE_DIR"));
    assert!(cache_root(|_| None).unwrap_err().contains("STATIC_BUNDLES_CACHE_DIR"));
}
