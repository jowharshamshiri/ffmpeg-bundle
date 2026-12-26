#!/usr/bin/env bash
#
# Make the archives of a library on a clean machine of each platform, and a
# draft release of them on GitHub.
#
#   scripts/release.sh ffmpeg|pdfium TAG DIR [PLATFORM...] [--publish]
#
# TAG is the tag of the crate that builds the library: ffmpeg-bundle's, or
# pdfium-render-bundled's, which pins PDFium's recipe. DIR collects the
# archives. A PLATFORM is three words, and one that is left out must have its
# archive in DIR from an earlier run:
#
#   --linux RUNNER MACHINE     x86_64-unknown-linux-gnu, against --sysroot PATH
#   --macos RUNNER MACHINE     aarch64-apple-darwin
#   --windows RUNNER MACHINE   x86_64-pc-windows-msvc
#
# RUNNER is what runs a command on that machine: 'ssh builder', or 'env' for
# this one. MACHINE is how the release describes it. The machine needs cargo,
# git and what the library's recipe needs, and nothing of ours: each archive is
# built from a fresh clone, in --work (by default /opt/static-bundles-build and
# C:\static-bundles-build), which must not be there yet and is left for its
# owner to delete. On macOS, /Users/Shared/static-bundles-build needs no
# administrator.
#
# The archives are checked against each other, against the tag and against
# their pins, and go into a DRAFT, which only the repository's owners see. The
# entries for archives.txt are printed: they go into the crate's next version,
# which is what consumers pin. With --publish the draft is made public, and
# nothing else is done.

set -euo pipefail

GITHUB="https://github.com/jowharshamshiri"
SCRIPTS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TARGETS=(x86_64-unknown-linux-gnu aarch64-apple-darwin x86_64-pc-windows-msvc)

die() { echo "release.sh: $*" >&2; exit 1; }

[ $# -ge 3 ] || die "usage: release.sh ffmpeg|pdfium TAG DIR [--linux|--macos|--windows RUNNER MACHINE]... [--sysroot PATH] [--work PATH] [--publish]"
LIBRARY="$1" TAG="$2" DIR="$3"; shift 3
case "$LIBRARY" in
    ffmpeg) CRATE=ffmpeg-bundle ;;
    pdfium) CRATE=pdfium-render-bundled ;;
    *) die "'$LIBRARY' is neither ffmpeg nor pdfium" ;;
esac

SYSROOT="" WORK="" PUBLISH=0 PLATFORMS=() RUNNERS=() MACHINES=()
while [ $# -gt 0 ]; do
    case "$1" in
        --linux | --macos | --windows)
            [ $# -ge 3 ] || die "$1 is given with a RUNNER and a MACHINE"
            PLATFORMS+=("${1#--}") RUNNERS+=("$2") MACHINES+=("$3"); shift 3 ;;
        --sysroot | --work)
            [ $# -ge 2 ] || die "$1 is given with a PATH"
            if [ "$1" = --work ]; then WORK="$2"; else SYSROOT="$2"; fi
            shift 2 ;;
        --publish) PUBLISH=1; shift ;;
        *) die "'$1' is not an option" ;;
    esac
done

SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/bundle-release.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT
git clone --quiet --depth 1 --branch "$TAG" "$GITHUB/$CRATE" "$SCRATCH/crate"
COMMIT="$(git -C "$SCRATCH/crate" rev-parse HEAD)"

# Where the release is: beside the recipe that builds the library.
if [ "$LIBRARY" = pdfium ]; then
    REPOSITORY=jowharshamshiri/pdfium_bundle
    RELEASE="$(awk -F' *= *' '$1 == "tag" { print $2 }' "$SCRATCH/crate/pdfium-bundle.txt")"
    [ -n "$RELEASE" ] || die "$CRATE $TAG pins no recipe tag"
else
    REPOSITORY=jowharshamshiri/ffmpeg-bundle
    RELEASE="$TAG"
fi
URL="https://github.com/$REPOSITORY/releases/download/$RELEASE"

