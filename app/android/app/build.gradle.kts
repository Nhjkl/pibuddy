plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "dev.sean.pibuddy_app"
    compileSdk = 37 // flutter_local_notifications v23 要求 36+ (flutter 默认 36)
    ndkVersion = flutter.ndkVersion

    compileOptions {
        // flutter_local_notifications 需要 desugaring(java.time API)
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "dev.sean.pibuddy_app"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        // 只打 arm64:Flutter Gradle 插件默认放行 armeabi-v7a/arm64-v8a/x86_64,第三方插件(jni/datastore)自带
        // 的 so 会按这几个 ABI 全打进来(多 0.26MB)。插件已先填好列表,必须 clear()+add(),用 += 只会追加;
        // 临时换多架构(--target-platform 带多值)时同步放宽这里。
        ndk { abiFilters.clear(); abiFilters.add("arm64-v8a") }
    }

    buildTypes {
        release {
            // TODO: Add your own signing config for the release build.
            // Signing with the debug keys for now, so `flutter run --release` works.
            signingConfig = signingConfigs.getByName("debug")
        }
    }

    // so 压缩打包:libflutter.so + libapp.so 占包体 94%,默认原样 stored(便于直接 mmap),改成 deflate 后
    // APK 20.2MB → 9.5MB。代价:安装时解压到 data 区,装机占用多约 10MB,首次安装略慢。
    packaging { jniLibs { useLegacyPackaging = true } }
}

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.5")
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}
