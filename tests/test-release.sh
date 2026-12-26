#!/bin/bash
#
# What scripts/release.sh lets into a release, and what make-archive.sh
# refuses to start. Nothing is built or published: git, gh and curl are
# stand-ins, and the archives are made here.
#
# TEST21930-21934.

set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PASSED=0
FAILED=0
fail() { echo "  FAIL: $*" >&2; [ -f "${work:-}/out" ] && tail -5 "$work/out" >&2; exit 1; }
case_result() {
    if [ "$1" -eq 0 ]; then echo "  ok   — $2"; PASSED=$((PASSED + 1)); else FAILED=$((FAILED + 1)); fi
}
sha256() { shasum -a 256 "$1" | cut -d' ' -f1; }

COMMIT=1111111111111111111111111111111111111111
URL=https://github.com/jowharshamshiri/ffmpeg-bundle/releases/download/v9.0.0

# An archive for TARGET in DIR, built from COMMIT, and its pin.
archive() {
    local dir="$1" target="$2" commit="${3:-$COMMIT}" file="ffmpeg-n7.1-$2-0123456789abcdef.tar.gz" tree
    tree="$(mktemp -d "$work/tree.XXXXXX")"
    printf 'format = 1\nlibrary = ffmpeg n7.1\ntarget = %s\nbuilt commit = %s\n' "$target" "$commit" > "$tree/build.txt"
    tar -czf "$dir/$file" -C "$tree" build.txt
    printf '[%s]\nurl = %s/%s\nsize = 1\nsha256 = %s\nlibrary = ffmpeg n7.1\nsource = aa\nrecipe = bb\n' \
        "$target" "$URL" "$file" "$(sha256 "$dir/$file")" > "$dir/$file.pin"
}

setup() {
    work="$(mktemp -d "${TMPDIR:-/tmp}/bundle-release-test.XXXXXX")"; trap 'rm -rf "$work"' EXIT
    mkdir -p "$work/bin" "$work/dir"
    : > "$work/log"
    printf 'the source' > "$work/source"
    cat > "$work/bin/git" <<EOF
#!/bin/bash
case "\$*" in
    clone*) dest="\${@: -1}"; mkdir -p "\$dest"; echo n7.1 > "\$dest/ffmpeg-version.txt"; echo "$(sha256 "$work/source")" > "\$dest/ffmpeg-source.sha256" ;;
    *rev-parse*) echo $COMMIT ;;
esac
EOF
    cat > "$work/bin/gh" <<EOF
#!/bin/bash
echo "gh \$*" >> "$work/log"
EOF
    cat > "$work/bin/curl" <<EOF
#!/bin/bash
while [ \$# -gt 0 ]; do [ "\$1" = -o ] && cp "$work/source" "\$2"; shift; done
EOF
    chmod +x "$work/bin"/*
    for target in x86_64-unknown-linux-gnu aarch64-apple-darwin x86_64-pc-windows-msvc; do
        archive "$work/dir" "$target"
    done
}
release() { PATH="$work/bin:$PATH" bash "$ROOT/scripts/release.sh" ffmpeg v9.0.0 "$work/dir" "$@" > "$work/out" 2>&1; }
refused() { # what the error must say
    release && fail "it was released"
    grep -qF "$1" "$work/out" || fail "the error does not say '$1'"
    [ -s "$work/log" ] && fail "gh was run: $(cat "$work/log")"
    return 0
}

echo "TEST21930 — three archives of one tag become a draft, and never more than one"
(
    setup
    release || fail "it was refused"
    grep -q "^gh release create v9.0.0 .*--draft .*--verify-tag --title FFmpeg n7.1 static libraries, v9.0.0 " "$work/log" || fail "no draft was made: $(cat "$work/log")"
    for name in linux-gnu darwin msvc source SHA256SUMS; do grep -q "$name" "$work/log" || fail "the release has no $name"; done
    [ "$(grep -c '^url = ' "$work/out")" = 3 ] || fail "the pins were not printed"
    : > "$work/log"
    release --publish || fail "the draft was not published"
    [ "$(cat "$work/log")" = "gh release edit v9.0.0 --repo jowharshamshiri/ffmpeg-bundle --draft=false" ] || fail "publishing did more: $(cat "$work/log")"
    exit 0
)
case_result $? "a draft holds the archives, the source and their digests, and is made public only when asked"

echo "TEST21931 — an archive that is not what its pin says is not released"
(
    setup
    printf 'more' >> "$work/dir/ffmpeg-n7.1-aarch64-apple-darwin-0123456789abcdef.tar.gz"
    refused "its pin says"
)
case_result $? "a wrong checksum stops the release"

echo "TEST21932 — an archive built from another commit is not released"
(
    setup
    archive "$work/dir" x86_64-pc-windows-msvc 2222222222222222222222222222222222222222
    refused "was built from the commit 2222222222222222222222222222222222222222"
)
case_result $? "an archive of a stale recipe stops the release"

echo "TEST21933 — a platform with no archive stops the release"
(
    setup
    rm "$work/dir"/ffmpeg-*linux*
    refused "has no archive for x86_64-unknown-linux-gnu"
)
case_result $? "a release has every platform or is not made"

echo "TEST21934 — nothing is built under a home folder, or over what is there"
(
    setup
    make() { PATH="$work/bin:$PATH" bash "$ROOT/scripts/make-archive.sh" ffmpeg v9.0.0 "$1" "$COMMIT" test "$URL" /sysroot > "$work/out" 2>&1; }
    for home in /Users/someone/build /home/someone/build /root/build; do
        make "$home" && fail "$home was built in"
        grep -q "is under a home folder" "$work/out" || fail "the error does not say why $home is refused"
    done
    # The folder for everybody is no home folder. The clone fails, so that
    # nothing is made there.
    printf '#!/bin/bash\necho "git $*"; exit 1\n' > "$work/bin/git"
    make /Users/Shared/static-bundles-test && fail "it went on without its source"
    grep -q "^git clone" "$work/out" || fail "the folder for everybody was refused"
    [ -e /Users/Shared/static-bundles-test ] && fail "something was made in it"
    make "$work" && fail "a directory that is there was built in"
    grep -q "is there already" "$work/out" || fail "the error does not say it is there"
    grep -q 'under a home folder' "$ROOT/scripts/make-archive.ps1" || fail "the Windows script has no such rule"
    exit 0
)
case_result $? "a home folder, or a directory that is there, is refused before anything is fetched"

echo
echo "${PASSED} passed, ${FAILED} failed"
[ "$FAILED" -eq 0 ]
