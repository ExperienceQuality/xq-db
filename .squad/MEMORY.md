# Squad Memory

This file holds canonical, human-readable knowledge for the repository. Update it during memory maintenance when durable conventions, architecture, or decisions are discovered.

## Repository map

- `versions.env` — single pin: `PG_VERSION=18.7`, `FLYWAY_VERSION=13.13.0`, `JOOQ_VERSION=3.21.10`
- `guard/{routine,exercise}.sql` — idempotent schema + grants; must run as matching `*_migrator`
- `flyway/{routine,exercise}.toml` — per-schema Flyway 13 TOML (`schemas` under `[environments.default]`)
- `migrations/{routine,exercise}/` — V1 table SQL only; no schema/extension/role/grant DDL
- `image/Dockerfile` — TEST-ONLY GHCR image `ghcr.io/experiencequality/xq-db-postgres:18.7-<sha>`
- `image/initdb/00-roles.sql` — test-only roles (`*_test` passwords); `10-xq.sql` gitignored dump from CI
- `scripts/lint-migrations.sh` — naming + forbidden DDL
- `scripts/build-db.sh` — throwaway `postgres:18.7-bookworm` + Flyway verify on localhost:5432
- `scripts/codegen-jooq.sh` — after build-db: Gradle `codegenJooq` for both schemas + embed `xq-db.properties` into jars
- `scripts/publish-jooq-clients.sh` — after build-db: explicit semver → Gradle `publish` / `publishToMavenLocal` (`-PxqDbClientVersion`); verifies jar pins match SHA
- `scripts/publish-image.sh` — build/smoke (optional `--push`) after `10-xq.sql` exists; tags `$PG_VERSION-<sha>` + `$PG_VERSION-latest`
- `scripts/migrate-prod.sh` — guard → Flyway on Neon direct host (rejects `-pooler`)
- `.github/workflows/ci.yml` — PR/main CI; never talks to Neon
- `.github/workflows/publish-image.yml` — after CI on `main` (or dispatch)
- `.github/workflows/publish-jooq-clients.yml` — `workflow_dispatch` on `main` with required semver (+ optional dry_run); `packages: write`
- `.github/workflows/migrate-prod.yml` — `workflow_dispatch` + `production` env + confirm `migrate xq`

## Conventions

- Pin Postgres image as `postgres:$PG_VERSION-bookworm` (not bare major).
- Flyway OSS 13: put `schemas` under `[environments.default]`; keep `defaultSchema` / `createSchemas` / `table` under `[flyway]`. Connection via `FLYWAY_URL` / `FLYWAY_USER` / `FLYWAY_PASSWORD`.
- Guards run before and after Flyway. App roles get DML + SELECT on `flyway_schema_history` only (no INSERT/UPDATE/DELETE on history).
- Integer migration versions only: `V<n>__snake_case.sql`.
- Labels: `db-change`, `expand`, `contract`.

## Architecture

- Neon project `xq`, branch `production`, active DB `xq`, schemas `routine` + `exercise`.
- Roles: `routine_migrator`, `exercise_migrator`, `routine_app`, `exercise_app`. Legacy DB `fitness` and old broad roles dropped in Step 5.1 (`xq-db#3`).
- Direct Neon endpoint for migrators; pooled for service app roles.
- GitHub `production` environment secrets (values not in repo): `NEON_DIRECT_HOST`, `ROUTINE_MIGRATOR_PASSWORD`, `EXERCISE_MIGRATOR_PASSWORD`.
- **jOOQ clients (design + scaffold + codegen + embed + publish + consume docs):** `docs/jooq-client-codegen.md`; README **Consume jOOQ clients**. Gradle modules `client/{routine,exercise}-jooq` (`com.xq:xq-db-*-jooq`), convention plugin `xq.jooq-client` + `org.jooq.jooq-codegen-gradle`, pin `JOOQ_VERSION` in `versions.env` (currently `3.21.10`). Codegen introspects throwaway DB from `scripts/build-db.sh` (`localhost:5432/xq`, `postgres`/`ci`); packages `com.xq.db.{routine,exercise}`; excludes `flyway_schema_history`; forcedTypes UUID/OFFSETDATETIME/DECIMAL. `writeXqDbProperties` + root `codegenJooq` / `scripts/codegen-jooq.sh` embed classpath `xq-db.properties` (schema, min Flyway version, `$PG_VERSION-<full-sha>` + `$PG_VERSION-latest` image tags) under `build/generated-resources` (gitignored). **Publish:** Actions **Publish jOOQ clients** (`workflow_dispatch` on `main`, required semver, optional dry_run) → `scripts/publish-jooq-clients.sh` → GitHub Packages (`GITHUB_ACTOR`/`GITHUB_TOKEN`, `packages: write`). Maven version is consumer semver (`-PxqDbClientVersion`); image SHA stays in properties only. No Maven floating versions / SNAPSHOT publish. Image publish remains automatic after CI; client publish is manual (F4 may automate). **Consume:** exact semver dep + GH Packages credentials (`GITHUB_ACTOR`/`GITHUB_TOKEN`, `packages: read`); CI uses `xq.db.postgres.image`, local may use `.latest`; `@PropertySource` / `SchemaVersionGuard` load jar pins. Services keep query logic; no generated DAOs.

## Testing strategy

- Local/CI: `bash scripts/lint-migrations.sh` then `bash scripts/build-db.sh` → `exercise/routine version: 1` then `xq database verified`.
- Image smoke: dump schemas → `bash scripts/publish-image.sh local` → both schema versions ≥ 1.
- Privilege asserts in `build-db.sh`: no cross-schema USAGE, no CREATE for app roles, history SELECT yes / INSERT no.
- Exercise V1 must stay byte-identical to `xq-svc-exercice` service migration (Flyway checksum).

## Lessons

- Spec draft put `schemas` under `[flyway]`; Flyway 13.13.0 rejects that (`Unknown: 'flyway.schemas'`). Use environments namespace instead.
