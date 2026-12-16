import com.google.gms.googleservices.GoogleServicesPlugin.MissingGoogleServicesStrategy
import java.util.Properties

plugins {
    id("com.android.application")
    // Firebase config from android/app/google-services.json (kept out of git).
    id("com.google.gms.google-services")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Builds without google-services.json (CI, other PCs) still work: push notifications are
// simply off in that build (the app checks and carries on without them).
googleServices {
    missingGoogleServicesStrategy = MissingGoogleServicesStrategy.WARN
}

// Upload key for Google Play, from android/key.properties (git-ignored, never committed):
//   storeFile=C:/Users/<you>/upload-keystore.jks
//   storePassword=<ANDROID_KEYSTORE_PASSWORD>
//   keyAlias=upload
//   keyPassword=<ANDROID_KEY_PASSWORD>
val uploadKey: Properties? =
    rootProject.file("key.properties").takeIf { it.exists() }?.let { f ->
        Properties().apply { f.inputStream().use { load(it) } }
    }
if (uploadKey == null) {
    logger.warn("android/key.properties not found: release builds are signed with the debug key (not for Google Play).")
}

android {
    namespace = "ke.dukapos.duka_pos"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "ke.dukapos.duka_pos"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        // Project decision: Android 7.0 (API 24) and newer. Written explicitly so a
        // Flutter upgrade that changes its default shows up as a visible diff.
        minSdk = 24
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (uploadKey != null) {
            create("release") {
                keyAlias = uploadKey.getProperty("keyAlias")
                keyPassword = uploadKey.getProperty("keyPassword")
                storeFile = file(uploadKey.getProperty("storeFile"))
                storePassword = uploadKey.getProperty("storePassword")
            }
        }
    }

    buildTypes {
        release {
            // Google Play: signed with the upload key from android/key.properties. Without that
            // file (CI test builds, other PCs) the debug key is used: fine for testers, but Play
            // refuses those uploads, so nothing debug-signed can reach the store by mistake.
            signingConfig =
                if (uploadKey != null) signingConfigs.getByName("release") else signingConfigs.getByName("debug")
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