if [ "$PUBLISH" = 1 ]; then
    [ "${#PLATFORMS[@]}" = 0 ] || die "--publish publishes the draft that is there, and makes no archive"
    gh release edit "$RELEASE" --repo "$REPOSITORY" --draft=false
    exit 0
fi

mkdir -p "$DIR"
sha256() {
    if command -v sha256sum > /dev/null; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d' ' -f1
}

# Run a script on a machine, given on its standard input, so that no quoting
# of ours has to survive the runner's own.
on_unix() { # RUNNER, script on stdin
    # Braces: bash reads the whole of it before it runs any, so nothing the
    # script starts can read the rest of it.
    # shellcheck disable=SC2086 # a runner is a list of words
    { echo '{'; cat; echo '} < /dev/null'; } | $1 bash -s
}
on_windows() { # RUNNER, script on stdin
    local read_and_run='$ProgressPreference = "SilentlyContinue"; & ([scriptblock]::Create([Console]::In.ReadToEnd()))'
    # shellcheck disable=SC2086
    $1 powershell -NoProfile -ExecutionPolicy Bypass -EncodedCommand \
        "$(printf '%s' "$read_and_run" | iconv -t UTF-16LE | base64 | tr -d '\n')"
}
powershell_word() { printf "'%s'" "$(printf '%s' "$1" | awk '{ gsub(/\047/, "\047\047"); print }')"; }

PACKER="$(git -C "$SCRIPTS" rev-parse HEAD)"
index=0
while [ "$index" -lt "${#PLATFORMS[@]}" ]; do
    platform="${PLATFORMS[$index]}" runner="${RUNNERS[$index]}" machine="${MACHINES[$index]}"
    index=$((index + 1))
    echo "==> $LIBRARY $TAG for $platform on $machine" >&2
    if [ "$platform" = windows ]; then
        work="${WORK:-C:\\static-bundles-build}"
        file="$({
            echo '& {'; cat "$SCRIPTS/make-archive.ps1"; printf '} '
            for word in "$LIBRARY" "$TAG" "$work" "$PACKER" "$machine" "$URL"; do powershell_word "$word"; printf ' '; done
        } | on_windows "$runner" | tr -d '\r' | tail -n 1)"
    else
        work="${WORK:-/opt/static-bundles-build}"
        sysroot=""; [ "$platform" != linux ] || sysroot="$SYSROOT"
        file="$({
            printf 'set --'; printf ' %q' "$LIBRARY" "$TAG" "$work" "$PACKER" "$machine" "$URL" "$sysroot"; echo
            cat "$SCRIPTS/make-archive.sh"
        } | on_unix "$runner" | tail -n 1)"
    fi
    case "$file" in
        "$LIBRARY"-*.tar.gz) ;;
        *) die "$machine made no archive; the last it said was '$file'" ;;
    esac
    # Base64: a shell between here and there may not pass every byte on.
    for name in "$file" "$file.pin"; do
        if [ "$platform" = windows ]; then
            echo "[Convert]::ToBase64String([IO.File]::ReadAllBytes($(powershell_word "$work\\out\\$name")))" | on_windows "$runner"
        else
            printf 'base64 < %q\n' "$work/out/$name" | on_unix "$runner"
        fi | tr -d '\r' | base64 -d > "$DIR/$name"
    done
done

