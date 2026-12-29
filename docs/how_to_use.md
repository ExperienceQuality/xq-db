# How to use xq-db jOOQ clients

Test-only consumer guide for the published schema jars. Design / codegen details: [`jooq-client-codegen.md`](jooq-client-codegen.md).

**TypeScript (portfolio):** runtime + tests — see [`how_to_use_kysely.md`](how_to_use_kysely.md).

**Python (portfolio):** runtime + tests — see [`how_to_use_sqlalchemy.md`](how_to_use_sqlalchemy.md).

The jOOQ clients are **test-only**. They are not a runtime dependency of any service. Production data access stays in the service: Spring `JdbcClient` for `xq-svc-routine` and `xq-svc-exercice`, Spring Data JPA for `xq-svc-portfolio`.

## What you get

| Artifact | Maven coordinates | Package |
|----------|-------------------|---------|
| Routine client | `com.xq:xq-db-routine-jooq` | `com.xq.db.routine` |
| Exercise client | `com.xq:xq-db-exercise-jooq` | `com.xq.db.exercise` |
| Portfolio client | `com.xq:xq-db-portfolio-jooq` | `com.xq.db.portfolio` |

Each jar includes:

- Generated jOOQ `Tables` / `Records` for that schema (no DAOs)
- Classpath-root `xq-db.properties` with image SHA + minimum Flyway version for that publish

Each schema has its **own semver**. Bump only the **test** coordinate you need; types and pins move with that jar. Do not treat the git SHA as the Maven version.

## Add the dependency

Registry: `https://maven.pkg.github.com/ExperienceQuality/xq-db`

Pin an **exact semver**. Do not use Maven/Gradle floating versions (`latest`, `1.+`, `SNAPSHOT`). Use `testImplementation` only.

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
    testImplementation 'com.xq:xq-db-routine-jooq:1.0.0'   // or xq-db-exercise-jooq / xq-db-portfolio-jooq
    // jOOQ core comes transitively from the client; keep it on the test classpath only.
}
```

Same credential pattern as [jvm-test-kit](https://github.com/ExperienceQuality/jvm-test-kit): supply `GITHUB_ACTOR` + `GITHUB_TOKEN` at runtime (`packages: read` in CI). Do not commit tokens.

## Test database connection

**TEST ONLY — never production.** There is **no shared Neon nonprod branch**; tests use the GHCR migrated image. Role names, passwords, JDBC URL, and `docker run` smoke steps are canonical in the README **[Test image (GHCR)](../README.md#test-image-ghcr)** section.

| Setting | Value |
|---------|--------|
| JDBC URL | `jdbc:postgresql://localhost:5432/xq` (or the host/port Testcontainers maps) |
| App user (portfolio) | `portfolio_app` / `portfolio_app_test` |
| Schema | `search_path` on the app role is `portfolio` — use `portfolio.asset` or unqualified `asset` when connected as `portfolio_app` |

### Testcontainers (pin the immutable image)

In **CI and reproducible tests**, use `xq.db.postgres.image` from the jOOQ jar’s `xq-db.properties` (SHA tag). Use `xq.db.postgres.image.latest` (`18.7-latest`) only for occasional local runs.

```java
import org.testcontainers.containers.PostgreSQLContainer;
import org.testcontainers.utility.DockerImageName;

// e.g. ghcr.io/experiencequality/xq-db-postgres:18.7-<git-sha> from xq.db.postgres.image
String image = /* load from classpath xq-db.properties */;

try (PostgreSQLContainer<?> db = new PostgreSQLContainer<>(
        DockerImageName.parse(image).asCompatibleSubstituteFor("postgres"))
        .withDatabaseName("xq")
        .withUsername("portfolio_app")
        .withPassword("portfolio_app_test")) {
    db.start();
    String jdbcUrl = db.getJdbcUrl(); // same DB; use portfolio_app credentials
    // ...
}
```

`portfolio_app` can read and write portfolio tables; `unit_transaction`, `asset_price`, and `fx_rate` stay append-only via triggers (see README).

## Embedded pins

Each jar ships classpath-root `xq-db.properties` for **tests** (Testcontainers image pin and schema-version guard):

| Property | Purpose |
|----------|---------|
| `xq.db.schema` | Schema name (`routine` / `exercise` / `portfolio`) |
| `xq.db.min.schema.version` | Floor for `SchemaVersionGuard` (Flyway max at publish) |
| `xq.db.postgres.image` | Immutable SHA tag — use in **CI / reproducible tests** |
| `xq.db.postgres.image.latest` | Floating `18.7-latest` — **local test runs only** |

Load with `@PropertySource("classpath:xq-db.properties")` from the **test** classpath. Prefer the jar resource over a hand-copied `src/test/resources/xq-db.properties` so bumping the test client updates pins together.

Wire `SchemaVersionGuard` / Testcontainers to `xq.db.min.schema.version` and `xq.db.postgres.image`. Override to `xq.db.postgres.image.latest` only for local convenience.

**Pin key note:** the jar uses `xq.db.min.schema.version`. Some services still use an older `xq.db.schema.min-version` key — remap in tests if/when you take the jar.

## Using generated types in tests

Keep production query ownership in the service (`JdbcClient` or Spring Data JPA). In tests, import `com.xq.db.<schema>.Tables` for typed assertions or fixtures against the throwaway / Testcontainers database.

Example sketch (routine, test):

```java
import static com.xq.db.routine.Tables.ROUTINES;
import static org.assertj.core.api.Assertions.assertThat;

DSLContext dsl = DSL.using(testDataSource, SQLDialect.POSTGRES);

var ids = dsl.select(ROUTINES.ID)
    .from(ROUTINES)
    .where(ROUTINES.ARCHIVED_AT.isNull())
    .fetch(ROUTINES.ID);

assertThat(ids).isNotEmpty();
```

## Related docs

- README: publish workflow, Neon, migrate prod, test image
- [`jooq-client-codegen.md`](jooq-client-codegen.md): why semver + embedded SHA, codegen pipeline
