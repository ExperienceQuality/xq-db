plugins {
    id("xq.jooq-client")
}

base {
    archivesName.set("xq-db-portfolio-jooq")
}

description = "Generated jOOQ API for the portfolio schema"

xqJooq {
    schema.set("portfolio")
    packageName.set("com.xq.db.portfolio")
}