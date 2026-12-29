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
| `client/{routine,exercise,portfolio}-jooq/` | Test-only jOOQ client modules (`com.xq:xq-db-*-jooq`); codegen from throwaway migrated DB |
| `client/portfolio-kysely/` | Runtime + test Kysely client (`@experiencequality/xq-db-portfolio-kysely`); codegen from throwaway migrated DB |
| `client/portfolio-sqlalchemy/` | Runtime + test SQLAlchemy client (`xq-db-portfolio-sqlalchemy` / `xq_db_portfolio_sqlalchemy`); codegen from throwaway migrated DB |
| `docs/how_to_use.md` | Test-only consumer guide for jOOQ client jars (test deps, pins, typed assertions) |
| `docs/how_to_use_kysely.md` | TypeScript consumer guide for Kysely clients (install, `createPortfolioDb`, SQLSTATEs) |
| `docs/how_to_use_sqlalchemy.md` | Python consumer guide for SQLAlchemy client (GitHub Release wheel, sync/async, SQLSTATEs) |
| `docs/adr/0001-ts-db-client-kysely.md` | ADR: TypeScript DB client stack (Kysely + kysely-codegen) |
| `docs/adr/0002-python-db-client-sqlalchemy.md` | ADR: Python DB client stack (SQLAlchemy + sqlacodegen) |
| `docs/jooq-client-codegen.md` | Design: semver jars + embedded image/min-schema pins |
| `guard/*.sql` | Idempotent schema ownership, DML grants, Flyway-history SELECT for app roles |
| `flyway/*.toml` | Per-schema Flyway config (`createSchemas = false`) |
| `migrations/{routine,exercise,portfolio}/` | Versioned table migrations (`V1` per schema) |
| `image/Dockerfile` | TEST-ONLY migrated Postgres image (`POSTGRES_DB=xq`) |
| `image/initdb/00-roles.sql` | Test-only roles/grants (`*_test` passwords) |
| `image/initdb/10-xq.sql` | Generated pg_dump (gitignored); baked into the image in CI |
| `scripts/lint-migrations.sh` | Naming + forbidden DDL lint |
| `scripts/build-db.sh` | Throwaway Postgres 18.7: roles → guard → Flyway → privilege checks |
| `scripts/codegen-jooq.sh` | After build-db: jOOQ codegen for routine/exercise/portfolio + embed `xq-db.properties` into jars |
| `scripts/codegen-kysely.sh` | After build-db: kysely-codegen for portfolio + embed `xqDbPins` into the TS package build |
| `scripts/codegen-sqlalchemy.sh` | After build-db: sqlacodegen for portfolio into `client/portfolio-sqlalchemy` |
| `pyproject.toml` | uv workspace root + `ci-publish` console script for Python client GitHub Releases |
| `scripts/publish-jooq-clients.sh` | After build-db: codegen + publish one `com.xq:xq-db-<schema>-jooq` (`<schema> <semver>`; `--local` for Maven local) |
| `scripts/publish-ts-clients.sh` | After build-db: codegen + publish one `@experiencequality/xq-db-<schema>-kysely` (`<schema> <semver>`; `--dry-run` for pack only) |
| `scripts/publish-image.sh` | Build/smoke-test (and optionally push) GHCR tags `18.7-<sha>` + `18.7-latest` |
| `scripts/migrate-prod.sh` | Guard → Flyway against Neon `xq` on the **direct** endpoint |

Migrations must never create/drop/alter schemas, extensions, roles, or databases, and must never `GRANT`/`REVOKE` (lint enforces). Guards own that. Integer versions only (`V1`, `V2`, …). Flyway `clean` stays disabled.

## Local verify

```bash
bash scripts/lint-migrations.sh
bash scripts/build-db.sh          # expect: exercise/routine/portfolio version: 1, then xq database verified
docker exec xq-db-ci pg_dump -U postgres -d xq --schema=routine --schema=exercise --schema=portfolio > image/initdb/10-xq.sql
bash scripts/publish-image.sh local   # smoke-test only; no push
docker rm -f xq-db-ci
```

### jOOQ client codegen

Requires a migrated throwaway DB from `scripts/build-db.sh` (container `xq-db-ci`, `jdbc:postgresql://localhost:5432/xq`, user `postgres` / password `ci`). Generated Java and embedded pins are **not** committed:

- Sources: `client/*/build/generated-sources/jooq`
- Pins: `client/*/build/generated-resources/xq-db.properties` (also on each jar classpath)

Each jar embeds:

```properties
xq.db.schema=<routine|exercise|portfolio>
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

Coordinates: `com.xq:xq-db-routine-jooq`, `com.xq:xq-db-exercise-jooq`, and `com.xq:xq-db-portfolio-jooq` at  
`https://maven.pkg.github.com/ExperienceQuality/xq-db`.

**Version is always an explicit semver** (no Maven `latest`, no git SHA as the Maven version). First cut is **manual**: Actions → **Publish jOOQ clients** on `main` with required `schema` and `version` (optional `dry_run` → `publishToMavenLocal` only). Each schema has its own semver; publish `routine`, `exercise`, and `portfolio` independently. Image publish after CI remains separate and automatic; run client publish from the same `main` commit when consumers need a new jar.

