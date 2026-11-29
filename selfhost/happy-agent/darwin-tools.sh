#!/bin/bash
# Sets up the darwin-arm64 Happy Agent build toolchain on a Mac, in user space only (no sudo,
# nothing system-wide, no shell rc changes). Piped to the Mac by agent-build.sh as
# `ssh <mac> /bin/bash -s`; idempotent, so every build runs it and it only installs what is
# missing:
#   mise            ~/.local/bin/mise (installs node and cmake below)
#   node 24, cmake  via mise into ~/.local/share/mise
#   pnpm 10.28.1    via node 24's corepack, shims in ~/.local/happy-agent-tools/bin
#   bun 1.4.4       the release zip (checksum-pinned) into ~/.bun/bin
#   rust 1.95.0     rustup into ~/.rustup and ~/.cargo
# Writes ~/.local/happy-agent-tools/env.sh, which the build sources for its PATH.
set -euo pipefail
NODE_VERSION=24.22.3
CMAKE_VERSION=3.31.6
PNPM_VERSION=10.28.1
BUN_VERSION=1.4.4
BUN_SHA256=c240d7f0ccb90c263a849fcdb09b7ee62630d921348ed6aafda86b9d577bc510
RUST_TOOLCHAIN=1.95.0
RUSTUP_VERSION=1.29.3
RUSTUP_INIT_SHA256=63752a1919a3a4793173ec70f8f212621a7ce38ba6a246095984482f4de20f9f

TOOLS="$HOME/.local/happy-agent-tools"
MISE="$HOME/.local/bin/mise"
export PATH="/usr/bin:/bin:/usr/sbin:/sbin"
say() { printf '== darwin-tools: %s\n' "$*"; }
mkdir -p "$TOOLS/bin" "$HOME/.local/bin"
[ "$(uname -s)-$(uname -m)" = Darwin-arm64 ] || { echo "darwin-tools: not an arm64 Mac" >&2; exit 1; }
command -v swift >/dev/null && command -v codesign >/dev/null \
    || { echo "darwin-tools: Xcode (swift, codesign) is required" >&2; exit 1; }

if [ ! -x "$MISE" ]; then
    say "installing mise into $MISE"
    curl -fsSL https://mise.run | MISE_INSTALL_PATH="$MISE" sh >/dev/null
fi
"$MISE" install -y "node@$NODE_VERSION" "cmake@$CMAKE_VERSION" >/dev/null
NODE_BIN="$("$MISE" where "node@$NODE_VERSION")/bin"
CMAKE_BIN="$("$MISE" where "cmake@$CMAKE_VERSION")/bin"
[ -x "$CMAKE_BIN/cmake" ] || CMAKE_BIN="$(dirname "$(find "$("$MISE" where "cmake@$CMAKE_VERSION")" -type f -name cmake -perm -u+x | head -1)")"

export COREPACK_HOME="$TOOLS/corepack" COREPACK_ENABLE_DOWNLOAD_PROMPT=0
if [ "$(PATH="$TOOLS/bin:$NODE_BIN:$PATH" pnpm -v 2>/dev/null)" != "$PNPM_VERSION" ]; then
    say "pnpm $PNPM_VERSION via corepack"
    PATH="$NODE_BIN:$PATH" "$NODE_BIN/corepack" enable --install-directory "$TOOLS/bin" pnpm
    PATH="$NODE_BIN:$PATH" "$NODE_BIN/corepack" prepare "pnpm@$PNPM_VERSION" --activate >/dev/null
fi

if [ "$("$HOME/.bun/bin/bun" --version 2>/dev/null)" != "$BUN_VERSION" ]; then
    say "bun $BUN_VERSION into ~/.bun/bin"
    tmp="$(mktemp -d)"
    curl -fsSLo "$tmp/bun.zip" "https://github.com/oven-sh/bun/releases/download/bun-v$BUN_VERSION/bun-darwin-aarch64.zip"
    echo "$BUN_SHA256  $tmp/bun.zip" | shasum -a 256 -c - >/dev/null
    unzip -q "$tmp/bun.zip" -d "$tmp"
    mkdir -p "$HOME/.bun/bin"
    install -m 0755 "$tmp/bun-darwin-aarch64/bun" "$HOME/.bun/bin/bun.new"
    mv -f "$HOME/.bun/bin/bun.new" "$HOME/.bun/bin/bun"
    rm -rf "$tmp"
fi

export RUSTUP_HOME="$HOME/.rustup" CARGO_HOME="$HOME/.cargo"
if [ ! -x "$CARGO_HOME/bin/rustup" ]; then
    say "rustup $RUSTUP_VERSION, toolchain $RUST_TOOLCHAIN"
    tmp="$(mktemp -d)"
    curl -fsSLo "$tmp/rustup-init" "https://static.rust-lang.org/rustup/archive/$RUSTUP_VERSION/aarch64-apple-darwin/rustup-init"
    echo "$RUSTUP_INIT_SHA256  $tmp/rustup-init" | shasum -a 256 -c - >/dev/null
    chmod +x "$tmp/rustup-init"
    "$tmp/rustup-init" -y --no-modify-path --profile minimal --default-toolchain "$RUST_TOOLCHAIN" >/dev/null
    rm -rf "$tmp"
fi
"$CARGO_HOME/bin/rustup" toolchain list | grep -q "^$RUST_TOOLCHAIN" \
    || "$CARGO_HOME/bin/rustup" toolchain install "$RUST_TOOLCHAIN" --profile minimal

cat > "$TOOLS/env.sh" <<EOF
# Written by selfhost/happy-agent/darwin-tools.sh; sourced by the Happy Agent build.
export RUSTUP_HOME="$RUSTUP_HOME" CARGO_HOME="$CARGO_HOME"
export COREPACK_HOME="$COREPACK_HOME" COREPACK_ENABLE_DOWNLOAD_PROMPT=0
export PATH="$TOOLS/bin:$NODE_BIN:$CMAKE_BIN:$HOME/.bun/bin:$CARGO_HOME/bin:/usr/bin:/bin:/usr/sbin:/sbin"
EOF
. "$TOOLS/env.sh"
say "ready: node $(node -v), pnpm $(pnpm -v), bun $(bun --version), $(rustc +$RUST_TOOLCHAIN --version), cmake $(cmake --version | head -1 | awk '{print $3}')"
