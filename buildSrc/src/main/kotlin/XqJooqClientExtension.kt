import org.gradle.api.provider.Property

interface XqJooqClientExtension {
    /** Postgres schema to introspect (`routine` or `exercise`). */
    val schema: Property<String>

    /** Generated Java package (e.g. `com.xq.db.routine`). */
    val packageName: Property<String>
}
