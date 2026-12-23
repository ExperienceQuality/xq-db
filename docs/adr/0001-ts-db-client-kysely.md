# ADR 0001: TypeScript DB client and types for xq-db (Kysely + kysely-codegen)

Status: Accepted

Date: 2026-12-22

Approved by: David Châu (22 Dec 2026)

Requested by: David Châu, 22 Dec 2026: generated TypeScript DB client and types. Same-day answers: used in **both tests and runtime services**; codegen stack recommended and drafted by XQ Luthor - Solution Architect; scope **portfolio only first** as a per-schema npm package.

Related: [`docs/jooq-client-codegen.md`](../jooq-client-codegen.md) (Java jOOQ clients, test-only), xq-luthor ADR 0002 (Node client packaging conventions).

Repo state cited: `ExperienceQuality/xq-db` `main` @ `c74dc305e8176fe5806dcbc5f02ac98b42da5faf`; `ExperienceQuality/xq-luthor` `master` @ `9e47d17e934e0ccfbae57e7a74c6b5d3329c5a6e`.

## Context

xq-db owns the Flyway migrations, the guards, the migrated Postgres 18.7 test image on GHCR, and the per-schema Java jOOQ clients. The jOOQ clients are **test-only** (`README.md` Consume section, `docs/how_to_use.md`). xq-db has no TypeScript client, no npm toolchain and no npm publish workflow today. Its workflows are `ci.yml`, `publish-image.yml`, `publish-jooq-clients.yml` and `migrate-prod.yml`.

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

Schema resolution: `portfolio_app` has `search_path` set to `portfolio` (`image/initdb/00-roles.sql`). The docs allow `portfolio.asset` or unqualified `asset` when connected as that role (`docs/how_to_use.md`).

The Java precedent: jOOQ codegen introspects the throwaway migrated DB from `scripts/build-db.sh`, not the SQL files: "Do not parse migration SQL for codegen. Introspection matches what CI already verifies." (`docs/jooq-client-codegen.md`). It limits itself to one schema with `setInputSchema`, excludes `flyway_schema_history`, and forces `timestamptz` to `OffsetDateTime` and `numeric` to `BigDecimal`.

## Decision drivers

- One package must serve **runtime services and tests**, so it needs a real query API with transactions, not types alone.
- `numeric(38,18)` must not lose precision. Checked on Postgres 18.7: `pg` 8.23.1 and `postgres` 4.3.0 both return numeric as a **string**. `Number("12345678901234567890.123456789012345678")` becomes `12345678901234567000`.
- Queries must resolve `portfolio` tables no matter what `search_path` the consumer's connection or pooler uses.
- Trigger errors (`55000`, `XQ001`) must be easy to catch by SQLSTATE.
- Keep the xq-db model: per-schema artifacts, independent semver, explicit manual publish, and pins that tie a client to an image SHA and a minimum Flyway version.
- Match xq-luthor's Node packaging: ESM, Node >= 24, `@experiencequality/*` on `https://npm.pkg.github.com`.
- Keep the generated package thin, with no second copy of a driver or query builder in the consumer.

## Options considered

XQ Luthor - Solution Architect ran options A, B and C against a local Postgres 18.7 loaded with the xq-db roles, guards and V1 migrations, plus a stand-in `portfolio.flyway_schema_history` table. Option D (Prisma) was evaluated from docs and npm metadata only; it was **not** run against Postgres 18.7.

### Option A: Kysely + kysely-codegen (chosen)

Versions checked on npm on 22 Dec 2026: `kysely` 0.29.10 (published 17 Dec 2026, `engines.node >= 22`, ESM, no runtime dependencies), `kysely-codegen` 0.20.0 (published 16 Feb 2026, `engines.node >= 20`), `pg` 8.23.1, TypeScript 5.9.3 (the xq-luthor pin; `pipeline/nodejs/package.json`).

What it generated for `portfolio`:

