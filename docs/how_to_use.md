# How to use xq-db jOOQ clients

Consumer guide for the published schema jars. Design / codegen details: [`jooq-client-codegen.md`](jooq-client-codegen.md).

Adoption is **optional and owned by each service**. This repo ships the jars and pins; it does not require consumers to migrate on a fixed schedule.

## What you get

| Artifact | Maven coordinates | Package |
|----------|-------------------|---------|
| Routine client | `com.xq:xq-db-routine-jooq` | `com.xq.db.routine` |
| Exercise client | `com.xq:xq-db-exercise-jooq` | `com.xq.db.exercise` |
| Portfolio client | `com.xq:xq-db-portfolio-jooq` | `com.xq.db.portfolio` |

Each jar includes:

- Generated jOOQ `Tables` / `Records` for that schema (no DAOs)
- Classpath-root `xq-db.properties` with image SHA + minimum Flyway version for that publish

Each schema has its **own semver**. Bump only the coordinate you need; types and pins move with that jar. Do not treat the git SHA as the Maven version.

## Add the dependency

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
    // Prefer jOOQ core + your existing DataSource; spring-boot-starter-jooq is optional.
    implementation 'org.jooq:jooq'  // version may come from the client’s transitive dep
}
```

Same credential pattern as [jvm-test-kit](https://github.com/ExperienceQuality/jvm-test-kit): supply `GITHUB_ACTOR` + `GITHUB_TOKEN` at runtime (`packages: read` in CI). Do not commit tokens or rely on `mavenLocal()` in production builds.

## Embedded pins

Each jar ships classpath-root `xq-db.properties`:

| Property | Purpose |
|----------|---------|
| `xq.db.schema` | Schema name (`routine` / `exercise`) |
| `xq.db.min.schema.version` | Floor for `SchemaVersionGuard` (Flyway max at publish) |
| `xq.db.postgres.image` | Immutable SHA tag — use in **CI / reproducible tests** |
| `xq.db.postgres.image.latest` | Floating `18.7-latest` — **local/dev only** |

Load with `@PropertySource("classpath:xq-db.properties")` once the jar is on the classpath. Prefer the jar resource over a hand-copied `src/main/resources/xq-db.properties` so bumping the client updates pins together.

Wire `SchemaVersionGuard` / Testcontainers to `xq.db.min.schema.version` and `xq.db.postgres.image`. Override to `xq.db.postgres.image.latest` only for local convenience.

**Pin key note:** the jar uses `xq.db.min.schema.version`. Some services still use an older `xq.db.schema.min-version` key — remap if/when you adopt the jar.

## Using generated types

Keep query ownership in the service. Typical Spring JDBC setup:

1. Keep your existing Hikari/`DataSource` (`hikari.schema` / `search_path` as today).
2. Build a jOOQ `DSLContext` from that `DataSource` when you want typed SQL.
3. Import `com.xq.db.<schema>.Tables` / table classes and write queries in the service.

Example sketch (routine):

```java
import static com.xq.db.routine.Tables.ROUTINES;

DSLContext dsl = DSL.using(dataSource, SQLDialect.POSTGRES);

var rows = dsl.selectFrom(ROUTINES)
    .where(ROUTINES.ARCHIVED_AT.isNull())
    .fetch();
```

You can adopt the jar for **pins only** first and keep string `JdbcClient` SQL until you choose to rewrite queries.

## Related docs

- README: publish workflow, Neon, migrate prod, test image
- [`jooq-client-codegen.md`](jooq-client-codegen.md): why semver + embedded SHA, codegen pipeline
