# Happy Agent (addons): build the agent binary from packages/happy-agent, the source copied
# from slopus/happy-agent v0.4.113 (packages/happy-agent/UPSTREAM.md). Included from
# selfhost/Makefile. The work is in happy-agent/agent-build.sh; the version is the one line in
# happy-agent/VERSION.
#
#   make agent-build TARGET=linux-x64     build in the happy-agent-build container on this host
#                                         (happy-agent/Dockerfile.build: ubuntu 24.04, Node 24,
#                                         pnpm 10.28.1, Bun 1.4.4, Rust 1.95.0); caches in
#                                         ~/.cache/happy-agent-build
#   make agent-build TARGET=darwin-arm64  build natively on AGENT_DARWIN_HOST (prep-air), with a
#                                         user-space toolchain (happy-agent/darwin-tools.sh),
#                                         ad-hoc signed, copied back here
#   make agent-build-all                  both, linux-x64 first
#
# Output: packages/happy-agent/packages/happy-agent/dist/bin/happy-agent-<target>. A build is
# skipped while the binary's stamp matches the hash of the tracked package files, VERSION and
# the build recipe (AGENT_REBUILD=1 rebuilds). Every run checks that the binary's --version
# prints "Happy Agent <VERSION>". CARGO_BUILD_JOBS defaults to the build host's CPU count.
AGENT_BUILD_SH := $(abspath $(dir $(lastword $(MAKEFILE_LIST))))/agent-build.sh
AGENT_TARGET = $(or $(TARGET),linux-x64)
AGENT_TARGETS := linux-x64 darwin-arm64

.PHONY: agent-build agent-build-all

agent-build:
	@$(if $(filter $(AGENT_TARGET),$(AGENT_TARGETS)),,echo "agent-build: TARGET must be one of: $(AGENT_TARGETS)" >&2; exit 2;) \
	"$(AGENT_BUILD_SH)" "$(AGENT_TARGET)"

agent-build-all:
	@for t in $(AGENT_TARGETS); do "$(AGENT_BUILD_SH)" "$$t" || exit 1; done