- `numeric` becomes `Numeric = ColumnType<string, number | string, number | string>`, so reads are strings.
- `timestamptz` becomes `Timestamp = ColumnType<Date, Date | string, Date | string>`.
- `uuid` becomes `string`, and columns with defaults become `Generated<...>`.
- Without `--default-schema`, the `DB` keys are schema-qualified: `"portfolio.asset"`, and so on. Kysely compiles `selectFrom('portfolio.asset')` to `select "units" from "portfolio"."asset"`.
- `--default-schema portfolio` gives unqualified keys (`asset`), and the SQL becomes `select "units" from "asset"`, which depends on `search_path`.
- `--exclude-pattern 'portfolio.flyway_schema_history'` drops the Flyway table. Two runs produced byte-identical output.

Pros:

- Closest TypeScript match to jOOQ: a typed SQL query builder, no entity model, and SQL stays visible.
- Thin. Kysely has no dependencies, and `pg` stays the consumer's choice.
- Schema-qualified table names by default.
- Errors pass through unchanged. A delete on `unit_transaction` threw the `pg` `DatabaseError` with `code = "55000"`, and an insert on an archived asset threw `code = "XQ001"`.
- Transactions are built in (`db.transaction().execute(...)`).

Cons:

- The generated column `signed_units` is typed `Generated<Numeric | null>`, and TypeScript still accepts it in an insert. Postgres would reject that write.
- `direction` is typed `string`, not `'ADD' | 'SUBTRACT'`, because the rule is a CHECK constraint, not an enum.
- Types only describe the schema. They can't express append-only rules.
- kysely-codegen's last release was Feb 2026, so it moves slowly. It is stable, and its peer range `kysely >= 0.27.0 < 1.0.0` covers 0.29.10.

### Option B: Drizzle ORM + drizzle-kit pull

Versions: `drizzle-orm` 0.45.4 is `latest` (published 8 Oct 2026). `drizzle-kit` 0.31.11 is `latest`. Drizzle 1.0 is still a release candidate (`1.0.0-rc.6`, 20 Nov 2026).

What it generated:

- `pgSchema("portfolio")` with tables such as `assetInPortfolio`, queried as `select ... from "portfolio"."asset"`.
- `numeric` as `string`, and `timestamp(..., { withTimezone: true, mode: 'string' })`, so timestamps come back as strings like `"2026-12-22 22:30:22.883+07"`.
- camelCase properties, CHECK constraints, indexes and the generated column. Inserts reject `signedUnits` at the type level.
- `flyway_schema_history` is included unless `tablesFilter: ['!flyway_schema_history']` is set in the config file. In the run the CLI flags `--schemaFilters`/`--tablesFilter` returned 0 tables, while the config file worked.

Pros:

- Rich schema model, and generated columns are excluded from inserts.
- Works with `pg` or `postgres` (both optional peers).

Cons:

- A full ORM and a second query style next to jOOQ's SQL-first model. It is heavier for services that already own their SQL.
- Errors are wrapped in `DrizzleQueryError`. The SQLSTATE moves to `error.cause.code` (`55000`), so existing `error.code` checks break.
- Timestamp strings differ from `pg`'s `Date`, which raw `pg` test code would see.
- The stable line is 0.x while 1.0 is in RC, so an upgrade is likely soon.

### Option C: Kanel (types only) + pg

Versions: `kanel` 4.0.6 (published 13 Nov 2026).

What it generated: one file per table with `Asset`, `AssetInitializer` and `AssetMutator`, branded ID types, `numeric` as `string` and `timestamptz` as `Date`. It also emitted files for the three trigger functions. `flyway_schema_history` is dropped with `typeFilter`.

Pros:

- No runtime dependency, and precise row types.

Cons:

- **Types only.** It gives no query client, so it doesn't meet "generated ts db client and types" for runtime services.
- `Mutator` types invite `UPDATE`s on append-only tables.
- The V4 config format failed to connect in the run (`client password must be a string`). The deprecated V3 format worked.

### Option D: Prisma (v7 / v8)

Evaluated from Prisma docs and npm metadata on 22 Dec 2026. **Not** run against Postgres 18.7 with the `portfolio` V1 schema.

Versions on that day: Prisma ORM **8.0.1** is the current line (published 22 Dec 2026; there is no `8.0.0`). `npm install prisma` installs 8. Prisma ORM **7** remains supported for 18 months after 8.0 (until 22 Jun 2028). Prisma 8 PostgreSQL is `@prisma/orm-postgres`; it does not read `schema.prisma` the way Prisma 7's `generate` / `migrate` CLI did. Prisma 8 needs Node.js 22.18+ (or 24.11+ on the 24 line) and TypeScript 5.9+. Prisma 8 no longer exposes the Prisma 7 `P2002`-style error codes on the same surface.

