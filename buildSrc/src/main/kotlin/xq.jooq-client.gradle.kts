import org.gradle.api.publish.maven.MavenPublication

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

/** JDBC driver used only for jOOQ codegen against the throwaway migrated DB. */
val postgresJdbcVersion = "42.7.7"

val xqJooq = extensions.create<XqJooqClientExtension>("xqJooq")

dependencies {
    api("org.jooq:jooq:$jooqVersion")
    jooqCodegen("org.postgresql:postgresql:$postgresJdbcVersion")
}

// Official plugin registers outputs when directory is left default; we pin the path and wire it.
val jooqGeneratedDir = layout.buildDirectory.dir("generated-sources/jooq")
sourceSets.named("main") {
    java.srcDir(jooqGeneratedDir)
}
tasks.named("compileJava") {
    dependsOn("jooqCodegen")
}

publishing {
    publications {
        create<MavenPublication>("maven") {
            from(components["java"])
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
