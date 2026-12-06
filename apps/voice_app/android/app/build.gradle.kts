plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val USB_TUNNEL_SERVER = "ws://127.0.0.1:9093/v1/voice/call"

android {
    namespace = "ai.baryon.baryon_voice"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "ai.baryon.baryon_voice"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = 29  // self-managed calls and microphone foreground services
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        buildConfigField("String", "DEFAULT_SERVER", "\"$USB_TUNNEL_SERVER\"")
    }

    buildFeatures {
        buildConfig = true
    }

    buildTypes {
        // Server address used until one is saved in 서버 설정. Release builds keep the USB tunnel
        // (`adb reverse tcp:9093 tcp:9093`), the only plain ws:// address their network policy allows.
        // Debug builds may point at a gateway on your tailnet instead, without putting the address in
        // the repository: VOICE_DEFAULT_SERVER=ws://<gateway-tailnet-ip>:9093/v1/voice/call flutter build apk --debug
        debug {
            val server = System.getenv("VOICE_DEFAULT_SERVER")?.trim().orEmpty()
                .ifEmpty { USB_TUNNEL_SERVER }
            require(Regex("^wss?://[^\"\\\\\\s]+$").matches(server)) { "VOICE_DEFAULT_SERVER must be a ws:// or wss:// URL" }
            buildConfigField("String", "DEFAULT_SERVER", "\"$server\"")
        }
        release {
            // TODO: Add your own signing config for the release build.
            // Signing with the debug keys for now, so `flutter run --release` works.
            signingConfig = signingConfigs.getByName("debug")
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

dependencies {
    implementation("com.squareup.okhttp3:okhttp:4.12.0")
    implementation("androidx.core:core:1.13.1")  // FileProvider for in-app updates
}
