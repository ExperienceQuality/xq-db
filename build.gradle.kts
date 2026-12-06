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
