#!/usr/bin/env bash
#
# build-ffmpeg.sh — fetch a pinned ffmpeg release and produce static
# archives + headers, suitable for embedding into a downstream Rust
# crate without any system ffmpeg dependency.
#
# This script is the one source of truth for *how* the bundled
# libraries were configured. Re-running it regenerates the output
# exactly, bit-for-bit modulo timestamps embedded by ffmpeg itself.
#
# NOTHING IS WRITTEN INTO THE SOURCE TREE. The archives are a build
# product, not source, so they are never committed: a consumer builds
# them, into a build directory, from this pinned recipe. `build.rs`
# runs this script for exactly that reason, so resolving this crate
# from a git tag needs no manual step and carries no prebuilt binary.
#
# We disable everything by default and re-enable only the muxers,
# demuxers, decoders, parsers, encoders, filters, and protocols
# strictly needed for video → frames decoding inside videocartridge.
# Network, GPL, nonfree, programs (ffmpeg/ffplay/ffprobe), examples,
# documentation: all off. On macOS we use the system clang and the
# Apple toolchain — no third-party deps.
#
# Hard requirements on the build machine:
#   - clang/cc (Xcode CLT)
#   - make, pkg-config, nasm or yasm (for x86 SIMD; the configure
#     auto-detects which)
#   - curl and tar for source fetch, sha256sum or shasum to verify it
#     against ffmpeg-source.sha256
#
# Output:
# Required environment:
#   FFMPEG_BUNDLE_BUILD_DIR   where everything this script produces goes.
#                             Deliberately has NO default: the one wrong
#                             answer is the source tree, and a default is
#                             how output ends up there. `build.rs` passes
#                             cargo's own build directory; a human passes
#                             wherever their workspace keeps build output.
#
# Output, all under $FFMPEG_BUNDLE_BUILD_DIR:
#   sources/            the fetched ffmpeg tarball, unpacked
#   obj/<version>/      the configure + make scratch tree
#   dist/lib/libavdevice.a  libavformat.a  libavcodec.a
#                       libavutil.a  libswscale.a  libswresample.a
#   dist/include/libav*/...  libswscale/...  libswresample/...
#   dist/link_flags.txt
#   dist/ffmpeg-version.txt
#   dist/licences/LICENSE.md  COPYING.LGPLv2.1
#
# Re-run on demand. Idempotent — wipes dist/ at the start.

set -euo pipefail

cd "$(dirname "$0")/.."
ROOT="$(pwd)"

VERSION="$(cat ffmpeg-version.txt | tr -d '[:space:]')"
if [[ -z "$VERSION" ]]; then
    echo "ffmpeg-version.txt is empty; refusing to build" >&2
    exit 1
fi

if [[ -z "${FFMPEG_BUNDLE_BUILD_DIR:-}" ]]; then
    cat >&2 <<'USAGE'
build-ffmpeg.sh: FFMPEG_BUNDLE_BUILD_DIR is not set.

This script produces build output, and build output does not belong in a
source tree — which is the only place a default could put it. Name the
directory explicitly:

    FFMPEG_BUNDLE_BUILD_DIR=/path/to/build/ffmpeg scripts/build-ffmpeg.sh

`build.rs` sets it to cargo's own build directory, so consumers never run
this by hand.
USAGE
    exit 1
fi

OUT_ROOT="$FFMPEG_BUNDLE_BUILD_DIR"
mkdir -p "$OUT_ROOT"
SOURCES_DIR="$OUT_ROOT/sources"
SOURCE_DIR="$SOURCES_DIR/ffmpeg-$VERSION"
DIST_DIR="$OUT_ROOT/dist"
BUILD_DIR="$OUT_ROOT/obj/$VERSION"

echo "==> ffmpeg-embed: building ffmpeg $VERSION"
echo "    SOURCE_DIR = $SOURCE_DIR"
echo "    BUILD_DIR  = $BUILD_DIR"
echo "    DIST_DIR   = $DIST_DIR"

# ---------------------------------------------------------------------------
# Tool sanity
# ---------------------------------------------------------------------------

require() {
    if ! command -v "$1" >/dev/null 2>&1; then
        echo "missing required tool: $1" >&2
        exit 1
    fi
}
require make
require clang
require pkg-config
# nasm OR yasm — configure picks whichever is present
if ! command -v nasm >/dev/null 2>&1 && ! command -v yasm >/dev/null 2>&1; then
    echo "missing nasm or yasm (need one for SIMD asm); install with: brew install nasm" >&2
    exit 1
