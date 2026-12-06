import org.gradle.api.Project
import java.util.Properties

/**
 * Loads key=value pins from the repository-root [versions.env].
 */
fun Project.loadXqVersions(): Map<String, String> {
    val file = rootProject.file("versions.env")
    require(file.isFile) { "missing ${file.absolutePath}" }
    val props = Properties()
    file.inputStream().use { props.load(it) }
    return props.entries.associate { (k, v) -> k.toString() to v.toString().trim() }
}

val Project.xqVersions: Map<String, String>
    get() =
        extensions.extraProperties.run {
            if (has("xqVersions")) {
                @Suppress("UNCHECKED_CAST")
                get("xqVersions") as Map<String, String>
            } else {
                loadXqVersions().also { set("xqVersions", it) }
            }
        }
