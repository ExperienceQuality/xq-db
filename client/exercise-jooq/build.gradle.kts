plugins {
    id("xq.jooq-client")
}

base {
    archivesName.set("xq-db-exercise-jooq")
}

description = "Generated jOOQ API for the exercise schema"

xqJooq {
    schema.set("exercise")
    packageName.set("com.xq.db.exercise")
}
