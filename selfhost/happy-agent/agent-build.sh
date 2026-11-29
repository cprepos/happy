#!/bin/bash
# Builds the Happy Agent standalone binary from packages/happy-agent (make agent-build).
#
#   agent-build.sh <linux-x64|darwin-arm64>
#
#   linux-x64     in the happy-agent-build container (Dockerfile.build) on this host: the
#                 package is bind-mounted, built as uid 1000, caches in AGENT_BUILD_CACHE
#   darwin-arm64  natively on AGENT_DARWIN_HOST (prep-air): darwin-tools.sh sets up the
#                 user-space toolchain, the tracked files of packages/happy-agent are rsynced to
#                 ~/happy-agent-build/<key>/, built there, ad-hoc signed with upstream's
#                 entitlements and copied back here
#
# Output: packages/happy-agent/packages/happy-agent/dist/bin/happy-agent-<target>, plus a
# <binary>.stamp holding the cache key: a hash of the content of every tracked file under
# packages/happy-agent, of selfhost/happy-agent/VERSION and of the build recipe (this script,
# build-tree.sh, Dockerfile.build, darwin-tools.sh). With the binary present and the stamp
# matching, the build is skipped (AGENT_REBUILD=1 rebuilds). Either way the binary's --version must
# print "Happy Agent <VERSION>" (darwin: on the Mac), or the target fails.
set -euo pipefail
TARGET="${1:?usage: agent-build.sh <linux-x64|darwin-arm64>}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(git -C "$HERE" rev-parse --show-toplevel)"
PKG="$REPO/packages/happy-agent"
VERSION="$(tr -d '[:space:]' < "$HERE/VERSION")"
CACHE="${AGENT_BUILD_CACHE:-$HOME/.cache/happy-agent-build}"
DARWIN_HOST="${AGENT_DARWIN_HOST:-prep-air}"
JOBS="${CARGO_BUILD_JOBS:-}"
OUT_REL="packages/happy-agent/dist/bin/happy-agent-$TARGET"
OUT="$PKG/$OUT_REL"
STAMP="$OUT.stamp"
SSH=(ssh -o BatchMode=yes -o ConnectTimeout=15 "$DARWIN_HOST")

say() { printf '== agent-build %s: %s\n' "$TARGET" "$*"; }
die() { printf 'agent-build %s: FAILED: %s\n' "$TARGET" "$*" >&2; exit 1; }
case "$TARGET" in linux-x64|darwin-arm64) ;; *) die "unsupported target (linux-x64, darwin-arm64)";; esac
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-preview\.[0-9]+)?$ ]] || die "bad VERSION '$VERSION'"

cache_key() {
    {
        (cd "$REPO" && git ls-files -z packages/happy-agent | xargs -0 -r sha256sum -- 2>&1) || true
        echo "VERSION=$VERSION TARGET=$TARGET"
        (cd "$HERE" && sha256sum agent-build.sh build-tree.sh Dockerfile.build darwin-tools.sh)
    } | sha256sum | cut -c1-64
}

check_version() { # <output of --version>
    local got="$1" want="Happy Agent $VERSION"
    [ "$got" = "$want" ] || die "--version printed '$got', expected '$want'"
    say "check OK: --version = $got"
}

build_linux() {
    local img="happy-agent-build:$(sha256sum "$HERE/Dockerfile.build" | cut -c1-12)"
    if ! docker image inspect "$img" >/dev/null 2>&1; then
        say "build image $img"
        local ctx; ctx="$(mktemp -d)"
        docker build -t "$img" -f "$HERE/Dockerfile.build" "$ctx"
        rmdir "$ctx"
    fi
    mkdir -p "$CACHE/linux-x64/home" "$CACHE/linux-x64/cargo"
    say "build in $img (jobs ${JOBS:-$(nproc)})"
    docker run --rm --init -u 1000:1000 \
        -v "$PKG:/src" -v "$CACHE/linux-x64:/cache" -v "$HERE/build-tree.sh:/build-tree.sh:ro" \
        -e HOME=/cache/home -e CARGO_HOME=/cache/cargo -e HAPPY_AGENT_BUILD_CACHE=/cache \
        -e CARGO_BUILD_JOBS="${JOBS:-$(nproc)}" \
        "$img" bash /build-tree.sh /src linux-x64 "$VERSION"
}

