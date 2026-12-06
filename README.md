# xq-db

Owns Neon database provisioning guards, Flyway migrations, and the migrated Postgres test image for Experience Quality services. Services keep only runtime data-access code.

## Neon (production)

| Fact | Value |
|------|-------|
| Project | `xq` |
| Branch | `production` |
| Database (active) | `xq` |
| Schemas | `routine`, `exercise` |
| Postgres | **18.7** (`PostgreSQL 18.7 (84da7d8) on aarch64-unknown-linux-gnu`) |
| Migrator roles | `routine_migrator`, `exercise_migrator` |
| App roles | `routine_app`, `exercise_app` |

Production database is **`xq` only**. Legacy database `fitness` and old broad roles were dropped in Step 5.1 (`xq-db#3`) after both services cut over and passed Deployment Smoke Tests.

### Endpoints

- **Direct** (non-pooled): Flyway / guards / `Migrate prod` workflow only. Host must not contain `-pooler`.
- **Pooled**: service runtime datasources on Render (`routine_app` / `exercise_app`).

App roles have `search_path` pinned (`routine_app` → `routine`, `exercise_app` → `exercise`) because Neon’s pooled endpoint uses PgBouncer transaction mode.

## Versions

Single pin file: [`versions.env`](versions.env).

```
PG_VERSION=18.7
FLYWAY_VERSION=13.13.0
JOOQ_VERSION=3.21.10
```

CI and scripts resolve `postgres:$PG_VERSION-bookworm` → `postgres:18.7-bookworm`.  
Gradle client modules read `JOOQ_VERSION` for the Open Source jOOQ dependency (see [`docs/jooq-client-codegen.md`](docs/jooq-client-codegen.md)).

## Layout

| Path | Role |
|------|------|
| `client/{routine,exercise}-jooq/` | jOOQ client modules (`com.xq:xq-db-*-jooq`); codegen from throwaway migrated DB |
| `docs/jooq-client-codegen.md` | Design: semver jars + embedded image/min-schema pins (README has consume steps) |
| `guard/*.sql` | Idempotent schema ownership, DML grants, Flyway-history SELECT for app roles |
| `flyway/*.toml` | Per-schema Flyway config (`createSchemas = false`) |
| `migrations/{routine,exercise}/` | Versioned table migrations (`V1` for both schemas) |
| `image/Dockerfile` | TEST-ONLY migrated Postgres image (`POSTGRES_DB=xq`) |
| `image/initdb/00-roles.sql` | Test-only roles/grants (`*_test` passwords) |
| `image/initdb/10-xq.sql` | Generated pg_dump (gitignored); baked into the image in CI |
| `scripts/lint-migrations.sh` | Naming + forbidden DDL lint |
| `scripts/build-db.sh` | Throwaway Postgres 18.7: roles → guard → Flyway → privilege checks |
| `scripts/codegen-jooq.sh` | After build-db: jOOQ codegen for both schemas + embed `xq-db.properties` into jars |
| `scripts/publish-jooq-clients.sh` | After build-db: codegen + publish `com.xq:xq-db-*-jooq` with explicit semver (`--local` for Maven local) |
| `scripts/publish-image.sh` | Build/smoke-test (and optionally push) GHCR tags `18.7-<sha>` + `18.7-latest` |
| `scripts/migrate-prod.sh` | Guard → Flyway against Neon `xq` on the **direct** endpoint |

Migrations must never create/drop/alter schemas, extensions, roles, or databases, and must never `GRANT`/`REVOKE` (lint enforces). Guards own that. Integer versions only (`V1`, `V2`, …). Flyway `clean` stays disabled.

## Local verify

```bash
bash scripts/lint-migrations.sh
bash scripts/build-db.sh          # expect: exercise/routine version: 1, then xq database verified
docker exec xq-db-ci pg_dump -U postgres -d xq --schema=routine --schema=exercise > image/initdb/10-xq.sql
bash scripts/publish-image.sh local   # smoke-test only; no push
docker rm -f xq-db-ci
```

### jOOQ client codegen

Requires a migrated throwaway DB from `scripts/build-db.sh` (container `xq-db-ci`, `jdbc:postgresql://localhost:5432/xq`, user `postgres` / password `ci`). Generated Java and embedded pins are **not** committed:

- Sources: `client/*/build/generated-sources/jooq`
- Pins: `client/*/build/generated-resources/xq-db.properties` (also on each jar classpath)

Each jar embeds:

```properties
xq.db.schema=<routine|exercise>
xq.db.min.schema.version=<max applied Flyway version for that schema>
xq.db.postgres.image=ghcr.io/experiencequality/xq-db-postgres:18.7-<git-sha>
xq.db.postgres.image.latest=ghcr.io/experiencequality/xq-db-postgres:18.7-latest
```

Image SHA defaults to `git rev-parse HEAD` (full), matching `publish-image.sh` / `GITHUB_SHA`. Override with `XQ_DB_GIT_SHA` or `-PxqDbGitSha=...`.

```bash
bash scripts/build-db.sh
bash scripts/codegen-jooq.sh
# equivalent: ./gradlew codegenJooq
# optional JDBC overrides: -PxqJooqUrl=... -PxqJooqUser=... -PxqJooqPassword=...
docker rm -f xq-db-ci
```

### Publish jOOQ clients (GitHub Packages)

Coordinates: `com.xq:xq-db-routine-jooq` / `com.xq:xq-db-exercise-jooq` at  
`https://maven.pkg.github.com/ExperienceQuality/xq-db`.

