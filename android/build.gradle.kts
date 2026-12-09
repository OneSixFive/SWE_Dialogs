plugins {
    id("com.android.application") version "8.13.2"
    id("org.jetbrains.kotlin.android") version "2.2.21"
    id("org.jetbrains.kotlin.plugin.compose") version "2.2.21"
    id("org.jetbrains.kotlin.plugin.serialization") version "2.2.21"
}

android {
    namespace = "se.jaha.android"
    compileSdk = 36

    defaultConfig {
        applicationId = "se.jaha.android"
        minSdk = 28
        targetSdk = 36
        versionCode = 1
        versionName = "0.1"

        val backendUrl = providers.gradleProperty("jahaBackendUrl")
            .orElse("https://svenska-api.dima-ib.xyz:8443").get()
        val googleClientId = providers.gradleProperty("jahaGoogleClientId")
            .orElse("188787889453-dbh710ki2ne15udp160u9k59a9afhb9o.apps.googleusercontent.com").get()
        require(Regex("https://[A-Za-z0-9.-]+(:[0-9]+)?").matches(backendUrl))
        require(googleClientId.isEmpty() || Regex("[A-Za-z0-9._-]+\\.apps\\.googleusercontent\\.com").matches(googleClientId))
        buildConfigField("String", "BACKEND_URL", "\"$backendUrl\"")
        buildConfigField("String", "GOOGLE_CLIENT_ID", "\"$googleClientId\"")
    }

    buildTypes {
        debug {
            // Test sign-in for emulator runs. The secret comes from the developer's
            // ~/.gradle/gradle.properties (never committed) and only debug builds get it.
            val devSecret = providers.gradleProperty("jahaDevLoginSecret").orElse("").get()
            require(devSecret.isEmpty() || Regex("[A-Za-z0-9_-]{32,256}").matches(devSecret))
            buildConfigField("String", "DEV_LOGIN_SECRET", "\"$devSecret\"")
        }
        release {
            buildConfigField("String", "DEV_LOGIN_SECRET", "\"\"")
        }
    }

    buildFeatures {
        buildConfig = true
        compose = true
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}

kotlin {
    jvmToolchain(21)
    compilerOptions {
        jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17)
    }
}

dependencies {
    val composeBom = platform("androidx.compose:compose-bom:2025.06.00")
    implementation(composeBom)
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.foundation:foundation")
    implementation("androidx.compose.material3:material3")
    debugImplementation("androidx.compose.ui:ui-tooling")
    implementation("androidx.compose.ui:ui-tooling-preview")

    implementation("androidx.activity:activity-ktx:1.10.1")
    implementation("androidx.activity:activity-compose:1.10.1")
    implementation("androidx.lifecycle:lifecycle-runtime-ktx:2.9.4")
    implementation("androidx.lifecycle:lifecycle-runtime-compose:2.9.4")
    implementation("androidx.lifecycle:lifecycle-viewmodel-compose:2.9.4")
    implementation("androidx.navigation:navigation-compose:2.9.0")

    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.10.2")
    implementation("org.jetbrains.kotlinx:kotlinx-serialization-json:1.9.0")
    implementation("com.squareup.okhttp3:okhttp:4.12.0")

    implementation("androidx.credentials:credentials:1.5.0")
    implementation("androidx.credentials:credentials-play-services-auth:1.5.0")
    implementation("com.google.android.libraries.identity.googleid:googleid:1.1.1")
}
