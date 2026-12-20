import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val keystoreProps = Properties()
val keystorePropsFile = rootProject.file("key.properties")
val hasKeyProperties = keystorePropsFile.exists()
if (hasKeyProperties) {
    keystorePropsFile.inputStream().use { keystoreProps.load(it) }
}

val envKeystorePath = System.getenv("AVP_KEYSTORE_PATH")
val envStorePassword = System.getenv("AVP_STORE_PASSWORD")
val envKeyAlias = System.getenv("AVP_KEY_ALIAS")
val envKeyPassword = System.getenv("AVP_KEY_PASSWORD")
val hasEnvSigning = !envKeystorePath.isNullOrBlank() &&
    !envStorePassword.isNullOrBlank() &&
    !envKeyAlias.isNullOrBlank() &&
    !envKeyPassword.isNullOrBlank() &&
    file(envKeystorePath).exists()

android {
    namespace = "com.avpocket.av_pocket"
    compileSdk = 36
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.avpocket.av_pocket"
        minSdk = 26
        targetSdk = 35
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        ndk {
            abiFilters += listOf("arm64-v8a", "armeabi-v7a")
        }
    }

    signingConfigs {
        if (hasKeyProperties) {
            create("release") {
                val sf = keystoreProps.getProperty("storeFile")
                if (!sf.isNullOrBlank()) storeFile = file(sf)
                storePassword = keystoreProps.getProperty("storePassword")
                keyAlias = keystoreProps.getProperty("keyAlias")
                keyPassword = keystoreProps.getProperty("keyPassword")
            }
        } else if (hasEnvSigning) {
            create("release") {
                storeFile = file(envKeystorePath!!)
                storePassword = envStorePassword
                keyAlias = envKeyAlias
                keyPassword = envKeyPassword
            }
        }
    }

    buildTypes {
        release {
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
            signingConfig = if (hasKeyProperties || hasEnvSigning) {
                signingConfigs.getByName("release")
            } else {
                // Falls back to debug signing when no custom keystore is configured.
                signingConfigs.getByName("debug")
            }
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}