**Version is always an explicit semver** (no Maven `latest`, no git SHA as the Maven version). First cut is **manual**: Actions → **Publish jOOQ clients** on `main` with required `version` (optional `dry_run` → `publishToMavenLocal` only). Image publish after CI remains separate and automatic; run client publish from the same `main` commit when consumers need a new jar. Both schemas share one version input for now (independent per-schema versions are a later option). Label-driven bumps are F4.

Local:

```bash
bash scripts/build-db.sh
bash scripts/publish-jooq-clients.sh 1.0.0 --local   # ~/.m2 only
# Real Packages publish (needs GITHUB_ACTOR + GITHUB_TOKEN with packages:write):
# bash scripts/publish-jooq-clients.sh 1.0.0
docker rm -f xq-db-ci
```

Embedded `xq-db.properties` in each jar must match that build’s image SHA (`GITHUB_SHA` / `XQ_DB_GIT_SHA`) and Flyway max version for the schema.

## Consume jOOQ clients

One dependency bump pulls generated tables/records **and** the embedded image / min-schema pins. Deep design: [`docs/jooq-client-codegen.md`](docs/jooq-client-codegen.md).

Coordinates: `com.xq:xq-db-routine-jooq` / `com.xq:xq-db-exercise-jooq`  
Registry: `https://maven.pkg.github.com/ExperienceQuality/xq-db`

Pin an **exact semver**. Do not use Maven/Gradle floating versions (`latest`, `1.+`, `SNAPSHOT`).

```gradle
repositories {
    mavenCentral()
    maven {
        url = uri('https://maven.pkg.github.com/ExperienceQuality/xq-db')
        credentials {
            username = providers.environmentVariable('GITHUB_ACTOR').orNull
            password = providers.environmentVariable('GITHUB_TOKEN').orNull
        }
    }
}

dependencies {
    implementation 'com.xq:xq-db-routine-jooq:1.0.0'   // or xq-db-exercise-jooq
}
```

Same credential pattern as [jvm-test-kit](https://github.com/ExperienceQuality/jvm-test-kit): supply `GITHUB_ACTOR` + `GITHUB_TOKEN` at runtime (`packages: read` in CI). Do not commit tokens or fall back to `mavenLocal()` in production builds.

### Embedded pins

Each jar ships classpath-root `xq-db.properties`:

| Property | Purpose |
|----------|---------|
| `xq.db.schema` | Schema name (`routine` / `exercise`) |
| `xq.db.min.schema.version` | Floor for `SchemaVersionGuard` (Flyway max at publish) |
| `xq.db.postgres.image` | Immutable SHA tag — use in **CI / reproducible tests** |
| `xq.db.postgres.image.latest` | Floating `18.7-latest` — **local/dev only** |

Load with `@PropertySource("classpath:xq-db.properties")` (jar on the classpath). Prefer the jar file over a hand-copied service `src/main/resources/xq-db.properties` once the dependency is adopted, so bumping the client updates pins together. Wire `SchemaVersionGuard` / Testcontainers to `xq.db.min.schema.version` and `xq.db.postgres.image` (override to `.latest` only for local convenience).

## Test image (GHCR)

Dual tags on each publish:

| Tag | Meaning |
|-----|---------|
| `ghcr.io/experiencequality/xq-db-postgres:18.7-<git-sha>` | Immutable pin (cutovers / F2) |
| `ghcr.io/experiencequality/xq-db-postgres:18.7-latest` | Floating tip of the 18.7 line |

- TEST ONLY — fixed passwords `<role>_test`; never deploy to prod.
- Database name `xq`. Start with `-e POSTGRES_PASSWORD=<anything>`.
- Prefer the SHA + min-schema pins embedded in `com.xq:xq-db-*-jooq` (see [Consume jOOQ clients](#consume-jooq-clients)). Until a service adopts the jar, keep pins in `src/main/resources/xq-db.properties`. Use `18.7-latest` only when a floating tip is intentional.
- Local pull: `docker login ghcr.io` with a PAT that has `read:packages`.

Published automatically after CI succeeds on `main` (`Publish image` workflow), or via `workflow_dispatch` on `main`.

## Migrate prod

1. Actions → **Migrate prod**
2. Target: `exercise` / `routine` / `both`
3. Confirm: type exactly `migrate xq`
4. Approve the `production` environment

Order per schema: guard → Flyway info → migrate → guard → validate → info. Script rejects `*-pooler*` hosts. Never edit an applied migration; every change is a new `V<n+1>` that stays backward compatible with deployed services.

## Release flow

1. PR → CI (`Guard and migrations`) on throwaway Postgres 18.7  
2. Merge to `main` → **Publish image** pushes `…:18.7-<sha>` and `…:18.7-latest`  
3. When a new client jar is needed: **Actions → Publish jOOQ clients** on `main` with explicit semver (embeds that commit’s image SHA + Flyway max)  
4. Services bump `com.xq:xq-db-*-jooq` (see [Consume jOOQ clients](#consume-jooq-clients))  
5. David runs **Actions → Migrate prod** against Neon `xq` (direct endpoint)

## Expand / contract

- **expand** (`expand` label): additive, backward-compatible with the service version currently deployed.  
- **contract** (`contract` label): removals only after no deployed service uses the old shape.  
- Cross-repo DB work uses `db-change`.

## GitHub `production` environment

Used by the **Migrate prod** workflow. Secrets (direct Neon endpoint; never commit values):

| Secret | Purpose |
|--------|---------|
| `NEON_DIRECT_HOST` | Neon direct host for database `xq` (reject `*-pooler*`) |
| `ROUTINE_MIGRATOR_PASSWORD` | Password for `routine_migrator` |
| `EXERCISE_MIGRATOR_PASSWORD` | Password for `exercise_migrator` |

CI never talks to Neon. No Neon secrets outside the `production` environment.
