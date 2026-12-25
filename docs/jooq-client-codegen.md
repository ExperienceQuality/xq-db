# jOOQ Client Codegen (Design)

Status: Accepted (design)  
Date: 2026-12-06  
Related: README release flow, GHCR test image publish, `xq-svc-routine` / `xq-svc-exercice` / `xq-svc-portfolio`

## Problem

`xq-db` already owns Neon guards, Flyway migrations, and the migrated Postgres test image. Consumer services keep their own **runtime** data access: Spring `JdbcClient` in `xq-svc-routine` and `xq-svc-exercice`, Spring Data JPA in `xq-svc-portfolio`. Tests still need typed schema APIs plus the image SHA and Flyway pin without each service running codegen.

We want generated, schema-typed Java clients **for tests only**, without forcing each service to run codegen or remember image SHAs and Flyway pins.

## Goals

- Generate **jOOQ** table/record APIs from the **migrated** database (same truth as Flyway + test image).
- Publish **per-schema** Maven artifacts to GitHub Packages as **test-only** dependencies.
- Give test consumers **one human version** to bump; embed image SHA + minimum schema version inside the jar.
- Keep production query/repository logic in the services (JdbcClient or Spring Data JPA; no generated DAOs; jars never on the runtime classpath).
- Keep expand/contract and existing image publish flow intact.

## Non-goals (this phase)

- Rewriting service SQL in the same delivery as first publish.
- Multi-language clients or an intermediate IR.
- JPA/Hibernate entity generation.
- Maven/Gradle floating versions (`latest`, `1.+`) for production builds.

## Decisions

### 1. Generator: jOOQ against a live migrated DB

Pipeline after `scripts/build-db.sh` (throwaway Postgres with guards + Flyway applied):

1. Run jOOQ codegen per schema (`routine`, `exercise`, `portfolio`).
2. Exclude `flyway_schema_history`.
3. Publish jars, then continue existing dump → image publish on `main`.

Do not parse migration SQL for codegen. Introspection matches what CI already verifies.

### 2. Artifacts

| Artifact | Maven coordinates (proposed) | Contents |
|----------|------------------------------|----------|
| Routine client | `com.xq:xq-db-routine-jooq` | Generated jOOQ for `routine` + embedded pin properties |
| Exercise client | `com.xq:xq-db-exercise-jooq` | Generated jOOQ for `exercise` + embedded pin properties |
| Portfolio client | `com.xq:xq-db-portfolio-jooq` | Generated jOOQ for `portfolio` + embedded pin properties |

Generated surface: tables, records, keys/indexes as useful. **No DAOs.**

Package namespaces: `com.xq.db.routine`, `com.xq.db.exercise`, `com.xq.db.portfolio`.

### 3. Consumer-facing version: semver (not git SHA)

Consumers depend on a **stable semver**, for example:

```gradle
testImplementation 'com.xq:xq-db-routine-jooq:1.2.0'
```

Bump rules:

| Change | Version bump |
|--------|----------------|
| Expand (additive, backward-compatible generated API) | minor (`1.1.0` → `1.2.0`) |
| Contract / breaking generated API | major (`1.x` → `2.0.0`) |
| Tooling/codegen-only, same public schema API | patch (`1.2.0` → `1.2.1`) |

Per-schema versions are **independent** (routine may be `1.4.0` while exercise stays `1.1.0`).

Git SHA is **not** the consumer version. SHA remains the immutable identity of the test image and is **embedded** in the jar.

### 4. Embedded pins (solve “remember the hash”)

Each client jar ships classpath-root `xq-db.properties` written at publish time:

```properties
xq.db.schema=routine
xq.db.min.schema.version=2
xq.db.postgres.image=ghcr.io/experiencequality/xq-db-postgres:18.7-<sha>
xq.db.postgres.image.latest=ghcr.io/experiencequality/xq-db-postgres:18.7-latest
```

Tests load `xq-db.properties` for the F2 image pin and schema-version guard (Testcontainers). Taking the jar as `testImplementation` updates image SHA + min Flyway version together.

**Local/dev** may use `xq.db.postgres.image.latest`.  
**CI and reproducible tests** use the SHA property.  
Never use Maven dynamic `latest` / version ranges for service releases.

### 5. Where codegen lives

Owned by **xq-db**, not by each service:

- `client/` Gradle multi-project (`routine-jooq`, `exercise-jooq`, `portfolio-jooq`).
- `JOOQ_VERSION` (and related pins) in `versions.env` alongside `PG_VERSION` / `FLYWAY_VERSION`.
- PR CI: lint → build-db → (jOOQ codegen in jOOQ publish workflow only). On `main`, **Publish image** runs after CI and dumps schemas to GHCR. **jOOQ clients** are published only by manual **Publish jOOQ clients** (`workflow_dispatch`), not on every CI run.
- Generated sources are **not** committed; publish workflows codegen and package at release time.

### 6. Runtime in services

- jOOQ jars are **test-only**. They are not a runtime dependency of any service.
- Production data access: Spring `JdbcClient` (`xq-svc-routine`, `xq-svc-exercice`) or Spring Data JPA (`xq-svc-portfolio`).
- Services keep their existing `DataSource` / Hikari (schema via `search_path` / `hikari.schema` as today). Tests may use jOOQ `Tables` / `Records` against Testcontainers.

## Consumer mental model

> Add `testImplementation 'com.xq:xq-db-<schema>-jooq:<semver>'` when tests need typed tables or the embedded image pin. Production code does not take this jar.

## Compatibility with existing release flow

Unchanged:

