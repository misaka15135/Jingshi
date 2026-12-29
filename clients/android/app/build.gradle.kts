plugins {
    id("com.android.application")
    id("dev.flutter.flutter-gradle-plugin")
}

val keyDir = System.getenv("JINGSHI_SIGNING_DIR")?.let { file(it) }

android {
    namespace = "app.jingshi.jingshi"
    compileSdk = 37
    ndkVersion = flutter.ndkVersion

    compileOptions {
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    defaultConfig {
        applicationId = "app.jingshi.jingshi"
        minSdk = maxOf(24, flutter.minSdkVersion)
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }
    if (keyDir != null) {
        signingConfigs {
            create("localRelease") {
                storeFile = keyDir.resolve("jingshi.p12")
                storePassword = keyDir.resolve("key.pass").readText().trim()
                keyAlias = "jingshi"
                keyPassword = storePassword
            }
        }
        buildTypes {
            release {
                signingConfig = signingConfigs.getByName("localRelease")
                if (System.getenv("JINGSHI_BENCH") == "1") {
                    applicationIdSuffix = ".bench"
                }
            }
        }
    }
    buildTypes {
        debug { applicationIdSuffix = ".qa" }
    }
    packaging {
        jniLibs {
            // Only publish architectures for which Flutter includes a runtime.
            excludes += listOf("**/armeabi-v7a/*.so", "**/x86/*.so")
        }
    }
    androidResources { noCompress += "onnx" }
}
kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}
flutter { source = "../.." }
dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.5")
}
