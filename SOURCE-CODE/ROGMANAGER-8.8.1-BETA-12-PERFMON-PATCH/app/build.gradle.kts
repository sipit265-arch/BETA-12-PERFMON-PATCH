plugins {
    id("com.android.application")
}

android {
    namespace = "com.kynos88.rogbattery"
    compileSdk = 36

    defaultConfig {
        applicationId = "com.kynos88.rog"
        minSdk = 26
        targetSdk = 36
        versionCode = 898
        versionName = "8.8.1 Beta-12"
    }

    buildTypes {
        release { isMinifyEnabled = false }
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}