# What is released is one library, whole: an archive for each platform, each
# made at this tag and just as its pin says.
field() { awk -F' = ' -v key="$2" '$1 == key { print $2; exit }' "$1"; }
FILES=() LIBRARIES=""
for target in "${TARGETS[@]}"; do
    pins=("$DIR/$LIBRARY"-*"-$target-"*.tar.gz.pin)
    [ -f "${pins[0]}" ] || die "$DIR has no archive for $target"
    [ "${#pins[@]}" = 1 ] || die "$DIR has more than one archive for $target: ${pins[*]}"
    pin="${pins[0]}" archive="${pins[0]%.pin}"
    name="$(basename "$archive")"
    [ "$(field "$pin" url)" = "$URL/$name" ] || die "$name was made for another release: $(field "$pin" url)"
    digest="$(sha256 "$archive")"
    [ "$digest" = "$(field "$pin" sha256)" ] || die "$name has the SHA-256 $digest, and its pin says $(field "$pin" sha256)"
    tar -xzOf "$archive" build.txt > "$SCRATCH/$target.txt"
    built="$(field "$SCRATCH/$target.txt" "built commit")"
    [ "$built" = "$COMMIT" ] || die "$name was built from the commit $built, and $TAG is $COMMIT"
    LIBRARIES="$LIBRARIES$(field "$pin" library) $(field "$pin" source)"$'\n'
    FILES+=("$archive")
done
[ "$(printf '%s' "$LIBRARIES" | sort -u | wc -l | tr -d ' ')" = 1 ] || die "the archives are not of one library: $LIBRARIES"

if [ "$LIBRARY" = ffmpeg ]; then
    TITLE="FFmpeg $(tr -d '[:space:]' < "$SCRATCH/crate/ffmpeg-version.txt") static libraries, $RELEASE"
else
    TITLE="PDFium static libraries, $RELEASE"
fi
{
    # A paragraph is one line: GitHub shows every line break in a release.
    if [ "$LIBRARY" = ffmpeg ]; then
        cat <<NOTES
Static FFmpeg libraries for Linux, macOS and Windows, built by this repository's recipe at $RELEASE. The crate links them by itself from the version after this one, which pins them by their SHA-256; \`link_flags.txt\` in each archive is for any other build.

FFmpeg is the work of the FFmpeg project (https://ffmpeg.org/). These libraries are built without its GPL and nonfree parts, and are under the GNU Lesser General Public License, version 2.1 or later: the text is in \`licences/\` of each archive. The exact source they are built from is attached, and the recipe is \`scripts/\` in this tag's source.

NOTES
    else
        cat <<NOTES
Static PDFium libraries for Linux, macOS and Windows, built by this repository's recipe at $RELEASE.

PDFium is the work of the PDFium authors. Each archive has its licence, and that of every third-party component compiled into it, in \`licences/\`.

NOTES
    fi
    cat <<NOTES
Debug information is left out. What each archive was built from, and on what, is below, and in its \`build.txt\`. \`SHA256SUMS\` has the digest of every file.
NOTES
    for target in "${TARGETS[@]}"; do
        printf '\n## %s\n\n```\n' "$target"; cat "$SCRATCH/$target.txt"; printf '```\n'
    done
} > "$SCRATCH/notes.md"

if [ "$LIBRARY" = ffmpeg ]; then
    version="$(tr -d '[:space:]' < "$SCRATCH/crate/ffmpeg-version.txt")"
    source="$SCRATCH/ffmpeg-$version-source.tar.gz"
    curl -fsSL --retry 3 -o "$source" "https://github.com/FFmpeg/FFmpeg/archive/refs/tags/$version.tar.gz"
    digest="$(sha256 "$source")" pinned="$(tr -d '[:space:]' < "$SCRATCH/crate/ffmpeg-source.sha256")"
    [ "$digest" = "$pinned" ] || die "FFmpeg's source has the SHA-256 $digest, and ffmpeg-source.sha256 says $pinned"
    FILES+=("$source")
fi
for file in "${FILES[@]}"; do echo "$(sha256 "$file")  $(basename "$file")"; done > "$SCRATCH/SHA256SUMS"
gh release create "$RELEASE" --repo "$REPOSITORY" --draft --verify-tag --title "$TITLE" \
    --notes-file "$SCRATCH/notes.md" "${FILES[@]}" "$SCRATCH/SHA256SUMS" >&2
echo "==> a draft of $RELEASE is on $REPOSITORY; archives.txt of $CRATE's next version pins:" >&2
for target in "${TARGETS[@]}"; do cat "$DIR/$LIBRARY"-*"-$target-"*.tar.gz.pin; echo; done
