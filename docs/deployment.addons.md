# Deployment: our additions

Our notes on `docs/deployment.md`. Upstream's file is kept as upstream wrote
it; where the two differ for our server (`packages/happy-server` as built in
this checkout), this file wins.

## Runtime overview (differences)

- **Cache:** Redis (optional; only pinged at startup when `REDIS_URL` is set).
- **Object storage:** S3-compatible storage (optional; MinIO works). Without
  `S3_HOST` the server stores files on local disk.

## Services

1. **Postgres** (required)
   - Required for all persisted data.
   - Configure via `DATABASE_URL`.
   - Standalone mode (`sources/standalone.ts`) uses embedded PGlite instead and
     needs no Postgres.

2. **Redis** (optional)
   - `sources/main.ts` connects and calls `redis.ping()` only when `REDIS_URL`
     is set; otherwise Redis is skipped entirely.
   - Managed by this repo for prod: `packages/happy-server/deploy/happy-redis.yaml`
     (StatefulSet + redis-exporter sidecar).

3. **S3-compatible storage** (optional)
   - Used for avatars and other uploaded assets when `S3_HOST` is set.
   - Configure via `S3_HOST`, `S3_PORT`, `S3_ACCESS_KEY`, `S3_SECRET_KEY`,
     `S3_BUCKET`, `S3_PUBLIC_URL`, `S3_USE_SSL`, `S3_REGION`.
   - If `S3_HOST` is unset (`sources/storage/files.ts`), the server falls back
     to local filesystem storage under `$DATA_DIR/files/` (default
     `./data/files/`) and serves it at `/files/*`, building links from
     `PUBLIC_URL`.
   - In prod, the S3-compatible service behind `S3_PUBLIC_URL` is provisioned
     by external infrastructure; credentials come from Vault via
     ExternalSecret (`/handy-files`).
   - For local k8s dev, a MinIO pod is deployed via
     `deploy/overlays/local/minio.yaml`.

## Environment variables (differences)

**Required** is only:
- `DATABASE_URL`: Postgres connection string.
- `HANDY_MASTER_SECRET`: master key for auth tokens and server-side encryption.

`REDIS_URL` and the `S3_*` settings move from required to optional.

**Common** (in addition to upstream's list):
- `PUBLIC_URL`: public base URL, used for local-storage file links.
- `DATA_DIR`: local data directory (default `./data`); files live in
  `$DATA_DIR/files`.
- `HAPPY_STATIC_DIR`: directory with a built webapp (`index.html`) to serve at `/`.
- `HAPPY_INJECT_HTML_CONFIG`: JSON exposed to the served webapp as
  `window.__HAPPY_CONFIG__`.
- `REDIS_URL`: optional Redis connection string.
- `S3_HOST`, `S3_ACCESS_KEY`, `S3_SECRET_KEY`, `S3_BUCKET`, `S3_PUBLIC_URL`:
  optional object storage config (local disk when unset).

Our self-hosted server's own notes are in `selfhost/README.md`.
