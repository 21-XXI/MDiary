import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// 正式 release 签名从 android/key.properties 读取（已 gitignore，不入库）：
// storeFile / storePassword / keyAlias / keyPassword。缺省时回退 debug 签名，
// 仅用于内部安装测试，不能上架应用商店。
val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
val hasKeystoreFile = keystorePropertiesFile.exists()
if (hasKeystoreFile) {
    FileInputStream(keystorePropertiesFile).use { keystoreProperties.load(it) }
}
val hasReleaseSigning = hasKeystoreFile &&
    listOf("storeFile", "storePassword", "keyAlias", "keyPassword").all {
        !keystoreProperties.getProperty(it).isNullOrBlank()
    }
if (hasKeystoreFile && !hasReleaseSigning) {
    logger.warn("android/key.properties 缺少 storeFile/storePassword/keyAlias/keyPassword，回退 debug 签名")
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

    signingConfigs {
        create("release") {
            if (hasReleaseSigning) {
                keyAlias = keystoreProperties.getProperty("keyAlias")
                keyPassword = keystoreProperties.getProperty("keyPassword")
                // 相对路径按 android/app 解析；推荐在 key.properties 里写绝对路径。
                storeFile = file(keystoreProperties.getProperty("storeFile"))
                storePassword = keystoreProperties.getProperty("storePassword")
            }
        }
    }

    buildTypes {
        release {
            // 有完整 key.properties 用正式签名；否则回退 debug 签名，保证打包脚本可出测试包。
            signingConfig = if (hasReleaseSigning) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
        }
    }
}

// local_auth 要求 LaunchTheme 继承 AppCompat 主题（local_auth_android README）；
// 它通过 androidx.biometric 传递带入 appcompat，这里仍显式声明避免主题资源解析受传递依赖变动影响。
dependencies {
    implementation("androidx.appcompat:appcompat:1.7.1")
    // 导出系统分享用 androidx.core.content.FileProvider（appcompat 已传递带入，显式声明固定版本）。
    implementation("androidx.core:core:1.13.0")
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}
