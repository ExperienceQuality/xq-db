plugins {
    base
}

tasks.register("printJooqVersion") {
    group = "help"
    description = "Print JOOQ_VERSION from versions.env"
    doLast {
        println("JOOQ_VERSION=${xqVersions["JOOQ_VERSION"]}")
    }
}

/**
 * Regenerates all jOOQ clients and writes embedded xq-db.properties into each jar.
 * Requires the throwaway DB from scripts/build-db.sh (see scripts/codegen-jooq.sh).
 */
tasks.register("codegenJooq") {
    group = "build"
    description =
        "Run jOOQ codegen for routine, exercise, and portfolio and build jars with embedded xq-db.properties"
    dependsOn(
        ":client:routine-jooq:jar",
        ":client:exercise-jooq:jar",
        ":client:portfolio-jooq:jar",
    )
}