fi
require curl
require tar
# One digest, two names: Linux ships sha256sum, macOS ships shasum.
if command -v sha256sum >/dev/null 2>&1; then
    sha256() { sha256sum "$1" | cut -d' ' -f1; }
elif command -v shasum >/dev/null 2>&1; then
    sha256() { shasum -a 256 "$1" | cut -d' ' -f1; }
else
    echo "missing required tool: sha256sum or shasum" >&2
    exit 1
fi

EXPECTED_SHA256="$(tr -d '[:space:]' < ffmpeg-source.sha256)"
if [[ ! "$EXPECTED_SHA256" =~ ^[0-9a-f]{64}$ ]]; then
    echo "ffmpeg-source.sha256 does not hold a SHA-256 digest; refusing to build" >&2
    exit 1
fi

# ---------------------------------------------------------------------------
# Fetch
# ---------------------------------------------------------------------------

# Every artifact below is published by RENAME, and every guard tests the
# published name. That is the whole rule: a step is finished when its result
# is at its final name, and never merely because a name exists. Guarding on a
# path that is written in place makes an interrupted step indistinguishable
# from a completed one — and since every later run then skips it, the tree
# stays broken until someone who knows the layout deletes the right file.
if [[ ! -d "$SOURCE_DIR" ]]; then
    mkdir -p "$SOURCES_DIR"
    TARBALL="$SOURCES_DIR/ffmpeg-$VERSION.tar.gz"
    if [[ ! -f "$TARBALL" ]]; then
        # GitHub's archive of the pinned tag, not ffmpeg.org's release tarball.
        # ffmpeg.org's one server has answered with resets and timeouts for
        # long stretches — first the apex name, then www. — and a build that
        # dies there died for a reason with nothing to do with this recipe.
        # The tag's tree is the release tarball's, file for file, less the
        # VERSION file the release adds; that is written below.
        URL="https://github.com/FFmpeg/FFmpeg/archive/refs/tags/$VERSION.tar.gz"
        echo "==> Fetching $URL"
        curl -fL --retry 3 --retry-connrefused -o "$TARBALL.partial" "$URL"
        # Verified before it is published at the name that means "fetched",
        # so a tarball at that name is always the pinned source.
        ACTUAL_SHA256="$(sha256 "$TARBALL.partial")"
        if [[ "$ACTUAL_SHA256" != "$EXPECTED_SHA256" ]]; then
            rm -f "$TARBALL.partial"
            echo "$URL is not the pinned source: its SHA-256 is $ACTUAL_SHA256, and ffmpeg-source.sha256 pins $EXPECTED_SHA256" >&2
            exit 1
        fi
        mv "$TARBALL.partial" "$TARBALL"
    fi
    echo "==> Extracting $TARBALL"
    # Extracted beside the source tree and renamed in, for the same reason:
    # a killed `tar` leaves the scratch, which the next run replaces, rather
    # than a half-populated tree sitting at the name that means "fetched".
    EXTRACTING="$SOURCES_DIR/.extracting-$VERSION"
    rm -rf "$EXTRACTING"
    mkdir -p "$EXTRACTING"
    tar -xzf "$TARBALL" -C "$EXTRACTING"
    # The release's VERSION file, which the tag's tree lacks. ffmpeg names
    # itself from it, and without it asks `git describe` in the source
    # directory — which, under a build directory inside a consumer's checkout,
    # answers with the consumer's tag.
    printf '%s\n' "${VERSION#n}" > "$EXTRACTING/FFmpeg-$VERSION/VERSION"
    mv "$EXTRACTING/FFmpeg-$VERSION" "$SOURCE_DIR"
    rmdir "$EXTRACTING"
fi

# ---------------------------------------------------------------------------
# Configure
# ---------------------------------------------------------------------------
# Feature philosophy: disable EVERYTHING, then enable only what
# videocartridge needs to decode H.264, HEVC, VP9, AV1, MJPEG, MPEG-4
# from MP4/MOV/MKV/WebM containers, scale to a target size, and emit
# PNG/MJPEG frame images. No network protocols, no GPL/nonfree
# components, no programs, no docs. This keeps the static archives
# small and the patent/license posture clean (LGPL only).

# Decoders. Video: codecs you actually find in real-world video
# files (h264/hevc mandatory; vp8/vp9/av1 for web; mpeg4 for older
# MOV/MP4; mjpeg appears in some AVIs). Audio: aac (MOV/MP4 audio
# track), opus (WebM/MKV audio), flac/pcm/mp3 to support audio
# transcoding pipelines (audiocartridge).
# rawvideo: what v4l2/avfoundation webcams deliver for YUYV/NV12-class
# pixel formats (capture would otherwise fail with "no decoder for the
# device's codec"); mjpeg covers MJPEG cameras.
DECODERS=(h264 hevc vp8 vp9 av1 mpeg4 mjpeg rawvideo
          aac opus flac mp3 pcm_s16le pcm_s16be pcm_s24le pcm_s32le pcm_f32le vorbis alac)
