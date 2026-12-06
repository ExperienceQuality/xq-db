# jOOQ Client Codegen (Design)

Status: Accepted (design)  
Date: 2026-12-06  
Related: README release flow, GHCR test image publish, `xq-svc-routine` / `xq-svc-exercise`

## Problem

`xq-db` already owns Neon guards, Flyway migrations, and the migrated Postgres test image. Consumer services (`xq-svc-routine`, `xq-svc-exercise`) keep runtime data-access code and today issue string SQL through Spring `JdbcClient`.

We want generated, schema-typed Java clients so services stop hand-maintaining column/table strings, without forcing each service to run codegen or remember image SHAs and Flyway pins.

## Goals

- Generate **jOOQ** table/record APIs from the **migrated** database (same truth as Flyway + test image).
- Publish **per-schema** Maven artifacts to GitHub Packages.
- Give consumers **one human version** to bump; embed image SHA + minimum schema version inside the jar.
- Keep query/repository logic in the services (no generated DAOs).
- Keep expand/contract and existing image publish flow intact.

## Non-goals (this phase)

- Rewriting service SQL in the same delivery as first publish.
- Multi-language clients or an intermediate IR.
- JPA/Hibernate entity generation.
- Maven/Gradle floating versions (`latest`, `1.+`) for production builds.

## Decisions

### 1. Generator: jOOQ against a live migrated DB

Pipeline after `scripts/build-db.sh` (throwaway Postgres with guards + Flyway applied):

1. Run jOOQ codegen per schema (`routine`, `exercise`).
2. Exclude `flyway_schema_history`.
3. Publish jars, then continue existing dump → image publish on `main`.

Do not parse migration SQL for codegen. Introspection matches what CI already verifies.

### 2. Artifacts

| Artifact | Maven coordinates (proposed) | Contents |
|----------|------------------------------|----------|
| Routine client | `com.xq:xq-db-routine-jooq` | Generated jOOQ for `routine` + embedded pin properties |
| Exercise client | `com.xq:xq-db-exercise-jooq` | Generated jOOQ for `exercise` + embedded pin properties |

Generated surface: tables, records, keys/indexes as useful. **No DAOs.**

Package namespaces (proposed): `com.xq.db.routine` / `com.xq.db.exercise`.

### 3. Consumer-facing version: semver (not git SHA)

Consumers depend on a **stable semver**, for example:

