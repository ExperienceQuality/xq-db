plugins {
    id("xq.jooq-client")
}

base {
    archivesName.set("xq-db-routine-jooq")
}

description = "Generated jOOQ API for the routine schema"

xqJooq {
    schema.set("routine")
    packageName.set("com.xq.db.routine")
}
