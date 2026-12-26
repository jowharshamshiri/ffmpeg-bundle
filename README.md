# ffmpeg-bundle

Prebuilt, LGPL-only [FFmpeg](https://ffmpeg.org/) static archives and a thin
Rust FFI shim, so a Rust program can decode and encode media without requiring
FFmpeg to be installed on the machine it runs on.

**This project is packaging, not authorship.** Everything that does the actual
work here was written by the FFmpeg project and its contributors over more than
two decades. This repository fetches a pinned FFmpeg release, builds it with a
deliberately restricted configuration, and exposes the result to Cargo. The
credit belongs upstream; please direct thanks, bug reports about codec
behaviour, and any support you can offer to [the FFmpeg
project](https://ffmpeg.org/donations.html).

## Why this exists

Linking FFmpeg from Rust normally means one of two unhappy choices:

- **Depend on a system FFmpeg.** Then your program's behaviour depends on
  whichever version a distribution shipped, which codecs that build enabled,
  and whether the user has it at all. Reproducing a bug becomes a conversation
  about the user's package manager.
- **Vendor and build FFmpeg yourself.** Then every consumer of your crate
  inherits a C build: autotools, NASM, a working cross-compilation story, and
  a fifteen-minute compile in front of every `cargo build`.

This repository takes the second path once, in one place, with the build recipe
committed and the FFmpeg version pinned in `ffmpeg-version.txt`. Downstream
crates get a normal Cargo dependency, a fixed set of codecs, and a binary that
runs on a machine with no FFmpeg installed.

It is deliberately general: nothing here is specific to any particular
application.

## Licensing — please read this before distributing anything

FFmpeg is free software under the **GNU Lesser General Public License, version
2.1 or later**. This build is configured with `--disable-gpl` and no non-free
components, so the archives here are **LGPL-only**. That is a deliberate choice:
it keeps the licensing posture of anything that links them as simple as the LGPL
allows.

If you ship a binary that statically links these archives, the LGPL asks a few
things of you. In plain terms:

1. **Say so.** Give prominent notice that your program uses FFmpeg and that
   FFmpeg is covered by the LGPL-2.1-or-later, and include a copy of the
   licence. `licences/COPYING.LGPLv2.1` in each
   archive is the text.
2. **Provide the source.** Each release has the exact FFmpeg source its archives
   were built from attached, and the recipe is in `scripts/` at the release's
   tag. Redistribute both, or make them available on the same terms you make
   your own binary available.
3. **Allow relinking.** A user must be able to replace the FFmpeg part with
   their own modified version. Shipping the static archives from `lib/`
   alongside your object files, or your build recipe, satisfies this — which is
   the reason the archives here are kept as `.a` files rather than folded into
   an opaque binary.

If you enable GPL components by changing the configure flags in
`scripts/build-ffmpeg.sh`, none of the above holds any more and your entire
program becomes subject to the GPL. The flags are the licence.

This summary is a pointer, not legal advice. The licence text governs, and if
you are distributing commercially it is worth an hour of a lawyer's time.

### What is here, and whose it is

| Where | Contents | Copyright |
| --- | --- | --- |
| A release's `ffmpeg-*-source.tar.gz` | The unmodified FFmpeg source | The FFmpeg authors, LGPL-2.1-or-later |
| A release's archives | Static libraries and headers built from that source | The FFmpeg authors, LGPL-2.1-or-later |
| `scripts/`, `build.rs`, `src/`, `bundle-archive/` | Build recipe, release tooling and the Rust FFI shim | This repository's author, under the same licence |

FFmpeg's own `LICENSE.md`, in each archive's `licences/`, lists the licences of
every component it contains and is the authoritative statement.

## Using it

Add it as a Git dependency, pinned to the newest tag:

```toml
[dependencies.ffmpeg-bundle]
git = "https://github.com/jowharshamshiri/ffmpeg-bundle"
tag = "vX.Y.Z"
```

The build script gives cargo the include path and link flags, so a dependent
crate links FFmpeg without any further configuration.

### Where the libraries come from

`archives.txt` pins a released archive for each platform. The build script
downloads the one for its target, refuses it unless its SHA-256 is the pinned
one, and unpacks it into `STATIC_BUNDLES_CACHE_DIR`, or `static-bundles` in the
user's cache folder (`~/Library/Caches`, `~/.cache`, `%LOCALAPPDATA%`). Every
checkout on the machine links that one copy.

| In an archive | |
| --- | --- |
| `lib/`, `include/` | The static libraries and FFmpeg's headers |
| `link_flags.txt` | What a program links, for a build that is not cargo's |
| `licences/` | FFmpeg's `LICENSE.md` and the text of the LGPL |
| `build.txt` | What it was built from, by what, and the oldest system it links on |

Debug information is left out on every platform, so a debugger shows the names
of FFmpeg's functions and not its source lines.

An archive links on the glibc or macOS its `archives.txt` entry names, and newer.
A build it does not fit (an older system, C flags of its own, a platform with no
archive, or a recipe that has changed since) says why and builds FFmpeg from
source.

With no network, an archive already unpacked is linked. One that is missing
stops the build, which says what to download and where to put it.

### Building from source

```bash
FFMPEG_BUNDLE_FROM_SOURCE=1 cargo build
```

The build script runs `scripts/build-ffmpeg.sh` (`build-ffmpeg.ps1` on Windows).
It fetches the version named in `ffmpeg-version.txt` from GitHub, refuses it
unless its SHA-256 is the one in `ffmpeg-source.sha256`, configures it with the
restricted flag set and builds it. Moving to another FFmpeg release means
changing both files together. On Linux it is compiled against the sysroot the
target's C flags name, such as
`CFLAGS_x86_64_unknown_linux_gnu=--sysroot=/path/to/sysroot`.

### Making the archives of a new version

The archives of a release are built on a clean machine of each platform, from a
fresh clone at the tag, and go into a draft release:

```bash
scripts/release.sh ffmpeg v1.2.3 /path/to/archives \
    --linux 'ssh linux-builder' 'Ubuntu 24.04, new machine' --sysroot /path/to/sysroot \
    --windows 'ssh windows-builder' 'Windows Server 2025, new machine' \
    --macos env 'macOS 27, Apple silicon'
```

Each platform's option takes what runs a command on that machine (`ssh` and a
host, or `env` for this one) and how the release describes it. A platform left
out must have its archive in the folder from an earlier run. The command refuses
an archive that names a home folder, was built from another commit, or is not
what its checksum says, and prints the entries for `archives.txt`. Commit those as the
next version, and tag it: that is the version to depend on. The same
command with `--publish` in place of the platforms makes the draft public.

### Several builds at once

FFmpeg is built once for each version, recipe, platform and set of C flags,
into `FFMPEG_BUNDLE_BUILD_DIR` (or cargo's `OUT_DIR` when it is not set), and
every build that needs that combination afterwards links the same archives.
Builds that start together, such as one test run building several crates that
depend on this one, take turns: the first builds FFmpeg, and the rest wait for
it and then link what it built.

The turn is a lock file in the build directory, `build-<identity>.lock`, held
through the operating system's file locking. Beside it, `build-<identity>.owner`
says who holds it:

```text
pid=48213
host=build-mac
started=1795204003
```

`started` is when it took the lock, in seconds since 1970. A build that is
waiting is waiting for that process.

A build that is killed releases the lock as it dies, so the next one takes it
over at once instead of waiting for it; it says, in a cargo warning, whose
build it took over. FFmpeg's own build counts as part of the build that started
it: on Linux and macOS it keeps the lock until it ends, even when the build that
started it was killed first, and on Windows it ends with that build. Either way,
no second FFmpeg build starts in the same directory while one is still running.

`tests/test-build-lock.sh` runs builds of this crate side by side, with a
stand-in recipe, to check all of this.

## Changing what is enabled

`scripts/build-ffmpeg.sh` holds one `./configure` invocation, commented with the
reason for each decision. Enabling a codec means adding a flag there and
rebuilding; there is no hidden configuration elsewhere. Check the licence
implications of anything you add — some components are GPL, and a few are
non-free and cannot be redistributed at all.
