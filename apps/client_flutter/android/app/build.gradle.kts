plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.mdiary.mdiary"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // 与 macOS Bundle ID 一致（Runner/Configs/AppInfo.xcconfig: com.mdiary.mdiary）。
        applicationId = "com.mdiary.mdiary"
        // Flutter 3.47 默认：minSdk 24 / targetSdk 36 / compileSdk 36（sqlite3_flutter_libs、
        // flutter_secure_storage、desktop_drop、pasteboard 均支持 Android，见 .flutter-plugins-dependencies）。
        // 平板与手机共用同一 APK（§11.1：不做平板专属产物，差异只在响应式断点）。
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    buildTypes {
        release {
            // 正式上架/分发前的 release 签名（keystore + key.properties）待做；
            // 现阶段沿用 debug 签名，保证 `flutter build apk --release` 能出可安装包。
            // 见 docs/manual-test-desktop.md 与 docs/project.md §11.6 Android 行。
            signingConfig = signingConfigs.getByName("debug")
        }
    }
}

// local_auth 要求 LaunchTheme 继承 AppCompat 主题（local_auth_android README）；
// 它通过 androidx.biometric 传递带入 appcompat，这里仍显式声明避免主题资源解析受传递依赖变动影响。
dependencies {
    implementation("androidx.appcompat:appcompat:1.7.1")
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}
