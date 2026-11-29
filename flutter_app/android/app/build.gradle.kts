import java.io.File
import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    keystoreProperties.load(FileInputStream(keystorePropertiesFile))
}

// CI sets this on tag pushes (and tool/build_release_apks.sh passes it through)
// so a publishable release can never be built with the debug key. A debug-signed
// APK has a different signature from every uploaded build, which Android reports
// as "App not installed as package appears to be invalid" when it is installed
// over an existing release-signed copy.
val requireReleaseSigning =
    (System.getenv("LECTUREGUARD_REQUIRE_RELEASE_SIGNING")
        ?: System.getenv("REQUIRE_RELEASE_SIGNING")
        ?: "false").equals("true", ignoreCase = true)

// storeFile in key.properties is resolved relative to android/app, the module
// directory Gradle's file() uses here (see the README example).
val releaseStoreFile: File? = if (keystorePropertiesFile.exists()) {
    val requiredKeys = listOf("storePassword", "keyPassword", "keyAlias", "storeFile")
    val missingKeys = requiredKeys.filter { keystoreProperties.getProperty(it).isNullOrBlank() }
    if (missingKeys.isNotEmpty()) {
        throw GradleException(
            "android/key.properties is incomplete (missing: ${missingKeys.joinToString()}). " +
                "Set storePassword, keyPassword, keyAlias and storeFile, or delete the file to " +
                "fall back to a debug-signed local build.",
        )
    }
    val storeFile = file(keystoreProperties.getProperty("storeFile"))
    if (!storeFile.isFile || storeFile.length() == 0L) {
        throw GradleException(
            "android/key.properties points at ${storeFile.path}, which is missing or empty. " +
                "Copy the upload keystore there (CI decodes ANDROID_KEYSTORE_BASE64 into " +
                "android/app/upload-keystore.jks).",
        )
    }
    storeFile
} else {
    if (requireReleaseSigning) {
        throw GradleException(
            "Release signing is required (REQUIRE_RELEASE_SIGNING=true) but android/key.properties " +
                "is missing. Configure ANDROID_KEYSTORE_BASE64, ANDROID_STORE_PASSWORD, " +
                "ANDROID_KEY_ALIAS and ANDROID_KEY_PASSWORD, then decode them exactly as " +
                ".github/workflows/flutter-ci.yml does before building a publishable APK.",
        )
    }
    // Never ship this APK: a debug-signed release cannot update a release-signed
    // install. Create android/key.properties (see the README) before publishing.
    // Printed at quiet level so the message survives `flutter build`'s Gradle
    // invocation.
    println(
        "WARNING: LectureGuard android/key.properties is missing; the release " +
            "APK is signed with the debug key and must not be published.",
    )
    null
}

android {
    namespace = "com.lectureguard.lecture_guard"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.lectureguard.lecture_guard"
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        // The debug config signs `flutter run` / `--debug` builds and also the
        // local release build used when android/key.properties is absent. Ask
        // for v1+v2+v3 there too, otherwise those artifacts stay v2-only (AGP
        // disables the JAR signature once minSdk >= 24) and strict OEM package
        // installers reject them as an invalid package.
        findByName("debug")?.apply {
            enableV1Signing = true
            enableV2Signing = true
            enableV3Signing = true
        }
        create("release") {
            if (releaseStoreFile != null) {
                keyAlias = keystoreProperties.getProperty("keyAlias")
                keyPassword = keystoreProperties.getProperty("keyPassword")
                storeFile = releaseStoreFile
                storePassword = keystoreProperties.getProperty("storePassword")
            }
            // Sign with every signature scheme the platform understands.
            // AGP only enables v2+ once minSdk reaches 24, and a v2-only APK is
            // rejected with "App not installed as package appears to be
            // invalid" by several OEM package installers and third-party file
            // managers. The v1 (JAR) signature costs a few hundred kilobytes
            // and makes the same artifact installable everywhere; v3/v4 add
            // key-rotation and `adb install --incremental` support.
            enableV1Signing = true
            enableV2Signing = true
            enableV3Signing = true
            enableV4Signing = true
        }
    }

    buildTypes {
        release {
            signingConfig = if (releaseStoreFile != null) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
            // R8 runs for every Flutter release build. The Flutter engine rules
            // are appended by the Flutter Gradle plugin; these app rules keep the
            // reflection-based Android dependencies (Room/WorkManager) working.
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

dependencies {
    // `LectureGuardApplication` implements `androidx.work.Configuration.Provider`
    // so WorkManager is created on demand instead of in
    // `androidx.startup.InitializationProvider`. The Flutter workmanager plugin
    // depends on WorkManager with `implementation`, so it is not on this
    // module's compile classpath; declare the same artifact (and version the
    // plugin resolves, see workmanager/android/build.gradle) to reach the API.
    implementation("androidx.work:work-runtime:2.9.0")
}

flutter {
    source = "../.."
}