```gradle
implementation 'com.xq:xq-db-routine-jooq:1.2.0'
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

Services already load `xq-db.properties` for the F2 image pin and schema-version guard. After adoption they consume the **jar’s** properties (or a thin copy step), so bumping the jOOQ dependency updates image SHA + min Flyway version together.

**Local/dev** may use `xq.db.postgres.image.latest`.  
**CI and reproducible tests** use the SHA property.  
Never use Maven dynamic `latest` / version ranges for service releases.

### 5. Where codegen lives

Owned by **xq-db**, not by each service:

- Proposed tree: `client/` Gradle multi-project (`routine-jooq`, `exercise-jooq`).
- `JOOQ_VERSION` (and related pins) in `versions.env` alongside `PG_VERSION` / `FLYWAY_VERSION`.
- CI on `main`: lint → build-db → codegen → publish packages → dump → publish image.
- Generated sources are **not** committed; CI generates and publishes.

### 6. Runtime in services

- Services keep Spring JDBC `DataSource` / Hikari (schema via `search_path` / `hikari.schema` as today).
- Prefer **jOOQ core + existing DataSource** over requiring `spring-boot-starter-jooq` on day one.
- Adoption is phased: publish first, then rewrite queries service-side.

## Consumer mental model

> Bump `com.xq:xq-db-<schema>-jooq` when a release notes a schema-ready client. One dependency line. No manual image SHA edits.

## Compatibility with existing release flow

Unchanged:

1. PR → CI (guard + migrations on throwaway Postgres).
2. Merge `main` → publish image `18.7-<sha>` + `18.7-latest`.
3. Migrate prod via workflow (direct Neon endpoint).
4. Labels: `expand` / `contract` / `db-change`.

Added (T5, first cut): **Publish jOOQ clients** `workflow_dispatch` on `main` with required semver (optional dry-run). Runs `build-db.sh` → codegen/publish; embeds that commit’s SHA + Flyway max in jar properties. Not auto on every main merge (unsafe without a version); F4 may tie bumps to labels later.

## Open details (resolve during implementation)

- Whether services switch `@PropertySource` to the jar classpath `xq-db.properties` in the same cutover (filename fixed at jar root; see README Consume + F1/F2).
- Semver bump automation (PR label → version) — **first cut is manual** `workflow_dispatch` input on **Publish jOOQ clients** (see F4).
- jOOQ OSS version pin and forcedTypes (`timestamptz` → `OffsetDateTime`, etc.) — pinned `JOOQ_VERSION=3.21.10`; forcedTypes shipped in T3.
- Whether `recordVersionFields` includes `routines.version` in v1 codegen.

## Success criteria (design accepted when)

- This document matches team agreement on jOOQ, per-schema jars, semver + embedded SHA pins, and xq-db-owned publish.
- Implementation tasks below can be scheduled without re-litigating those choices.

## Implementation task breakdown

Ordered for a first delivery in **xq-db** (publish path only). Service SQL rewrites are separate follow-on deliveries.

| ID | Task | Depends on | Owner | Acceptance criteria |
|----|------|------------|-------|---------------------|
| T1 | Scaffold `client/` Gradle multi-project (`routine-jooq`, `exercise-jooq`), Java 21, GH Packages publish coords `com.xq:xq-db-*-jooq` | — | implementer | **Done** on `feat/jooq-client-scaffold`: modules compile; jars `xq-db-*-jooq-0.0.0-SNAPSHOT.jar` |
| T2 | Pin `JOOQ_VERSION` in `versions.env`; document in README Versions section | T1 | implementer | **Done**: `JOOQ_VERSION=3.21.10`; Gradle reads via `buildSrc` |
| T3 | jOOQ codegen config per schema against throwaway DB (exclude flyway history; forcedTypes for uuid/timestamptz/numeric) | T1, T2 | implementer | **Done** on `feat/jooq-client-codegen`: after `build-db.sh`, `jooqCodegen` + `compileJava` produce V1 `Tables`/`Records` only; `flyway_schema_history` excluded; forcedTypes UUID / OFFSETDATETIME / DECIMAL |
| T4 | `scripts/codegen-jooq.sh` (or Gradle task wrapper): wait for Postgres → generate both schemas → write embedded `xq-db.properties` (image SHA, `18.7-latest`, min schema version, schema name) | T3 | implementer | **Done** on `feat/jooq-client-embed-pins`: `scripts/codegen-jooq.sh` + root `codegenJooq`; `writeXqDbProperties` queries Flyway max version and jars `xq-db.properties` (generated under `build/generated-resources`, not committed) |
| T5 | Wire CI: on `main` publish path, run codegen after `build-db.sh`, before or beside image dump; publish both jars to GitHub Packages with explicit semver input/label rules | T4 | implementer | **Done** on `feat/jooq-client-publish`: `workflow_dispatch` **Publish jOOQ clients** requires semver (`scripts/publish-jooq-clients.sh` + `-PxqDbClientVersion`); build-db → codegen/publish; jars embed that commit’s `GITHUB_SHA` + Flyway max. Image publish stays automatic; F4 may automate client semver later |
| T6 | README: client consume instructions (one dep line, local vs CI image property, no Maven floating versions) | T5 | implementer | **Done** on `feat/jooq-client-consume-docs`: README **Consume jOOQ clients** — Gradle + GH Packages credentials, exact semver, `xq.db.postgres.image` (CI) vs `.latest` (local), `@PropertySource` / `SchemaVersionGuard` tip |
| T7 | Verify: lint + build-db + codegen + `publishToMavenLocal`; smoke that jar contains expected classes + properties | T4–T6 | tester | **Done** on `main` @ `e20fa8a` (2026-12-06): lint OK; build-db `exercise/routine version: 1`; codegen + `publish-jooq-clients.sh 0.0.0-T7-VERIFY --local` OK; jars have V1 Tables/Records + embedded pins; no flyway history classes; rejects `latest` / `SNAPSHOT`. Packages `1.0.0` published via Actions run `47675832035`. Re-smoke on `feat/jooq-client-t7-t8`: `lint-migrations.sh` OK; jar tf on existing T7-VERIFY jars + reject rules OK (full build-db/codegen not re-run; container lacked migrated schemas) |
| T8 | Memory maintenance: record client layout + versioning convention in `.squad/MEMORY.md` | T6, T7 | memory-maintainer | **Done** on `feat/jooq-client-t7-t8`: MEMORY + lessons (`delivery-jooq-client-1-0-0`, `lesson-jooq-pin-key-rename`); status `UPDATED`; Packages `1.0.0` recorded |

### Follow-on (separate deliveries / repos)

| ID | Task | Repo | Notes |
|----|------|------|-------|
| F1 | Depend on `xq-db-routine-jooq`; switch `@PropertySource` / F2 guard to jar-embedded pins | `xq-svc-routine` | Keep string SQL initially if needed |
| F2 | Same for exercise | `xq-svc-exercise` | |
| F3 | Rewrite hottest queries to jOOQ DSL | each service | Phased; not required for first xq-db publish |
| F4 | Optional: automate semver from `expand`/`contract` labels | `xq-db` | Can stay manual workflow input at first |

### Out of scope for first xq-db PR

- Service repository refactors
- Contract migrations
- Changing Neon/prod migrate workflow
- Committing generated Java sources to git