# Encoders. flac for audiocartridge convert-audio outputs; aac for
# m4a remuxing fallback (the remux path doesn't transcode, but
# having the encoder makes the codec known to the muxer); pcm_s16le
# as the universal intermediate for WAV outputs.
ENCODERS=(flac aac pcm_s16le pcm_s24le pcm_f32le)
# Demuxers: containers we must read. mov covers .mov/.mp4/.m4a
# (they share the ISOBMFF demuxer). matroska covers .mkv/.webm.
# wav/flac/mp3/ogg/aac/aiff cover the standalone audio formats
# audiocartridge transcodes between.
DEMUXERS=(mov matroska avi mpegts flv
          wav flac mp3 ogg aac aiff)
# Muxers. ipod is ffmpeg's name for the M4A muxer (audio-only MP4
# variant); flac, wav, ogg, aac for the transcoded outputs the
# audiocartridge exposes.
MUXERS=(ipod mp4 flac wav ogg aac)
# Parsers: keyframe boundary parsing for the codecs above.
PARSERS=(h264 hevc vp8 vp9 av1 mpeg4video mjpeg
         aac opus flac mpegaudio)
# Filters: NONE. Our fps selection and resizing happens in Rust on
# already-decoded frames (sw scale is invoked directly via swscale's
# C API, not through libavfilter). Dropping libavfilter is the
# biggest single win — removes ~400 KB of static archive plus the
# huge filter graph machinery we don't need.
FILTERS=()
# Bitstream filters: needed to repackage encoded frames between
# extradata-bearing containers and our decoders.
BSFS=(h264_mp4toannexb hevc_mp4toannexb aac_adtstoasc)
# Protocols: only file: — we operate on bytes from stdin or a path,
# never the network. `pipe` lets us feed bytes via /dev/stdin.
PROTOCOLS=(file pipe)

# Build comma-separated lists for ./configure
join_csv() { local IFS=,; echo "$*"; }

CONFIG_FLAGS=(
    --prefix="$DIST_DIR"
    # Self-contained: static libraries, no shared, no programs.
    --disable-shared
    --enable-static
    --disable-programs
    --disable-doc
    --disable-htmlpages
    --disable-manpages
    --disable-podpages
    --disable-txtpages

    # License posture: stay LGPL-only.
    --disable-gpl
    --disable-nonfree

    # No debug information, which configure asks for by default: it is three
    # quarters of what the libraries weigh, and names the build's own paths.
    --disable-debug

    # Networking / DRM / autodetect off.
    --disable-network
    --disable-autodetect

    # libavfilter pulls in a lot of code we don't use; drop it.
    --disable-avfilter
    # libavdevice: live-feed capture backends (13.2 §Reference Media) —
    # microphone/webcam providers in the audio/video cartridges open
    # devices through avdevice input formats (alsa/v4l2 on Linux,
    # avfoundation on macOS — enabled per-platform below). Regenerating
    # dist/ with this enabled is the gate for landing the capture
    # providers.
    --enable-avdevice
    # We never write container files, so libavformat's muxer path is
    # not exercised; the demuxer half is still on. Disabling muxers
    # globally saves a small amount.
    # (Per-muxer enables below win over the global; we just don't
    # re-enable any.)

    # Disable everything in each category, then re-enable per the lists.
    --disable-everything

    # Re-enable our minimal set.
    --enable-decoder=$(join_csv "${DECODERS[@]}")
    --enable-demuxer=$(join_csv "${DEMUXERS[@]}")
    --enable-parser=$(join_csv "${PARSERS[@]}")
    --enable-bsf=$(join_csv "${BSFS[@]}")
    --enable-protocol=$(join_csv "${PROTOCOLS[@]}")

    # swscale + swresample are needed by avformat/avcodec for our
    # decode pipeline (color conversion when emitting RGBA frames,
    # sample format coercion in libavformat internals).
    --enable-swscale
    --enable-swresample

    # PIC for static archives that may be linked into final binaries
    # built as PIE (the cartridge SDK link line on macOS ARM64 is PIE).
    --enable-pic

    # Position the toolchain.
    --cc=clang
    --cxx=clang++
    --ld=clang
)

