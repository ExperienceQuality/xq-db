import org.gradle.api.publish.maven.MavenPublication
import java.net.URLClassLoader
import java.sql.Driver
import java.util.Properties as JavaProperties

plugins {
    `java-library`
    `maven-publish`
    id("org.jooq.jooq-codegen-gradle")
}

group = "com.xq"
version = providers.gradleProperty("xqDbClientVersion").orElse("0.0.0-SNAPSHOT").get()

java {
    toolchain {
        languageVersion.set(JavaLanguageVersion.of(21))
    }
    withSourcesJar()
}

repositories {
    mavenCentral()
}

val jooqVersion: String =
    xqVersions["JOOQ_VERSION"]
        ?: error("JOOQ_VERSION missing from versions.env")

val pgVersion: String =
    xqVersions["PG_VERSION"]
        ?: error("PG_VERSION missing from versions.env")

/** JDBC driver used only for jOOQ codegen against the throwaway migrated DB. */
val postgresJdbcVersion = "42.7.7"

val postgresImageRepo = "ghcr.io/experiencequality/xq-db-postgres"

val xqJooq = extensions.create<XqJooqClientExtension>("xqJooq")

dependencies {
    api("org.jooq:jooq:$jooqVersion")
    jooqCodegen("org.postgresql:postgresql:$postgresJdbcVersion")
}

// Official plugin registers outputs when directory is left default; we pin the path and wire it.
val jooqGeneratedDir = layout.buildDirectory.dir("generated-sources/jooq")
val generatedResourcesDir = layout.buildDirectory.dir("generated-resources")
sourceSets.named("main") {
    java.srcDir(jooqGeneratedDir)
    resources.srcDir(generatedResourcesDir)
}
tasks.named("compileJava") {
    dependsOn("jooqCodegen")
}

/**
 * Writes classpath `xq-db.properties` (schema, min Flyway version, image tags) for consumers.
 * Requires the throwaway migrated DB from [scripts/build-db.sh]. Generated only — not committed.
 */
val writeXqDbProperties =
    tasks.register("writeXqDbProperties") {
        group = "build"
        description =
            "Query flyway_schema_history and write embedded xq-db.properties for this client jar"

        val schemaProvider = xqJooq.schema
        val propertiesFile = generatedResourcesDir.map { it.file("xq-db.properties") }
        val jdbcUrlProvider =
            providers
                .gradleProperty("xqJooqUrl")
                .orElse(providers.environmentVariable("XQ_JOOQ_JDBC_URL"))
                .orElse("jdbc:postgresql://localhost:5432/xq")
        val jdbcUserProvider =
            providers
                .gradleProperty("xqJooqUser")
                .orElse(providers.environmentVariable("XQ_JOOQ_JDBC_USER"))
                .orElse("postgres")
        val jdbcPasswordProvider =
            providers
                .gradleProperty("xqJooqPassword")
                .orElse(providers.environmentVariable("XQ_JOOQ_JDBC_PASSWORD"))
                .orElse("ci")
        val gitShaProvider =
            providers
                .gradleProperty("xqDbGitSha")
                .orElse(providers.environmentVariable("XQ_DB_GIT_SHA"))
                .orElse(providers.environmentVariable("GITHUB_SHA"))
                .orElse("")

        inputs.property("schema", schemaProvider)
        inputs.property("pgVersion", pgVersion)
        inputs.property("jdbcUrl", jdbcUrlProvider)
        inputs.property("jdbcUser", jdbcUserProvider)
        inputs.property("gitShaOverride", gitShaProvider)
        outputs.file(propertiesFile)

        val codegenClasspath = configurations.named("jooqCodegen")
        val projectDir = rootProject.layout.projectDirectory.asFile

        doLast {
            val schema =
                schemaProvider.orNull
                    ?: error("${project.path}: set xqJooq.schema before writeXqDbProperties")
            require(schema.matches(Regex("^[a-z][a-z0-9_]*$"))) {
                "${project.path}: invalid schema name '$schema'"
            }

            val jdbcUrl = jdbcUrlProvider.get()
            val jdbcUser = jdbcUserProvider.get()
            val jdbcPassword = jdbcPasswordProvider.get()
            val gitSha =
                gitShaProvider.get().ifBlank {
                    val proc =
                        ProcessBuilder("git", "rev-parse", "HEAD")
                            .directory(projectDir)
                            .redirectErrorStream(true)
                            .start()
                    val out = proc.inputStream.bufferedReader().readText().trim()
                    val code = proc.waitFor()
                    if (code != 0 || out.isBlank()) {
                        error(
                            "${project.path}: could not resolve git SHA " +
                                "(set XQ_DB_GIT_SHA / GITHUB_SHA / -PxqDbGitSha). git: $out",
                        )
                    }
                    out
                }

            val minSchemaVersion =
                queryMaxFlywayVersion(
                    classpath = codegenClasspath.get().files,
                    jdbcUrl = jdbcUrl,
                    jdbcUser = jdbcUser,
                    jdbcPassword = jdbcPassword,
                    schema = schema,
                    projectPath = project.path,
                )

            val out = propertiesFile.get().asFile
            out.parentFile.mkdirs()
            out.writeText(
                buildString {
                    appendLine("xq.db.schema=$schema")
                    appendLine("xq.db.min.schema.version=$minSchemaVersion")
                    appendLine(
                        "xq.db.postgres.image=$postgresImageRepo:$pgVersion-$gitSha",
                    )
                    appendLine(
                        "xq.db.postgres.image.latest=$postgresImageRepo:$pgVersion-latest",
                    )
                },
            )
            logger.lifecycle(
                "${project.path}: wrote ${out.name} " +
                    "(schema=$schema min=$minSchemaVersion sha=$gitSha)",
            )
        }
    }

