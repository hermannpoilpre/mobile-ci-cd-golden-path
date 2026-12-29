android {
    signingConfigs {
        create("release") {
            storePassword = "REDACTED_DEMO"
        }
    }
    buildTypes {
        release {
            signingConfig = signingConfigs.getByName("debug")
        }
    }
}