Local:

```bash
bash scripts/build-db.sh
bash scripts/publish-jooq-clients.sh portfolio 1.0.0 --local   # ~/.m2 only
# Real Packages publish (needs GITHUB_ACTOR + GITHUB_TOKEN with packages:write):
# bash scripts/publish-jooq-clients.sh portfolio 1.0.0
docker rm -f xq-db-ci
```

Embedded `xq-db.properties` in each jar must match that build’s image SHA (`GITHUB_SHA` / `XQ_DB_GIT_SHA`) and Flyway max version for the schema.

### Publish TypeScript clients (GitHub Packages)

Package: `@experiencequality/xq-db-portfolio-kysely` at `https://npm.pkg.github.com` (scope `@experiencequality`).

**Version is always an explicit semver.** Manual only: Actions → **Publish TS clients** on `main` with `schema` = `portfolio`, `version`, and `dry_run` (default **true** → `npm publish --dry-run`). Each schema has its own semver. Run from the same `main` commit as the GHCR image consumers need. See [`docs/how_to_use_kysely.md`](docs/how_to_use_kysely.md).

Local:

```bash
bash scripts/build-db.sh
bash scripts/publish-ts-clients.sh portfolio 1.0.0 --dry-run
# Real publish (needs NODE_AUTH_TOKEN with packages:write):
# bash scripts/publish-ts-clients.sh portfolio 1.0.0
docker rm -f xq-db-ci
```

Embedded `xqDbPins` must match that build’s image SHA and Flyway max version for `portfolio`.

### Publish Python clients (GitHub Releases)

Package: `xq-db-portfolio-sqlalchemy` (import `xq_db_portfolio_sqlalchemy`) on GitHub Releases for `ExperienceQuality/xq-db`.

**Version is the static `project.version` in `client/portfolio-sqlalchemy/pyproject.toml`** (currently **1.0.0**). Manual only: Actions → **Publish Python clients** on `main` (no inputs). The org reusable workflow creates release tag `xq-db-portfolio-sqlalchemy-v{version}` with wheel and sdist when that tag does not exist yet; re-runs skip. Approved for **runtime services and tests** where `portfolio` is deployed.

First release tag after merge: **`xq-db-portfolio-sqlalchemy-v1.0.0`** (David runs publish when consumers need the wheel).

Local build (same contract as CI publish):

```bash
uv sync --frozen
cd client/portfolio-sqlalchemy
uv run --frozen ci-publish
ls dist/
```

See [`docs/how_to_use_sqlalchemy.md`](docs/how_to_use_sqlalchemy.md).

## Consume jOOQ clients (test-only)

jOOQ jars are **test-only** (`testImplementation`). They are not a runtime dependency. Production data access is Spring `JdbcClient` (`xq-svc-routine`, `xq-svc-exercice`) or Spring Data JPA (`xq-svc-portfolio`).

See **[`docs/how_to_use.md`](docs/how_to_use.md)** — test dependency, GH Packages credentials, Testcontainers pins, and a test-only typed-query sketch. Design background: [`docs/jooq-client-codegen.md`](docs/jooq-client-codegen.md).

## Consume TypeScript clients (Kysely)

`@experiencequality/xq-db-portfolio-kysely` is **runtime-approved where `portfolio` is deployed** (and in tests). Peers: `kysely`, `pg`; you own the pool. Unlike jOOQ jars, this package is intended for service runtime code where the schema exists.

See **[`docs/how_to_use_kysely.md`](docs/how_to_use_kysely.md)** — npm install, `createPortfolioDb(pool)`, type rules (`numeric` as `string`), and SQLSTATE `55000` / `XQ001`. Design: [`docs/adr/0001-ts-db-client-kysely.md`](docs/adr/0001-ts-db-client-kysely.md).

## Consume Python clients (SQLAlchemy)

`xq-db-portfolio-sqlalchemy` is **runtime-approved where `portfolio` is deployed** (and in tests). Dependencies: SQLAlchemy 2.1+ and psycopg 3; you own the engine or pool.

See **[`docs/how_to_use_sqlalchemy.md`](docs/how_to_use_sqlalchemy.md)** — install from the GitHub Release wheel, sync and async sessions, omit `signed_units` on insert (`428C9`), `decimal.localcontext(prec=38)`, and SQLSTATE `55000` / `XQ001` / `23514` via `get_sqlstate`. Design: [`docs/adr/0002-python-db-client-sqlalchemy.md`](docs/adr/0002-python-db-client-sqlalchemy.md).

## Test image (GHCR)

**TEST ONLY — never production.** There is **no shared Neon nonprod branch**; local dev and automated tests use this published image (or the throwaway DB from `scripts/build-db.sh` in xq-db CI).

Dual tags on each publish:

| Tag | Meaning |
|-----|---------|
| `ghcr.io/experiencequality/xq-db-postgres:18.7-<git-sha>` | Immutable pin — use in **CI / reproducible tests** |
| `ghcr.io/experiencequality/xq-db-postgres:18.7-latest` | Floating tip — **local convenience only** |