1. PR → CI (guard + migrations on throwaway Postgres).
2. Merge `main` → publish image `18.7-<sha>` + `18.7-latest`.
3. Migrate prod via workflow (direct Neon endpoint).
4. Labels: `expand` / `contract` / `db-change`.

Added (T5, first cut): **Publish jOOQ clients** `workflow_dispatch` on `main` with required `schema` + semver (optional dry-run). Publishes **one** schema’s jar per run. Runs `build-db.sh` → codegen/publish; embeds that commit’s SHA + Flyway max in jar properties. Not auto on every main merge (unsafe without a version); F4 may tie bumps to labels later.

## Open details (resolve during implementation)

- Whether tests switch `@PropertySource` to the jar classpath `xq-db.properties` (filename fixed at jar root; see [`how_to_use.md`](how_to_use.md)) — consumer choice.
- Semver bump automation (PR label → version) — **first cut is manual** `workflow_dispatch` input on **Publish jOOQ clients**.
- jOOQ OSS version pin and forcedTypes (`timestamptz` → `OffsetDateTime`, etc.) — pinned `JOOQ_VERSION=3.21.10`; forcedTypes shipped in T3.
- Whether `recordVersionFields` includes `routines.version` in v1 codegen.

## Success criteria (design accepted when)

- This document matches team agreement on jOOQ, per-schema jars, semver + embedded SHA pins, and xq-db-owned publish.
- Implementation tasks below can be scheduled without re-litigating those choices.

## Implementation task breakdown

Ordered for a first delivery in **xq-db** (publish path only). Production services do not rewrite queries onto jOOQ.

| ID | Task | Depends on | Owner | Acceptance criteria |
|----|------|------------|-------|---------------------|
| T1 | Scaffold `client/` Gradle multi-project (`routine-jooq`, `exercise-jooq`), Java 21, GH Packages publish coords `com.xq:xq-db-*-jooq` | — | implementer | **Done** on `feat/jooq-client-scaffold`: modules compile; jars `xq-db-*-jooq-0.0.0-SNAPSHOT.jar` |
| T2 | Pin `JOOQ_VERSION` in `versions.env`; document in README Versions section | T1 | implementer | **Done**: `JOOQ_VERSION=3.21.10`; Gradle reads via `buildSrc` |
| T3 | jOOQ codegen config per schema against throwaway DB (exclude flyway history; forcedTypes for uuid/timestamptz/numeric) | T1, T2 | implementer | **Done** on `feat/jooq-client-codegen`: after `build-db.sh`, `jooqCodegen` + `compileJava` produce V1 `Tables`/`Records` only; `flyway_schema_history` excluded; forcedTypes UUID / OFFSETDATETIME / DECIMAL |
| T4 | `scripts/codegen-jooq.sh` (or Gradle task wrapper): wait for Postgres → generate both schemas → write embedded `xq-db.properties` (image SHA, `18.7-latest`, min schema version, schema name) | T3 | implementer | **Done** on `feat/jooq-client-embed-pins`: `scripts/codegen-jooq.sh` + root `codegenJooq`; `writeXqDbProperties` queries Flyway max version and jars `xq-db.properties` (generated under `build/generated-resources`, not committed) |
| T5 | Wire CI: on `main` publish path, run codegen after `build-db.sh`, before or beside image dump; publish both jars to GitHub Packages with explicit semver input/label rules | T4 | implementer | **Done** on `feat/jooq-client-publish`: `workflow_dispatch` **Publish jOOQ clients** requires semver (`scripts/publish-jooq-clients.sh` + `-PxqDbClientVersion`); build-db → codegen/publish; jars embed that commit’s `GITHUB_SHA` + Flyway max. Image publish stays automatic; F4 may automate client semver later |
| T6 | README: client consume instructions (one dep line, local vs CI image property, no Maven floating versions) | T5 | implementer | **Done** (consume guide later moved to [`how_to_use.md`](how_to_use.md); README keeps a short link) |
| T7 | Verify: lint + build-db + codegen + `publishToMavenLocal`; smoke that jar contains expected classes + properties | T4–T6 | tester | **Done** on `main` @ `e20fa8a` (2026-12-06): lint OK; build-db `exercise/routine version: 1`; codegen + `publish-jooq-clients.sh 0.0.0-T7-VERIFY --local` OK; jars have V1 Tables/Records + embedded pins; no flyway history classes; rejects `latest` / `SNAPSHOT`. Packages `1.0.0` published via Actions run `47675832035`. Re-smoke on `feat/jooq-client-t7-t8`: `lint-migrations.sh` OK; jar tf on existing T7-VERIFY jars + reject rules OK (full build-db/codegen not re-run; container lacked migrated schemas) |
| T8 | Memory maintenance: record client layout + versioning convention in `.squad/MEMORY.md` | T6, T7 | memory-maintainer | **Done** on `feat/jooq-client-t7-t8`: MEMORY + lessons (`delivery-jooq-client-1-0-0`, `lesson-jooq-pin-key-rename`); status `UPDATED`; Packages `1.0.0` recorded |

### Consumer tests (not xq-db tasks)

xq-db **ships** test-only jars + [`how_to_use.md`](how_to_use.md). Whether a service’s **tests** take the jar, remap pin keys, or use generated `Tables` in fixtures is **up to that consumer**. Production code stays on JdbcClient or Spring Data JPA — not a jOOQ runtime adoption backlog.

Optional later **inside xq-db** (also not required): automate semver from `expand`/`contract` labels (publish stays manual `workflow_dispatch` until someone wants that).

### Out of scope for the xq-db client path

- Mandating service repository refactors or production jOOQ adoption
- Contract migrations
- Changing Neon/prod migrate workflow
- Committing generated Java sources to git
