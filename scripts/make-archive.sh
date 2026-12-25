#!/usr/bin/env bash
#
# make-archive.sh LIBRARY TAG WORK PACKER MACHINE URL [SYSROOT]
#
# Build this machine's archive of a released library, on Linux or macOS:
# from a fresh clone at TAG, by the crate's own build script, as a consumer's
# build from source does. scripts/release.sh runs it; make-archive.ps1 is the
# same for Windows.
#
#   LIBRARY  ffmpeg or pdfium
#   TAG      the tag of the crate that builds it (ffmpeg-bundle, or
#            pdfium-render-bundled, which pins PDFium's recipe)
#   WORK     a directory that is not there yet, outside every home folder:
#            compilers write it into the library
#   PACKER   the commit of ffmpeg-bundle whose bundle-archive packs it
#   MACHINE  what build.txt says of the machine that made it
#   URL      where the release's files are downloaded from
#   SYSROOT  on Linux, the sysroot it is compiled against
#
# The archive and its pin are in WORK/out, and the last line printed is the
# archive's name.

set -euo pipefail

LIBRARY="$1" TAG="$2" WORK="$3" PACKER="$4" MACHINE="$5" URL="$6" SYSROOT="${7:-}"
GITHUB="https://github.com/jowharshamshiri"

case "$LIBRARY" in
    ffmpeg) CRATE=ffmpeg-bundle ;;
    pdfium) CRATE=pdfium-render-bundled ;;
    *) echo "make-archive.sh: '$LIBRARY' is neither ffmpeg nor pdfium" >&2; exit 1 ;;
esac
case "$WORK" in
    /Users/Shared/*) ;; # everybody's, so it names nobody
    /Users/* | /home/* | /root/*) echo "make-archive.sh: $WORK is under a home folder, and its path would be in the library" >&2; exit 1 ;;
    /*) ;;
    *) echo "make-archive.sh: $WORK is not an absolute path" >&2; exit 1 ;;
esac
if [ -e "$WORK" ]; then
    echo "make-archive.sh: $WORK is there already; an archive is made from nothing" >&2
    exit 1
fi
SYSTEM="$(uname -s)"
if [ "$SYSTEM" = Linux ] && [ -z "$SYSROOT" ]; then
    echo "make-archive.sh: on Linux a SYSROOT is needed: its glibc is the oldest the archive links with" >&2
    exit 1
fi

git clone --quiet --depth 1 --branch "$TAG" "$GITHUB/$CRATE" "$WORK/source"
mkdir "$WORK/out"
COMMIT="$(git -C "$WORK/source" rev-parse HEAD)"
cargo install --quiet --locked --git "$GITHUB/ffmpeg-bundle" --rev "$PACKER" --root "$WORK/tools" bundle-archive >&2

FEATURES=()
if [ "$LIBRARY" = pdfium ]; then
    if [ "$SYSTEM" = Darwin ]; then STDLIB="libc++"; else STDLIB="libstdc++"; fi
    FEATURES=(--no-default-features --features "static,$STDLIB,pdfium_latest,image")
fi
# Nothing of the caller's reaches the compilers but what is given here.
unset CFLAGS TARGET_CFLAGS MACOSX_DEPLOYMENT_TARGET PDFIUM_STATIC_LIB_PATH
[ -z "$SYSROOT" ] || export CFLAGS_x86_64_unknown_linux_gnu="--sysroot=$SYSROOT"
export FFMPEG_BUNDLE_FROM_SOURCE=1 FFMPEG_BUNDLE_BUILD_DIR="$WORK/build"
export PDFIUM_BUNDLE_FROM_SOURCE=1 PDFIUM_BUNDLE_DIST_DIR="$WORK/build/dist" PDFIUM_BUILD_DIR="$WORK/pdfium"
cargo build --manifest-path "$WORK/source/Cargo.toml" ${FEATURES[@]+"${FEATURES[@]}"} >&2

DISTS=("$WORK"/build/dist-*)
if [ "${#DISTS[@]}" != 1 ] || [ ! -f "${DISTS[0]}/build.txt" ]; then
    echo "make-archive.sh: the build left no one library with a build.txt in $WORK/build: ${DISTS[*]}" >&2
    exit 1
fi
DIST="${DISTS[0]}"

# awk reads all that clang says; head would end first, and break clang's pipe.
if [ "$LIBRARY" = pdfium ]; then
    COMPILER="$("$WORK/pdfium/pdfium/third_party/llvm-build/Release+Asserts/bin/clang" --version | awk 'NR == 1')"
else
    COMPILER="$(clang --version | awk 'NR == 1')"
fi
FACTS=("tag=$TAG" "commit=$COMMIT" "compiler=$COMPILER" "machine=$MACHINE" "system=$(uname -sr)")
if [ "$SYSTEM" = Darwin ]; then
    # The newest any object asks for is the oldest the library runs on.
    NEEDS="$(for library in "$DIST"/lib/*.a; do otool -l "$library"; done |
        awk '$1 == "minos" { split($2, v, "."); n = v[1] * 1000 + v[2]; if (n > most) { most = n; text = v[1] "." v[2] } } END { print text }')"
    FACTS+=("macos=$NEEDS" "sdk=$(xcrun --show-sdk-version)")
fi
"$WORK/tools/bin/bundle-archive" "$DIST" "$WORK/out" "$URL" "${FACTS[@]}"
