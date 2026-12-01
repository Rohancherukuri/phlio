allprojects {
    repositories {
        google()
        mavenCentral()
    }
}

val newBuildDir: Directory =
    rootProject.layout.buildDirectory
        .dir("../../build")
        .get()
rootProject.layout.buildDirectory.value(newBuildDir)

subprojects {
    val newSubprojectBuildDir: Directory = newBuildDir.dir(project.name)
    project.layout.buildDirectory.value(newSubprojectBuildDir)
}
// Plugins built against an old Android SDK (geocoding_android uses 33) fail
// AGP 9's AAR metadata check: their AndroidX dependencies need 34+. Raise
// any library below Flutter's compileSdk (36) to it. This hook is set up
// before the plugins are configured, so it runs ahead of AGP's own checks.
subprojects {
    val raiseCompileSdk: Project.() -> Unit = {
        if (plugins.hasPlugin("com.android.library")) {
            extensions.findByName("android")?.withGroovyBuilder {
                val sdk = getProperty("compileSdk") as Int?
                if (sdk == null || sdk < 36) setProperty("compileSdk", 36)
            }
        }
    }
    if (name != "app") {
        if (state.executed) raiseCompileSdk() else afterEvaluate { raiseCompileSdk() }
    }
}
subprojects {
    project.evaluationDependsOn(":app")
}

// file_picker 11 and audio_session only apply the Kotlin plugin on AGP < 9:
// on AGP 9 they expect its built-in Kotlin, which Flutter keeps off
// (android.builtInKotlin=false). Without this their Kotlin never compiles
// ("cannot find symbol FilePickerPlugin"). Drop it once they handle both.
subprojects {
    if (name == "file_picker" || name == "audio_session") {
        pluginManager.withPlugin("com.android.library") {
            if (!pluginManager.hasPlugin("org.jetbrains.kotlin.android")) {
                pluginManager.apply("org.jetbrains.kotlin.android")
            }
        }
    }
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
