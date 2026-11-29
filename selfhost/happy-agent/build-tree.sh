#!/bin/bash
# Builds the Happy Agent standalone binary from a copy of packages/happy-agent, with the
# exact sequence of its release workflow. Run by agent.mk, never by hand:
#   linux-x64     inside the happy-agent-build container (Dockerfile.build), tree bind-mounted
#   darwin-arm64  on prep-air, natively, after darwin-tools.sh set up the toolchain
#
#   build-tree.sh <tree> <target> <version>
#
# Environment:
#   HAPPY_AGENT_BUILD_CACHE  persistent cache: the pnpm store and the cloned monty and libsql
#                            sources with their cargo target dirs, so a rebuild is incremental
#   CARGO_BUILD_JOBS         passed to both native builds (upstream defaults to 2)
# Output: <tree>/packages/happy-agent/dist/bin/happy-agent-<target>
set -euo pipefail
TREE="${1:?tree}"; TARGET="${2:?target}"; VERSION="${3:?version}"
CACHE="${HAPPY_AGENT_BUILD_CACHE:?HAPPY_AGENT_BUILD_CACHE}"
export CARGO_BUILD_JOBS="${CARGO_BUILD_JOBS:-$(getconf _NPROCESSORS_ONLN)}"
export CI=1 COREPACK_ENABLE_DOWNLOAD_PROMPT=0
# Native sources live in the cache, not in the tree, so a fresh tree reuses them.
export HAPPY_LIBSQL_BUILD_DIR="$CACHE/native-libsql/$TARGET"
export HAPPY_MONTY_SOURCE_DIR="$CACHE/native-monty/$TARGET"
mkdir -p "$CACHE/pnpm-store" "$CACHE/native-libsql" "$CACHE/native-monty"

say() { printf '== agent-build %s: %s\n' "$TARGET" "$*"; }
cd "$TREE"
say "tools: node $(node -v), pnpm $(pnpm -v), bun $(bun --version), $(rustc +1.95.0 --version), cmake $(cmake --version | head -1 | awk '{print $3}'), jobs $CARGO_BUILD_JOBS"

say "pnpm install"
pnpm install --frozen-lockfile --config.side-effects-cache=false --store-dir "$CACHE/pnpm-store"

say "JavaScript builds"
pnpm --filter @slopus/happy-agent-supervisor build
pnpm --filter @slopus/happy-providers build
pnpm --filter @slopus/happy-agent-compute build
pnpm --filter @slopus/happy-agent-modules build
pnpm --filter @slopus/happy-agent build

say "native libsql binding"
pnpm --filter @slopus/happy-agent build:native:libsql
say "native monty worker"
pnpm --filter @slopus/happy-agent build:native:monty

say "standalone binary (HAPPY_AGENT_RELEASE_VERSION=$VERSION)"
HAPPY_AGENT_RELEASE_VERSION="$VERSION" pnpm --filter @slopus/happy-agent build:bun --target "$TARGET"

BIN="packages/happy-agent/dist/bin/happy-agent-$TARGET"
[ -x "$BIN" ] || { echo "agent-build: $BIN was not produced" >&2; exit 1; }
say "built $BIN ($(wc -c < "$BIN") bytes)"