tasks.named<ProcessResources>("processResources") {
    dependsOn(writeXqDbProperties)
}

// sourcesJar is required by maven-publish (withSourcesJar); it reads generated dirs
// without an automatic edge to jooqCodegen / writeXqDbProperties.
tasks.named("sourcesJar") {
    dependsOn("jooqCodegen", writeXqDbProperties)
}

publishing {
    publications {
        create<MavenPublication>("maven") {
            from(components["java"])
            // Project name is routine-jooq / exercise-jooq; Maven coords are xq-db-*-jooq.
            // Do not read archivesName here — subproject sets it after this convention runs.
            artifactId = "xq-db-${project.name}"
        }
    }
    repositories {
        maven {
            name = "GitHubPackages"
            url = uri("https://maven.pkg.github.com/ExperienceQuality/xq-db")
            credentials {
                username = providers.environmentVariable("GITHUB_ACTOR").orNull
                password = providers.environmentVariable("GITHUB_TOKEN").orNull
            }
        }
    }
}

/**
 * Defaults match [scripts/build-db.sh]: container `xq-db-ci`, DB `xq` on localhost:5432,
 * superuser `postgres` / password `ci`. Override with Gradle properties
 * `xqJooqUrl`, `xqJooqUser`, `xqJooqPassword` or env `XQ_JOOQ_JDBC_URL` / `XQ_JOOQ_JDBC_USER` /
 * `XQ_JOOQ_JDBC_PASSWORD`.
 */
