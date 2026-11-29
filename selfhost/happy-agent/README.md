# Happy Agent (build and prep-ml container)

## Building the binary

The agent is built from this repository's `packages/happy-agent` (copied from
slopus/happy-agent v0.4.113, see its `UPSTREAM.md`); `VERSION` here is the
single version string. From `selfhost/`:

- `make agent-build TARGET=linux-x64`: in the `happy-agent-build` container
  (`Dockerfile.build`: ubuntu 24.04, Node 24, pnpm 10.28.1, Bun 1.4.4, Rust
  1.95.0), caches in `~/.cache/happy-agent-build`.
- `make agent-build TARGET=darwin-arm64`: natively on prep-air, with a
  user-space toolchain (`darwin-tools.sh`), ad-hoc signed with upstream's
  entitlements and copied back.
- `make agent-build-all`: both.

The binaries land in `packages/happy-agent/packages/happy-agent/dist/bin/`.
A build is skipped while its `.stamp` matches the source and recipe hash
(`AGENT_REBUILD=1` rebuilds); every run checks `--version` against `VERSION`.
The Mac installer (`../cli-service/install-happy-agent-daemon.command`)
installs the darwin-arm64 binary built here.

## The prep-ml container

The upstream Happy Agent daemon on prep-ml runs in the `happy-agent` Docker
container. Its bundled native addon needs glibc >= 2.38 and the host has 2.35,
so the binary (`/home/prep/opt/happy-agent/happy-agent-linux-x64`) is
bind-mounted into an Ubuntu 24.04 runtime image.

- `Dockerfile`: the runtime image (`happy-agent-runtime:<agent version>`).
  Build it with `docker build -t happy-agent-runtime:0.4.113 .` from this folder.
- `run-container.sh`: recreates the container. It copies the environment
  from the running container, then stops it and renames it to
  `happy-agent-old-<timestamp>`; nothing is removed. It ends with a
  bubblewrap check that prints `sandbox OK`.

The container runs with seccomp, AppArmor and the masked /proc paths turned
off (`--security-opt seccomp=unconfined apparmor=unconfined
systempaths=unconfined`). Without them bubblewrap, the agent's command
sandbox, fails with "user namespaces unavailable".

The live copies are in `/home/prep/opt/happy-agent/` (`run-container.sh`,
`image/Dockerfile`); keep them in step with these.

Reload the agent's config without recreating the container:

    docker exec -u 1000 -e HAPPY_HOME_DIR=/home/prep/.local/share/happy-agent/.happy \
      happy-agent /home/prep/opt/happy-agent/happy-agent-linux-x64 reload