Pros:

- Generated, typed client with a large ecosystem and first-party PostgreSQL support.
- Introspection (`db pull` / equivalent) can target a live database in principle.

Cons:

- A full ORM with its own schema and migrate story, overlapping Flyway ownership in xq-db.
- Query API is not SQL-first (unlike jOOQ and Kysely). SQL stays less visible.
- Runtime is heavier than a thin Kysely factory over a consumer-owned `pg` pool. Prisma 8 splits CLI and per-database libraries (`prisma` + `@prisma/orm-postgres`), which is more packaging than a per-schema npm library needs.
- Errors are Prisma's, not `pg` SQLSTATE on `error.code`. Trigger `55000` / `XQ001` would not be catchable the same way as option A.
- v7 vs v8 is a breaking CLI and client split on the same calendar day as this ADR. Choosing Prisma would pick a moving target (stay on 7 vs adopt 8 the day it shipped) without a live portfolio run to compare.

## Decision

**Option A: Kysely 0.29.10 with kysely-codegen 0.20.0, on `pg`.**

David Châu approved this ADR on 22 Dec 2026 and closed the draft's three open questions as follows:

1. **Package name:** `@experiencequality/xq-db-portfolio-kysely` on `https://npm.pkg.github.com` (not a stack-neutral `…-ts` name).
2. **First version:** `1.0.0`, matching `com.xq:xq-db-portfolio-jooq:1.0.0`.
3. **Runtime status:** the TypeScript package is **runtime-approved where `portfolio` is deployed**. Neon prod wiring for `portfolio` is a separate deferred decision.

### Package naming

- `@experiencequality/xq-db-portfolio-kysely` on GitHub Packages (`https://npm.pkg.github.com`), scope `@experiencequality`.
- Later schemas would follow the same pattern: `@experiencequality/xq-db-<schema>-kysely`. This mirrors `com.xq:xq-db-<schema>-jooq`.
- It stays distinct from the API client `@experiencequality/portfolio-service-client`.

### Package shape

- ESM only (`"type": "module"`), `"engines": { "node": ">=24" }`, `publishConfig.registry = "https://npm.pkg.github.com"`, and `exports` pointing at compiled `dist/*.js` + `*.d.ts`. This matches `openapi/portfolio-service/v1.0.0/nodejs/package.json` in xq-luthor.
- Exports:
  - the `DB` interface and table interfaces;
  - `createPortfolioDb(pool: pg.Pool): Kysely<DB>`, a small factory;
  - `XQ_DB_SQLSTATE = { APPEND_ONLY: '55000', ARCHIVED_ASSET: 'XQ001' }` with type guards;
  - `xqDbPins` holding `schema`, `minSchemaVersion`, `postgresImage` (`ghcr.io/experiencequality/xq-db-postgres:18.7-<sha>`) and `postgresImageLatest`. This is the npm form of the jar's `xq-db.properties`.
- Generated sources are **not committed**, as with jOOQ. They are generated, built and published in the workflow.

### Runtime and peer dependencies

- `peerDependencies`: `kysely` `^0.29.0` and `pg` `^8.0.0`. The consumer owns the pool, its lifecycle and its connection settings.
- `@types/pg` goes in `devDependencies`.
- No `postgres` (postgres.js) dependency, so there is only one driver.
- Peer ranges keep a single Kysely instance in the consumer, which matters for plugins and `instanceof` checks.

### Generation pipeline

1. `bash scripts/build-db.sh` builds the throwaway migrated DB (container `xq-db-ci`, `postgres`/`ci` on `localhost:5432/xq`), the same source jOOQ uses.
2. Run kysely-codegen with `--dialect postgres`, `--include-pattern 'portfolio.*'` and `--exclude-pattern 'portfolio.flyway_schema_history'`, and **without** `--default-schema`, so the keys stay `"portfolio.*"`.
3. Apply a small deterministic post-step that adds hand-written overrides kept in the repo:
   - `signed_units` insert and update type becomes `never`;
   - `direction` becomes `'ADD' | 'SUBTRACT'`.
