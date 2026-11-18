plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("org.jetbrains.kotlin.plugin.compose")
}

// One version for every build: the PKGBUILD's.
val auspexVersion = rootDir.resolve("../pkgbuild/PKGBUILD").readLines()
    .first { it.startsWith("pkgver=") }.removePrefix("pkgver=").trim()

android {
    namespace = "app.auspex.android"
    compileSdk = 36

    defaultConfig {
        applicationId = "app.auspex.android"
        minSdk = 26
        targetSdk = 36
        versionCode = auspexVersion.split(".").fold(0) { acc, part -> acc * 100 + part.toInt() }
        versionName = auspexVersion
    }

    // The same agent the desktop app sends, straight from the source tree.
    sourceSets["main"].assets.srcDirs("../../src/agent")

    buildTypes {
        release {
            isMinifyEnabled = false
            // Signed with the debug key so the APK installs as is; a store
            // release would use its own key.
            signingConfig = signingConfigs.getByName("debug")
        }
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    buildFeatures { compose = true }
    packaging { resources { excludes += listOf("/META-INF/{AL2.0,LGPL2.1}", "META-INF/versions/9/OSGI-INF/MANIFEST.MF") } }
}

kotlin {
    compilerOptions { jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17) }
}

dependencies {
    val composeBom = platform("androidx.compose:compose-bom:2025.06.00")
    implementation(composeBom)
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.material:material-icons-core")
    implementation("androidx.activity:activity-compose:1.10.1")
    implementation("androidx.lifecycle:lifecycle-viewmodel-compose:2.9.1")
    implementation("androidx.lifecycle:lifecycle-runtime-compose:2.9.1")
    // SSH in pure Java; Android has no ssh command to run.
    implementation("com.github.mwiede:jsch:0.2.25")
}