jooq {
    delayedConfiguration {
        val schemaName =
            xqJooq.schema.orNull
                ?: error("${project.path}: set xqJooq.schema (e.g. \"routine\")")
        val pkg =
            xqJooq.packageName.orNull
                ?: error("${project.path}: set xqJooq.packageName (e.g. \"com.xq.db.routine\")")

        val jdbcUrl =
            providers
                .gradleProperty("xqJooqUrl")
                .orElse(providers.environmentVariable("XQ_JOOQ_JDBC_URL"))
                .orElse("jdbc:postgresql://localhost:5432/xq")
                .get()
        val jdbcUser =
            providers
                .gradleProperty("xqJooqUser")
                .orElse(providers.environmentVariable("XQ_JOOQ_JDBC_USER"))
                .orElse("postgres")
                .get()
        val jdbcPassword =
            providers
                .gradleProperty("xqJooqPassword")
                .orElse(providers.environmentVariable("XQ_JOOQ_JDBC_PASSWORD"))
                .orElse("ci")
                .get()

        jdbc {
            setDriver("org.postgresql.Driver")
            setUrl(jdbcUrl)
            setUser(jdbcUser)
            setPassword(jdbcPassword)
        }
        generator {
            setName("org.jooq.codegen.DefaultGenerator")
            database {
                setName("org.jooq.meta.postgres.PostgresDatabase")
                setInputSchema(schemaName)
                setExcludes("flyway_schema_history")
                forcedTypes {
                    // Per-schema columns differ; ignoreUnused avoids noise when a type is absent.
                    forcedType {
                        setName("UUID")
                        setIncludeTypes("(?i)UUID")
                        isIgnoreUnused = true
                    }
                    forcedType {
                        setName("OFFSETDATETIME")
                        setIncludeTypes(
                            "(?i)TIMESTAMP(\\([0-9]+\\))? WITH TIME ZONE|TIMESTAMPTZ(\\([0-9]+\\))?",
                        )
                        isIgnoreUnused = true
                    }
                    forcedType {
                        setName("DECIMAL")
                        setIncludeTypes(
                            "(?i)NUMERIC(\\([0-9]+(,\\s*[0-9]+)?\\))?|DECIMAL(\\([0-9]+(,\\s*[0-9]+)?\\))?",
                        )
                        isIgnoreUnused = true
                    }
                }
            }
            generate {
                isDeprecated = false
                isRecords = true
                isIndexes = true
                isKeys = true
                isDaos = false
                isPojos = false
                isJavaTimeTypes = true
                isFluentSetters = false
            }
            target {
                setPackageName(pkg)
                setDirectory(jooqGeneratedDir.get().asFile.path)
            }
        }
    }
}

/**
 * Reads max successful Flyway version for [schema] via JDBC.
 * Fails with a clear message when the throwaway DB is down or unreachable.
 */
fun queryMaxFlywayVersion(
    classpath: Set<java.io.File>,
    jdbcUrl: String,
    jdbcUser: String,
    jdbcPassword: String,
    schema: String,
    projectPath: String,
): Int {
    val urls = classpath.map { it.toURI().toURL() }.toTypedArray()
    // Do not close this loader: closing mid-failure unloads JDBC classes and masks the real error.
    val loader = URLClassLoader(urls, ClassLoader.getPlatformClassLoader())
    val driver =
        Class
            .forName("org.postgresql.Driver", true, loader)
            .getDeclaredConstructor()
            .newInstance() as Driver
    val info =
        JavaProperties().apply {
            setProperty("user", jdbcUser)
            setProperty("password", jdbcPassword)
        }
    val sql =
        """
        select coalesce(max(cast(version as integer)), 0)
        from $schema.flyway_schema_history
        where success and version is not null
        """.trimIndent()
    try {
        driver.connect(jdbcUrl, info).use { conn ->
            requireNotNull(conn) {
                "$projectPath: postgres driver returned null connection to $jdbcUrl"
            }
            conn.createStatement().use { st ->
                st.executeQuery(sql).use { rs ->
                    check(rs.next()) {
                        "$projectPath: empty result querying $schema.flyway_schema_history"
                    }
                    return rs.getInt(1)
                }
            }
        }
    } catch (e: Exception) {
        throw org.gradle.api.GradleException(
            "$projectPath: cannot read Flyway version for schema '$schema' at $jdbcUrl. " +
                "Start the throwaway DB first: bash scripts/build-db.sh. Cause: ${e.message}",
            e,
        )
    }
}