# The C flags of the build's target, as cargo's C builds receive them (build.rs
# reads CFLAGS_<target>, TARGET_CFLAGS or CFLAGS and passes them here): a
# sysroot, when the binary is built against an older C library than this
# machine's. ffmpeg is compiled AND linked with them, because clang is its
# linker driver too and configure links test programs: compiled against this
# machine's headers, the archives would ask for this machine's C library
# whatever the binary they are linked into was built for.
TARGET_CFLAGS="${FFMPEG_BUNDLE_TARGET_CFLAGS:-}"
if [[ -n "$TARGET_CFLAGS" ]]; then
    CONFIG_FLAGS+=(--extra-cflags="$TARGET_CFLAGS" --extra-ldflags="$TARGET_CFLAGS")
fi

# If the encoder/muxer/filter lists are non-empty in a future
# refactor, append the corresponding --enable-* flags. We leave the
# scaffolding in place but emit nothing today.
if (( ${#ENCODERS[@]} > 0 )); then
    CONFIG_FLAGS+=(--enable-encoder=$(join_csv "${ENCODERS[@]}"))
fi
if (( ${#MUXERS[@]} > 0 )); then
    CONFIG_FLAGS+=(--enable-muxer=$(join_csv "${MUXERS[@]}"))
fi
if (( ${#FILTERS[@]} > 0 )); then
    CONFIG_FLAGS+=(--enable-filter=$(join_csv "${FILTERS[@]}"))
fi

# Per-platform capture input devices (live feeds, 13.2 §Reference Media).
if [[ "$(uname)" == "Linux" ]]; then
    # Preflight: without the ALSA headers, ffmpeg's configure silently
    # drops the alsa indev and the dist ships WITHOUT microphone capture
    # — a broken live-feed backend nobody notices until runtime. Refuse.
    #
    # Asked of the compiler, with the target's flags, rather than of a path:
    # with a sysroot the headers that count are the sysroot's, and
    # /usr/include is this machine's.
    # shellcheck disable=SC2086 # the target's flags are a list of words
    if ! printf '#include <alsa/asoundlib.h>\n' | clang $TARGET_CFLAGS -E -x c - >/dev/null 2>&1; then
        echo "ERROR: ALSA development headers not found: clang ${TARGET_CFLAGS:+$TARGET_CFLAGS }cannot include <alsa/asoundlib.h>." >&2
        echo "Microphone capture (avdevice alsa indev) cannot be built without them." >&2
        if [[ -n "$TARGET_CFLAGS" ]]; then
            echo "They are looked for where those flags point: the sysroot must hold libasound2-dev." >&2
        else
            echo "Install them first: sudo apt install libasound2-dev  (Debian/Ubuntu)" >&2
            echo "                    sudo dnf install alsa-lib-devel   (Fedora)" >&2
        fi
        exit 1
    fi
    # --disable-autodetect turns the ALSA external library OFF regardless
    # of the indev flag (configure then silently drops the alsa indev), so
    # it must be enabled explicitly alongside the indev.
    CONFIG_FLAGS+=(--enable-alsa --enable-indev=alsa --enable-indev=v4l2)
fi

# macOS-specific: VideoToolbox HW decode is available but we keep the
# build host-portable. The fallback software decoders are always in.
if [[ "$(uname)" == "Darwin" ]]; then
    CONFIG_FLAGS+=(--enable-videotoolbox)
    # --enable-avfoundation as well as the indev, for the same reason the ALSA
    # branch above spells out: --disable-autodetect turns the AVFoundation
    # dependency OFF regardless of the indev flag, and configure then drops the
    # indev without saying so. config.mak records `!CONFIG_AVFOUNDATION=yes`
    # and libavdevice.a ships with four objects and no capture — which the
    # assertion at the end of this script is the only thing that notices.
    CONFIG_FLAGS+=(--enable-avfoundation --enable-indev=avfoundation)
    # Match deployment target to whatever the consuming Rust target
    # uses (the cartridge SDK currently targets recent macOS). Pin to
    # 12.0 conservatively.
    export MACOSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-12.0}"
fi

# ---------------------------------------------------------------------------
# Build
# ---------------------------------------------------------------------------

mkdir -p "$BUILD_DIR"
cd "$BUILD_DIR"

# Stamped by us AFTER configure returns, rather than guarded on `config.mak`.
# configure writes config.mak partway through its own run and keeps going, so
# a configure killed after that point left the file behind and every later run
# skipped configuring entirely — then `make` failed against a half-written
# config for as long as the tree survived.
CONFIGURED_STAMP="$BUILD_DIR/.configured-$VERSION"
if [[ ! -f "$CONFIGURED_STAMP" || "${RECONFIGURE:-0}" == "1" ]]; then
    echo "==> Configuring"
    rm -f "$CONFIGURED_STAMP"
    "$SOURCE_DIR/configure" "${CONFIG_FLAGS[@]}"
    touch "$CONFIGURED_STAMP"
fi

CORES="$(getconf _NPROCESSORS_ONLN 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo 4)"
echo "==> Building with -j$CORES"
make -j"$CORES"

# ---------------------------------------------------------------------------
# Stage dist/
# ---------------------------------------------------------------------------

rm -rf "$DIST_DIR"
mkdir -p "$DIST_DIR"

echo "==> Installing into $DIST_DIR"
make install

# Drop the .pc files and any docs/examples shipped under prefix; we
# only want lib/ + include/.
rm -rf "$DIST_DIR/share" "$DIST_DIR/lib/pkgconfig"

# ---------------------------------------------------------------------------
# Emit link_flags.txt and version stamp
# ---------------------------------------------------------------------------

# Relative to the tree: it is moved after this, and released to other machines.
LINK_FLAGS="-Llib"
LINK_FLAGS+=" -lavdevice -lavformat -lavcodec -lswscale -lswresample -lavutil"
# C runtime
LINK_FLAGS+=" -lm -lpthread"
# zlib is pulled in by avformat/avcodec for various container parsers.
LINK_FLAGS+=" -lz"
if [[ "$(uname)" == "Linux" ]]; then
    # avdevice's alsa indev (microphone capture).
    LINK_FLAGS+=" -lasound"
fi
if [[ "$(uname)" == "Darwin" ]]; then
    # Apple frameworks ffmpeg's mac codepaths reference at link time.
    # CoreFoundation/CoreVideo/CoreMedia/VideoToolbox are required when
    # --enable-videotoolbox is on. AudioToolbox and Security are pulled
    # in by some avformat hooks; CoreServices for content type sniffing.
    LINK_FLAGS+=" -framework CoreFoundation"
    LINK_FLAGS+=" -framework CoreVideo"
    LINK_FLAGS+=" -framework CoreMedia"
    LINK_FLAGS+=" -framework VideoToolbox"
    LINK_FLAGS+=" -framework AudioToolbox"
    LINK_FLAGS+=" -framework Security"
    LINK_FLAGS+=" -framework CoreServices"
    # avdevice's avfoundation indev (microphone and camera capture).
    LINK_FLAGS+=" -framework AVFoundation"
    LINK_FLAGS+=" -framework CoreAudio"
    LINK_FLAGS+=" -framework CoreGraphics"
    LINK_FLAGS+=" -framework Foundation"
fi

# Post-build verification: the capture backends this dist EXISTS to
# provide must actually be inside the archive — configure variants have
# silently dropped them before (missing headers, --disable-autodetect).
# A dist without them ships broken live-feed capture; refuse.
if [[ "$(uname)" == "Linux" ]]; then
    if ! ar t "$DIST_DIR/lib/libavdevice.a" | grep -q "^alsa"; then
        echo "ERROR: built libavdevice.a contains no alsa members — the alsa indev was dropped." >&2
        echo "Check ffmpeg's configure output for why alsa was not enabled." >&2
        exit 1
    fi
    if ! ar t "$DIST_DIR/lib/libavdevice.a" | grep -q "^v4l2"; then
        echo "ERROR: built libavdevice.a contains no v4l2 members — webcam capture was dropped." >&2
        exit 1
    fi
fi
if [[ "$(uname)" == "Darwin" ]]; then
    if ! ar t "$DIST_DIR/lib/libavdevice.a" | grep -qi "avfoundation"; then
        echo "ERROR: built libavdevice.a contains no avfoundation members — capture was dropped." >&2
        exit 1
    fi
fi

echo "$LINK_FLAGS" > "$DIST_DIR/link_flags.txt"
cp "$ROOT/ffmpeg-version.txt" "$DIST_DIR/ffmpeg-version.txt"

# The licence goes wherever the libraries go: FFmpeg's own statement of what
# covers each part, and the text of the LGPL this build is under.
mkdir -p "$DIST_DIR/licences"
cp "$SOURCE_DIR/LICENSE.md" "$SOURCE_DIR/COPYING.LGPLv2.1" "$DIST_DIR/licences/"

echo "==> Done. dist/ contents:"
( cd "$DIST_DIR" && find lib include -maxdepth 2 -type f | sort )
echo
echo "    Total static archive size: $(du -ch "$DIST_DIR/lib"/*.a | tail -n1 | awk '{print $1}')"
