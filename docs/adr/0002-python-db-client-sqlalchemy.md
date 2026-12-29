# ADR 0002: Python DB client and models for xq-db (SQLAlchemy + sqlacodegen)

Status: Accepted

Date: 2026-12-25

Approved by: David Châu (25 Dec 2026)

Requested by: David Châu, 25 Dec 2026: generated Python DB client and models. Same-day answers: used in **both tests and runtime services**; codegen stack recommended and drafted by XQ Luthor - Solution Architect; scope **portfolio only first** as a per-schema wheel on GitHub Releases.

Related: [`docs/adr/0001-ts-db-client-kysely.md`](0001-ts-db-client-kysely.md) (TypeScript Kysely client, Epic #30), [`docs/jooq-client-codegen.md`](../jooq-client-codegen.md) (Java jOOQ clients, test-only), Epic #37 (Python portfolio client).

Repo state cited: `ExperienceQuality/xq-db` `main` @ `1addc93`; ADR 0001 Accepted 2026-12-22; TypeScript portfolio Kysely CI (#28) and publish workflow (#29) completed before this decision.

## Context

xq-db owns the Flyway migrations, the guards, the migrated Postgres 18.7 test image on GHCR, and the per-schema Java jOOQ clients. The jOOQ clients are **test-only** (`README.md` Consume section, `docs/how_to_use.md`). ADR 0001 added a **runtime-approved** TypeScript Kysely package for `portfolio`. xq-db had no Python client, no `pyproject.toml` toolchain and no Python publish workflow on `main` when this ADR was drafted.

The `portfolio` schema (only `migrations/portfolio/V1__create_portfolio_schema.sql`) has four tables:

| Table | Columns and types |
|-------|-------------------|
| `portfolio.asset` | `id uuid default uuidv7()`; `owner_id`, `code`, `name`, `asset_type`, `currency` as `varchar`; `units numeric(38,18)` (maintained by trigger); `archived_at`, `created_at`, `updated_at` as `timestamptz(3)` |
| `portfolio.asset_price` | `asset_id uuid`; `effective_at timestamptz(3)`; `price numeric(38,18)`; `recorded_at timestamptz(3)`; PK `(asset_id, effective_at)` |
| `portfolio.fx_rate` | `owner_id`, `from_currency`, `to_currency` as `varchar`; `effective_at timestamptz(3)`; `rate numeric(38,18)`; `recorded_at timestamptz(3)`; PK of four columns |
| `portfolio.unit_transaction` | `id uuid default uuidv7()`; `asset_id uuid`; `direction varchar(8)` (`ADD`/`SUBTRACT`); `units numeric(38,18)`; `signed_units numeric(38,18) generated always as (...) stored`; `occurred_at`, `recorded_at` as `timestamptz(3)` |

There are no enums, domains, arrays, `jsonb` or `bigint` columns in `portfolio`.

Trigger rules the client must live with:

- **Append-only:** `unit_transaction`, `asset_price` and `fx_rate` reject `UPDATE` and `DELETE` (row triggers) and `TRUNCATE` (statement triggers) through `portfolio.reject_history_change()`, which raises **SQLSTATE `55000`**.
- **Archived asset:** inserts into `unit_transaction` and `asset_price` for an archived asset raise **SQLSTATE `XQ001`** through `portfolio.reject_archived_asset_write()`.
- **Balance:** `unit_transaction_apply` updates `asset.units` after each insert. A `SUBTRACT` that would go negative fails the check `asset_units_non_negative` (SQLSTATE `23514`).
- **Generated column:** `signed_units` is `GENERATED ALWAYS AS ... STORED`. Supplying `signed_units` explicitly on insert is rejected by PostgreSQL with **SQLSTATE `428C9`** (`GeneratedAlways`), even when generated model `__init__` signatures accept the keyword.

Schema resolution: `portfolio_app` has `search_path` set to `portfolio` (`image/initdb/00-roles.sql`). The docs allow `portfolio.asset` or unqualified `asset` when connected as that role (`docs/how_to_use.md`).

The Java and TypeScript precedent: codegen introspects the throwaway migrated DB from `scripts/build-db.sh`, not the SQL files ("Do not parse migration SQL for codegen." — `docs/jooq-client-codegen.md`, ADR 0001). It limits itself to one schema, excludes `flyway_schema_history`, and maps `numeric` to precision-safe types (`BigDecimal` / `string`).

## Decision drivers

- One package must serve **runtime services and tests**, so it needs a real query/session API with transactions, not types alone.
- `numeric(38,18)` must not lose precision. With `psycopg` 3.3.11, PostgreSQL `numeric` maps to Python `decimal.Decimal`; consumer arithmetic that exceeds Python's default context precision (28) needs an explicit wider context (see Caveats).
- Queries must resolve `portfolio` tables no matter what `search_path` the consumer's connection or pooler uses — schema-qualified ORM metadata is preferred.
- Trigger errors (`55000`, `XQ001`, `23514`) must be easy to catch by SQLSTATE on the driver exception.
- Keep the xq-db model: per-schema artifacts, independent semver, explicit manual publish, and pins that tie a client to an image SHA and a minimum Flyway version (parity with jOOQ jars and the Kysely package).
- Python wheels on **GitHub Releases** via the org reusable workflow `ExperienceQuality/.github/.github/workflows/python-publish.yml`, with a per-package tag prefix (not PyPI in v1).
- Keep the generated package thin: consumer owns the `psycopg` connection or pool; no second ORM stack in the consumer beyond SQLAlchemy.

## Options considered

XQ Luthor - Solution Architect ran options A, C and D against a local Postgres 18.7 loaded with the xq-db roles, guards and V1 migrations, plus a stand-in `portfolio.flyway_schema_history` table (nine checks passed for option A on 25 Dec 2026). Option B was **evaluated from upstream status and documentation only**; it was **not** run against Postgres 18.7.

### Option A: sqlacodegen declarative + SQLAlchemy 2.1 + psycopg 3 (chosen)

Versions checked on 25 Dec 2026: `sqlacodegen` **5.0.1**, `SQLAlchemy` **2.1.10**, `psycopg` **3.3.11**, Python 3.13 in the evaluation environment.

Invocation shape: `sqlacodegen --generator declarative --schemas portfolio` against the throwaway DB, excluding `flyway_schema_history` from introspection scope (same discipline as jOOQ/Kysely).

What it generated for `portfolio`:

- Declarative `Base` and mapped classes per table with schema-qualified `__table_args__` / `MetaData(schema='portfolio')` so SQL targets `"portfolio"."asset"` regardless of `search_path`.
- `numeric(38,18)` columns as `Mapped[Decimal]` (or equivalent) with PostgreSQL `NUMERIC` types.
- `timestamptz(3)` as timezone-aware datetime types compatible with SQLAlchemy 2.x `DateTime(timezone=True)`.
- `uuid` columns as `Uuid` / `UUID` types; server defaults such as `uuidv7()` reflected where introspection exposes them.
- `signed_units` present on the mapped class as a read-only generated column; inserts should omit it (see Caveats for `428C9` if it is passed explicitly).

Pros:

- Closest Python match to jOOQ and Kysely: SQL-visible Core/ORM usage, no bespoke migration layer, schema owned by Flyway.
- Mature ecosystem: SQLAlchemy 2.1.x sync and optional async (`SQLAlchemy[asyncio]` + `asyncpg` or psycopg async) on the same models.
- `psycopg` 3 is the maintained PostgreSQL driver; exceptions expose `sqlstate` for `55000`, `XQ001`, and `23514`.
- Reuses the existing `scripts/build-db.sh` throwaway DB (`xq-db-ci`) pattern.

Cons:

- sqlacodegen output is generated code; regenerating can churn diffs until a stable post-step or review discipline exists.
- Generated `__init__` may still accept `signed_units=` even though PostgreSQL rejects explicit writes (`428C9`).
- `direction` remains a string at the ORM layer unless a small hand-written override narrows it to `Literal['ADD', 'SUBTRACT']` (optional follow-up in the package issue, not required to choose the stack).

### Option B: sqlc + sqlc-gen-python

Evaluated from upstream repositories, release tags and documentation on 25 Dec 2026. **Not** run against the xq-db `portfolio` V1 schema on Postgres 18.7.

Concept: SQL in `.sql` files, `sqlc` generates typed Python functions/classes per query.

Pros:

- Excellent when SQL is fixed and owned as named queries; strong typing for result rows.
- No ORM session semantics; fits services that already centralize SQL.

Cons:

- Does not generate a full schema model from introspection; every query must be authored and maintained separately from Flyway migrations.
- Diverges from the xq-db codegen pattern used for jOOQ, Kysely and this ADR's throwaway-DB introspection.
- `sqlc-gen-python` maturity and PostgreSQL 18 / `uuidv7` coverage were not verified in-repo.

### Option C: psycopg 3.3.11 + Pydantic v2 `class_row`

Versions: `psycopg` 3.3.11, Pydantic v2. Option run against Postgres 18.7 with `portfolio` V1.

Concept: hand-written or lightly generated SQL with `cursor(class_row=Model)` returning Pydantic models.

Pros:

- Minimal dependencies if queries are few; Pydantic models are ergonomic in APIs.
- `Decimal` and datetime types map cleanly in v2.

Cons:

- **No schema codegen** from the migrated DB in one step; does not deliver "generated DB client and models" for the whole `portfolio` schema without substantial custom tooling.
- No first-class transaction/session layer beyond `psycopg` connection management.
- Every table access pattern must be hand-maintained as SQL strings.

### Option D: sqlacodegen `--generator sqlmodels` + SQLModel 0.0.51

Evaluated in the same Postgres 18.7 environment as option A.

Concept: sqlacodegen emits SQLModel classes (Pydantic + SQLAlchemy) instead of plain declarative models.

Pros:

- Single class for validation and ORM mapping; familiar to FastAPI users.

Cons:

- Extra dependency (`sqlmodel`) and coupling to SQLModel's release cadence (0.0.x at decision time).
- Same sqlacodegen maintenance story as A, with another abstraction layer on top of SQLAlchemy.
- xq-db's first Python client does not need API-schema dual models; plain SQLAlchemy declarative keeps the wheel smaller and aligns with "thin generated package" (ADR 0001 parity).

## Decision

**Option A: sqlacodegen 5.0.1 (`--generator declarative --schemas portfolio`) with SQLAlchemy 2.1.x and psycopg 3.3.x.**

David Châu approved this ADR on 25 Dec 2026. The former draft "Open Questions" are closed as **Decisions** below.

### Decisions

1. **Package identity:** PyPI-style name `xq-db-portfolio-sqlalchemy`, import package `xq_db_portfolio_sqlalchemy`, sources under `client/portfolio-sqlalchemy/`. First version **1.0.0**, matching `com.xq:xq-db-portfolio-jooq:1.0.0` and `@experiencequality/xq-db-portfolio-kysely@1.0.0`. GitHub Release tag prefix `xq-db-portfolio-sqlalchemy-` → first release tag **`xq-db-portfolio-sqlalchemy-v1.0.0`**.
2. **Python version:** `requires-python = ">=3.11"` in `pyproject.toml`; CI runs on **Python 3.13** (current org default for new Python workflows).
3. **Dependencies:** Sync by default — `SQLAlchemy>=2.1,<3`, `psycopg>=3.3,<4`. Optional extra **`[asyncio]`** pulling `SQLAlchemy[asyncio]>=2.1,<3` for consumers that use async sessions. The consumer owns connection pools and credentials.
4. **Sequencing:** TypeScript Epic #30 issues **#28** (CI smoke test) and **#29** (manual npm publish + docs) landed on `main` before Python CI/publish work in xq-db. This ADR and the portfolio SQLAlchemy package issues (#34–#36) may proceed without waiting on further TypeScript work.

### Package shape (to be implemented in #34)

- Generated declarative models are **not committed**, matching jOOQ and Kysely.
- Hand-written modules in the same wheel: session factory helper(s), `XQ_DB_SQLSTATE` constants (`55000`, `XQ001`, and documented peers), and `xq_db_pins` (schema, `minSchemaVersion`, `postgres_image` SHA pin) — npm/jOOQ pin parity.
- Exports: mapped classes, `Base`, factories for sync (and async when `[asyncio]` is installed).

### Generation pipeline (to be implemented in #34–#35)

1. `bash scripts/build-db.sh` builds the throwaway migrated DB (container `xq-db-ci`, `postgres`/`ci` on `localhost:5432/xq`), the same source jOOQ and Kysely use.
2. Run sqlacodegen with `--generator declarative --schemas portfolio`, excluding `portfolio.flyway_schema_history` from codegen scope.
3. Apply any small deterministic post-steps kept in-repo (optional narrowing of `direction`, documenting omit-`signed_units` on insert).
4. CI on pull requests runs regen-diff, `mypy`, and a live smoke test against `xq-db-ci` (sync; async when the extra is tested): `uuidv7()` defaults, 38-digit `Decimal` round-trip, omit `signed_units`, schema-qualified resolution under a non-`portfolio` `search_path`, and SQLSTATEs `55000`, `XQ001`, `23514`.

The GHCR image is not the codegen source. It is built from the same `build-db.sh` output, published after `main` passes CI and tagged by SHA. The throwaway DB reflects the pull request under test.

### Versioning and manual publish (to be implemented in #36)

- Semver per schema package, independent of jOOQ and Kysely versions. Bump rules follow `docs/jooq-client-codegen.md` (expand → minor; breaking API → major; tooling-only → patch).
- Flyway version is recorded as `minSchemaVersion` in pins, not as the package version.
- New workflow **Publish Python clients** (name TBD in #36): `workflow_dispatch` on **`main` only**, inputs for `schema` (`portfolio`), `version`, and `dry_run` (default true). It calls `ExperienceQuality/.github/.github/workflows/python-publish.yml@v2` with `tag-prefix: xq-db-portfolio-sqlalchemy-`, building wheel and sdist from `client/portfolio-sqlalchemy/`.
- Reject non-semver, `SNAPSHOT`, and republishing an existing tag version, matching jOOQ/TS discipline.
- Release from the same `main` commit whose Postgres image was published when pins reference an image SHA.

### Caveats

- **`signed_units` / SQLSTATE `428C9`:** Generated declarative constructors may accept `signed_units=...`. PostgreSQL rejects explicit writes to `GENERATED ALWAYS` columns with **`428C9`** (`GeneratedAlways`). Consumer docs must state: never pass `signed_units` on insert; select it when needed.
- **`numeric(38,18)` / Decimal precision:** Reads are `Decimal` values with full database precision, but **client-side** arithmetic using Python's default `decimal` context (precision **28**) can round silently. For 38-digit math, use `decimal.localcontext(prec=38)` (or a dedicated decimal library policy in the service).
- **Append-only and archived rules** are enforced in the database, not by the ORM. The package documents them and exports SQLSTATE helpers; consumers catch `psycopg.Error` / SQLAlchemy-wrapped exceptions and inspect `sqlstate`.
- **Runtime use:** the package is **runtime-approved where `portfolio` is deployed**, like the Kysely client. Neon prod wiring for `portfolio` remains a separate deferred decision (`migrate-prod.sh` today accepts only `routine|exercise`).

### External prerequisite: `ExperienceQuality/.github` `python-publish.yml`

Before the first real publish, the org reusable workflow had to read `pyproject.toml` correctly on Python 3.11+. On `main` at `c81246d5`, `tomllib.loads(Path("pyproject.toml").read_bytes())` raised `TypeError` because `tomllib.loads` expects a **str**, not **bytes** — the call sits on **line 64** of `python-publish.yml` on that revision (not line 62).

**Resolved:** fix merged and tagged **`v2`** / **`v2.1.0`** (`9c1f8e7`, 25 Dec 2025). xq-db pins `@v2` in the publish workflow issue (#36). **No change** to `ExperienceQuality/.github` is required from this epic.

## Consequences

Positive:

- One generated, SQLAlchemy-native client for runtime and tests, aligned with jOOQ/Kysely introspection discipline.
- Precision-safe `Decimal` reads, schema-qualified metadata, and direct SQLSTATE access via psycopg.
- Thin package: consumer-owned connections; optional async via an extra.
- GitHub Releases hosting reuses org-standard Python publish automation once #36 lands.

Negative:

- Consumers add `SQLAlchemy` and `psycopg` (and optionally asyncio drivers) as dependencies.
- sqlacodegen and generated churn require regen-diff CI (#35).
- `signed_units` and append-only rules are documented and database-enforced, not fully prevented by generated types.
- Generated output is not committed; schema reviews rely on CI artifacts and publish logs.

Risks and mitigations:

- **sqlacodegen maintenance** — pin exact versions in lock/constraints; if declarative generation stalls, fall back to manual SQLAlchemy models from catalog queries (same escape hatch as Kysely/Kanel in ADR 0001).
- **SQLAlchemy 2.x minor upgrades** — bound `>=2.1,<3` and run smoke tests in CI.
- **Runtime use before portfolio prod exists** — document deployment targets; prod Neon wiring stays a separate xq-db decision.
- **`python-publish.yml` regressions** — pin `@v2` (≥ v2.1.0); org owns the workflow, not xq-db.