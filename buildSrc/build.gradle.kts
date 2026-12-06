import java.util.Properties

plugins {
    `kotlin-dsl`
}

repositories {
    mavenCentral()
    gradlePluginPortal()
}

val versions =
    Properties().apply {
        rootDir.resolve("../versions.env").inputStream().use { load(it) }
    }
val jooqVersion: String =
    versions.getProperty("JOOQ_VERSION")?.trim()
        ?: error("JOOQ_VERSION missing from versions.env")

dependencies {
    implementation("org.jooq:jooq-codegen-gradle:$jooqVersion")
    implementation("org.jooq:jooq-meta:$jooqVersion")
    implementation("org.jooq:jooq-codegen:$jooqVersion")
}