check_linux() { # runs in the build image: ubuntu:24.04, the same glibc as the runtime image
    local img="happy-agent-build:$(sha256sum "$HERE/Dockerfile.build" | cut -c1-12)"
    docker image inspect "$img" >/dev/null 2>&1 || img=ubuntu:24.04
    check_version "$(docker run --rm -u 1000:1000 -e HOME=/tmp -v "$OUT:/happy-agent:ro" "$img" /happy-agent --version)"
}

build_darwin() {
    local key="$1" dir="happy-agent-build/${1:0:16}"
    say "toolchain on $DARWIN_HOST (darwin-tools.sh)"
    "${SSH[@]}" /bin/bash -s < "$HERE/darwin-tools.sh"
    say "tracked files of packages/happy-agent -> $DARWIN_HOST:~/$dir/"
    "${SSH[@]}" "mkdir -p ~/$dir"
    (cd "$REPO/packages/happy-agent" && git ls-files -z . \
        | rsync -a --from0 --files-from=- ./ "$DARWIN_HOST:$dir/tree/")
    rsync -a "$HERE/build-tree.sh" "$DARWIN_HOST:$dir/build-tree.sh"
    local jobs="${JOBS:-}"
    say "build on $DARWIN_HOST"
    "${SSH[@]}" ". ~/.local/happy-agent-tools/env.sh && cd ~/$dir \
        && HAPPY_AGENT_BUILD_CACHE=\$HOME/.cache/happy-agent-build CARGO_BUILD_JOBS=${jobs:-\$(sysctl -n hw.ncpu)} \
           bash build-tree.sh \$HOME/$dir/tree darwin-arm64 $VERSION"
    say "ad-hoc codesign with assets/macos/entitlements.plist"
    "${SSH[@]}" "cd ~/$dir/tree/packages/happy-agent \
        && codesign --force --sign - --identifier com.slopus.happy.agent --options runtime \
             --entitlements assets/macos/entitlements.plist dist/bin/happy-agent-darwin-arm64 \
        && codesign --verify --strict --verbose=2 dist/bin/happy-agent-darwin-arm64"
    mkdir -p "$(dirname "$OUT")"
    rsync -a "$DARWIN_HOST:$dir/tree/$OUT_REL" "$OUT.new"
    mv -f "$OUT.new" "$OUT"
}

check_darwin() { # <key>: runs the local copy on the Mac, so the check covers what was copied back
    local dir="happy-agent-build/${1:0:16}"
    "${SSH[@]}" "mkdir -p ~/$dir"
    rsync -a "$OUT" "$DARWIN_HOST:$dir/check-happy-agent-darwin-arm64"
    check_version "$("${SSH[@]}" "~/$dir/check-happy-agent-darwin-arm64 --version")"
}

KEY="$(cache_key)"
say "VERSION $VERSION, cache key ${KEY:0:16}, output $OUT"
if [ "${AGENT_REBUILD:-0}" != 1 ] && [ -x "$OUT" ] && [ -f "$STAMP" ] && [ "$(cat "$STAMP")" = "$KEY" ]; then
    say "cached: binary and stamp match, build skipped (AGENT_REBUILD=1 rebuilds)"
else
    start=$SECONDS
    case "$TARGET" in
        linux-x64) build_linux ;;
        darwin-arm64) build_darwin "$KEY" ;;
    esac
    [ -x "$OUT" ] || die "no binary at $OUT"
    say "built in $((SECONDS - start))s"
fi
case "$TARGET" in
    linux-x64) check_linux ;;
    darwin-arm64) check_darwin "$KEY" ;;
esac
[ -f "$STAMP" ] && [ "$(cat "$STAMP")" = "$KEY" ] || printf '%s\n' "$KEY" > "$STAMP"
say "OK $OUT ($(wc -c < "$OUT") bytes)"