Published automatically after CI succeeds on `main` (`Publish image` workflow), or via `workflow_dispatch` on `main`. Pull: `docker login ghcr.io` with a PAT that has `read:packages`.

### Connection settings

Values below match `image/Dockerfile` (`POSTGRES_DB=xq`) and `image/initdb/00-roles.sql`. The image listens on the Postgres default port **5432** (not overridden in the Dockerfile).

| Setting | Value |
|---------|--------|
| Database | `xq` |
| Host (local Docker) | `localhost` |
| Port | `5432` |
| JDBC URL template | `jdbc:postgresql://localhost:5432/xq` |
| Superuser | `postgres` — password is whatever you pass as `POSTGRES_PASSWORD` at `docker run` |
| Schema for app code | Connect as `<schema>_app`; the role’s `search_path` is set to that schema (no extra URL params required) |

| Role | Password | `search_path` | Typical use |
|------|----------|---------------|-------------|
| `postgres` | your `POSTGRES_PASSWORD` | (default) | Break-glass / debugging only |
| `routine_app` | `routine_app_test` | `routine` | Service tests against routine |
| `routine_migrator` | `routine_migrator_test` | (default) | Flyway against routine (xq-db scripts) |
| `exercise_app` | `exercise_app_test` | `exercise` | Service tests against exercise |
| `exercise_migrator` | `exercise_migrator_test` | (default) | Flyway against exercise (xq-db scripts) |
| `portfolio_app` | `portfolio_app_test` | `portfolio` | Service tests against portfolio |
| `portfolio_migrator` | `portfolio_migrator_test` | (default) | Flyway against portfolio (xq-db scripts) |

`portfolio_app` has `SELECT`, `INSERT`, `UPDATE`, and `DELETE` on portfolio tables (including `portfolio.asset`). History-style tables (`unit_transaction`, `asset_price`, `fx_rate`) are **append-only**: triggers reject `UPDATE`, `DELETE`, and `TRUNCATE` even when grants would allow them.

### Local smoke (portfolio)

Stop anything else on host port 5432, then:

```bash
docker pull ghcr.io/experiencequality/xq-db-postgres:18.7-latest

docker run --rm -d --name xq-db-dev \
  -p 5432:5432 \
  -e POSTGRES_PASSWORD=local-dev \
  ghcr.io/experiencequality/xq-db-postgres:18.7-latest

# wait until Postgres accepts connections, then (host psql):
PGPASSWORD=portfolio_app_test psql -h localhost -U portfolio_app -d xq \
  -c 'select * from portfolio.asset'

# same check without a host psql client:
docker exec -e PGPASSWORD=portfolio_app_test xq-db-dev \
  psql -h 127.0.0.1 -U portfolio_app -d xq -c 'select * from portfolio.asset'

docker rm -f xq-db-dev
```

Repeat with `ghcr.io/experiencequality/xq-db-postgres:18.7-<git-sha>` (pin from `xq.db.postgres.image` in a jOOQ test jar) for the immutable tag path.

Testcontainers and jar-driven image pins: [`docs/how_to_use.md`](docs/how_to_use.md). Until tests take the jar, you can keep pins in `src/test/resources/xq-db.properties`.

## Migrate prod

1. Actions → **Migrate prod**
2. Target: `exercise` / `routine` / `both`
3. Confirm: type exactly `migrate xq`
4. Approve the `production` environment

Order per schema: guard → Flyway info → migrate → guard → validate → info. Script rejects `*-pooler*` hosts. Never edit an applied migration; every change is a new `V<n+1>` that stays backward compatible with deployed services.

## Release flow

1. PR → CI (`Guard and migrations`) on throwaway Postgres 18.7  
2. Merge to `main` → **Publish image** pushes `…:18.7-<sha>` and `…:18.7-latest`  
3. When a new jOOQ jar is needed: **Actions → Publish jOOQ clients** on `main` with `schema` + explicit semver (embeds that commit’s image SHA + Flyway max for that schema only)  
4. When a new TypeScript client is needed: **Actions → Publish TS clients** on `main` with `schema` + explicit semver (`dry_run` first)  
5. When a new Python client is needed: **Actions → Publish Python clients** on `main` (bumps `project.version` in `client/portfolio-sqlalchemy/pyproject.toml` first, then publish creates `xq-db-portfolio-sqlalchemy-v{version}`)  
6. Tests bump `testImplementation` `com.xq:xq-db-*-jooq` (see [`docs/how_to_use.md`](docs/how_to_use.md)); services bump `@experiencequality/xq-db-portfolio-kysely` (see [`docs/how_to_use_kysely.md`](docs/how_to_use_kysely.md)) and install `xq-db-portfolio-sqlalchemy` from Releases (see [`docs/how_to_use_sqlalchemy.md`](docs/how_to_use_sqlalchemy.md))  
7. David runs **Actions → Migrate prod** against Neon `xq` (direct endpoint)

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