4. Add the hand-written `factory`, `sqlstate` and `pins` modules, then run `tsc` to `dist/` and typecheck under `strict`.
5. CI on pull requests runs steps 1–4 and a smoke test against `xq-db-ci`. The smoke test covers a numeric round-trip as a string, `55000` on update/delete of history tables, and `XQ001` on an archived-asset insert.

The GHCR image is not the codegen source. It is built from the same `build-db.sh` output, but it is published only after `main` passes CI and is tagged by SHA. The throwaway DB reflects the pull request under test.

### Type and runtime rules

- **numeric(38,18):** always `string` in TypeScript. Never convert to `number`. Use a decimal library in consumer code if arithmetic is needed. Do not pass `--numeric-parser number`.
- **timestamptz(3):** `Date`, as `pg` returns it by default.
- **uuid:** `string`. IDs may be supplied by the client (`unit_transaction.id`) or default to `uuidv7()`.
- **bigint:** none in `portfolio`. If routine or exercise are added later, `int8` arrives as a string from `pg` by default.
- **Schema qualification:** generated keys are `"portfolio.<table>"`, so queries emit `"portfolio"."table"` whatever `search_path` is set. Consumers may still rely on the role default.
- **Append-only and XQ001:** these are enforced by the database, not by types. The package documents them and exports the SQLSTATE constants. Consumers catch `error.code === '55000'` or `'XQ001'`. Codegen does not remove update/delete builders, because Kysely has no per-table capability flags. The docs state that `unit_transaction`, `asset_price` and `fx_rate` are insert-and-select only.
- **Runtime use:** the package is allowed on the runtime classpath, unlike the jOOQ jars. Runtime connections use the consumer's own pool and credentials. Today `portfolio` is **not** wired for Neon prod: `scripts/migrate-prod.sh` accepts only `routine|exercise`, and the README Neon table lists only `routine` and `exercise` under production schemas.

### Versioning and manual publish

- Each schema package has its own semver, independent of the jOOQ jar versions. The first publish is `1.0.0`.
- Bump rules follow `docs/jooq-client-codegen.md`:
  - expand (additive schema) → minor;
  - contract or breaking change to the generated API → major;
  - tooling or codegen-only change → patch.
- The Flyway version is **not** the package version. It is recorded as `minSchemaVersion` in the pins.
- A new workflow, **Publish TS clients**, uses `workflow_dispatch` on `main` with inputs `schema` (portfolio), `version` and `dry_run` (default true). It needs `permissions: packages: write`.
- Flow: `build-db.sh` → codegen → build → `npm publish --dry-run` or `npm publish --access restricted`, with Node 24 and `registry-url: https://npm.pkg.github.com`. This follows `.github/workflows/publish-jooq-clients.yml` and xq-luthor `.github/workflows/publish-npm.yml`.
- Reject `SNAPSHOT`, `latest` and non-semver versions, as `scripts/publish-jooq-clients.sh` does. Never republish an existing version.
- Release from the same `main` commit whose image was published, so the embedded SHA pin points at a real image.

## Consequences

Positive:

- One typed, SQL-first client for runtime and tests, close to the jOOQ model.
- Precision-safe numeric strings, schema-qualified SQL, and direct SQLSTATE access.
- Thin package with consumer-owned `pg` pool.
- Reuses the xq-db build-db pipeline and its per-schema manual publish discipline.

Negative:

- Consumers add `kysely` and `pg` as dependencies.
- A post-step is needed for the generated column and `direction` overrides.
- Append-only rules are documented, not enforced by types.
- Generated output is not committed, so reviewing a schema change means reading the publish or CI artifacts.

Risks and mitigations:

- **kysely-codegen maintenance is slow** (last release Feb 2026). Pin exact versions in a lockfile. If it stalls, Kanel or a small catalog query can produce the same `DB` shape.
- **Kysely 0.x minor releases may break APIs.** Use a peer range and test upgrades in CI.
- **Runtime use before portfolio prod exists.** Document that runtime use targets the environments where `portfolio` is deployed. Prod wiring is a separate xq-db decision.
- **Duplicate Kysely copies** if a consumer pins an incompatible version. Declare peers and check with `npm ls kysely` in CI smoke tests.
