import java.util.Properties

plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.android)
    alias(libs.plugins.kotlin.compose)
    alias(libs.plugins.ksp)
}

// google-services.json is not in git (like GoogleService-Info.plist on iOS). Without it the app
// still builds and runs; sign-in then reports that Firebase is not set up.
if (file("google-services.json").exists()) {
    apply(plugin = libs.plugins.google.services.get().pluginId)
}

// Release signing for Google Play. keystore.properties (not in git) points to the upload key and
// holds its passwords. Without it, release builds are simply unsigned.
val keystoreProperties = Properties().apply {
    val file = rootProject.file("keystore.properties")
    if (file.exists()) file.inputStream().use { load(it) }
}

// Ads: the AdMob ids, in ONE place. They are not secrets.
// Release builds use the three REAL ids below; paste Arthur's ids here. Debug builds always use
// Google's test ids. Making a release APK or bundle (assembleRelease / bundleRelease) fails while a
// test id is left.
val admobTestAppId = "ca-app-pub-3940256099942544~3347511713"
val admobTestNativeUnit = "ca-app-pub-3940256099942544/2247696110"
val admobRealAppId = "ca-app-pub-8125336490526964~3145607195"
val admobRealDashboardUnit = "ca-app-pub-8125336490526964/4789540551"
val admobRealSettingsUnit = "ca-app-pub-8125336490526964/3638889226"

android {
    namespace = "com.arthurrios.finova"
    compileSdk = 36

    defaultConfig {
        // Permanent once the app is on Google Play.
        applicationId = "com.arthurrios.finova"
        minSdk = 26
        targetSdk = 36
        // Kept in step with the iOS feature line this build ports (release/v1.6.0).
        versionCode = 31
        versionName = "2.0.0"
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"

        // Ads: Google's test ids by default (they show "Test Ad" and never pay). See the top of file.
        manifestPlaceholders["admobAppId"] = admobTestAppId
        buildConfigField("String", "AD_UNIT_NATIVE_DASHBOARD", "\"$admobTestNativeUnit\"")
        buildConfigField("String", "AD_UNIT_NATIVE_SETTINGS", "\"$admobTestNativeUnit\"")
        // Subscriptions (2.0): Play Console → Monetize → Monetization setup → Licensing (base64 RSA
        // public key). Set `nituvaPlayLicenseKey=...` in ~/.gradle/gradle.properties for release
        // builds; blank skips the purchase signature check.
        buildConfigField("String", "PLAY_LICENSE_KEY", "\"${(project.findProperty("nituvaPlayLicenseKey") as String?).orEmpty()}\"")
    }

    signingConfigs {
        if (keystoreProperties.containsKey("storeFile")) {
            create("release") {
                storeFile = file(keystoreProperties.getProperty("storeFile"))
                storePassword = keystoreProperties.getProperty("storePassword")
                keyAlias = keystoreProperties.getProperty("keyAlias")
                keyPassword = keystoreProperties.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        debug {
            // Only for tools/drive-file-test on Android (DrivePickTestActivity).
            manifestPlaceholders["pickTestScheme"] = (project.findProperty("pickTestScheme") as String?) ?: "nituva-pick-test"
        }
        release {
            // Ads: the real ids from the top of this file.
            manifestPlaceholders["admobAppId"] = admobRealAppId
            buildConfigField("String", "AD_UNIT_NATIVE_DASHBOARD", "\"$admobRealDashboardUnit\"")
            buildConfigField("String", "AD_UNIT_NATIVE_SETTINGS", "\"$admobRealSettingsUnit\"")
            signingConfig = signingConfigs.findByName("release")
            isMinifyEnabled = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    testOptions {
        // pdfbox-android logs through android.util.Log; in a JVM test those calls return defaults.
        unitTests.isReturnDefaultValues = true
    }

    buildFeatures {
        compose = true
        buildConfig = true
    }

    // The exported Room schemas, so a device test can build an old database (SyncMigrationDeviceTest).
    sourceSets {
        getByName("androidTest") { assets.srcDirs(files("$projectDir/schemas")) }
    }
}

kotlin {
    jvmToolchain(17)
}

android.sourceSets.getByName("androidTest").assets.srcDir("$projectDir/schemas")

ksp {
    // Room writes the schema here so later migrations can be checked against it.
    arg("room.schemaLocation", "$projectDir/schemas")
}

dependencies {
    implementation(libs.androidx.core.ktx)
    implementation(libs.androidx.lifecycle.runtime.ktx)
    implementation(libs.androidx.work.runtime.ktx)
    implementation(libs.play.app.update.ktx)
    implementation(libs.androidx.activity.compose)
    implementation(platform(libs.androidx.compose.bom))
    implementation(libs.androidx.compose.ui)
    implementation(libs.androidx.compose.ui.graphics)
    implementation(libs.androidx.compose.ui.tooling.preview)
    implementation(libs.androidx.compose.material3)
    implementation(libs.androidx.compose.material.icons.extended)
    implementation(libs.androidx.lifecycle.viewmodel.compose)
    implementation(libs.androidx.lifecycle.runtime.compose)
    implementation(libs.androidx.navigation.compose)
    implementation(libs.androidx.biometric)
    // BiometricPrompt needs a FragmentActivity; this keeps it on a current Fragment release.
    implementation(libs.androidx.fragment.ktx)
    implementation(libs.androidx.core.splashscreen)
    implementation(platform(libs.firebase.bom))
    implementation(libs.firebase.auth)
    implementation(libs.firebase.config)
    implementation(libs.firebase.messaging)
    // App Check for the notice relay: Play Integrity in release, the debug provider in debug builds only.
    implementation(libs.firebase.appcheck.playintegrity)
    debugImplementation(libs.firebase.appcheck.debug)
    implementation(libs.play.services.ads)
    implementation(libs.user.messaging.platform)
    implementation(libs.androidx.credentials)
    implementation(libs.androidx.credentials.play.services.auth)
    implementation(libs.googleid)
    // Google Drive sync: the drive.appdata permission (AuthorizationClient).
    implementation(libs.play.services.auth)
    implementation(libs.kotlinx.coroutines.play.services)
    implementation(libs.androidx.room.runtime)
    implementation(libs.androidx.room.ktx)
    ksp(libs.androidx.room.compiler)
    implementation(libs.pdfbox.android)
    // Subscriptions (2.0): Nituva Plus through Google Play.
    implementation(libs.play.billing)
    debugImplementation(libs.androidx.compose.ui.tooling)

    testImplementation(libs.junit)
    // Real SQLite in JVM unit tests (migrations, sync space filters): JdbcSupportDb.
    testImplementation(libs.sqlite.jdbc)
    // The real Room database in a JVM test (LooseSeriesRepositoryTest).
    testImplementation(libs.robolectric)
    // Device tests for code that needs real SQLite (backups).
    // The Room migration test runs on a device (androidTest/WalletMigrationTest) against the exported schemas.
    androidTestImplementation(libs.androidx.room.testing)
    androidTestImplementation(libs.androidx.test.runner)
    androidTestImplementation(libs.androidx.test.ext.junit)
}

// PDF import tests: pdfbox-android reads its fonts and glyph lists from the AAR's assets, which a
// JVM unit test does not see. Unpacked onto the test classpath, where its class-loader fallback finds them.
val pdfboxAssets: Configuration by configurations.creating {
    isCanBeConsumed = false
    isCanBeResolved = true
}
dependencies {
    pdfboxAssets(libs.pdfbox.android) { artifact { type = "aar" } }
}
abstract class UnpackAarAssets : DefaultTask() {
    @get:javax.inject.Inject abstract val archives: ArchiveOperations
    @get:javax.inject.Inject abstract val fileSystem: FileSystemOperations
    @get:InputFiles abstract val aars: ConfigurableFileCollection
    @get:OutputDirectory abstract val output: DirectoryProperty

    @TaskAction fun unpack() {
        fileSystem.sync {
            aars.files.forEach { aar ->
                from(archives.zipTree(aar)) {
                    include("assets/**")
                    eachFile { path = path.removePrefix("assets/") }
                }
            }
            includeEmptyDirs = false
            into(output)
        }
    }
}
val unpackPdfboxTestAssets by tasks.registering(UnpackAarAssets::class) {
    aars.from(pdfboxAssets)
    output.set(layout.buildDirectory.dir("pdfbox-test-assets"))
}
android.sourceSets.getByName("test").resources.srcDir(layout.buildDirectory.dir("pdfbox-test-assets"))
tasks.matching { it.name.startsWith("process") && it.name.endsWith("UnitTestJavaRes") }.configureEach { dependsOn(unpackPdfboxTestAssets) }

// Ads: a release APK or bundle must not ship Google's test ids ("Test Ad", no revenue). Hooked only
// to the release packaging tasks (assembleRelease / bundleRelease reach them), so `test`, `lint` and
// `build`-style checks keep working while the test ids are still in place.
val checkReleaseAdMobIds by tasks.registering {
    // Copied into plain values here, so the task holds no reference to the build script
    // (the configuration cache cannot store script objects).
    val ids = mapOf(
        "admobRealAppId" to admobRealAppId,
        "admobRealDashboardUnit" to admobRealDashboardUnit,
        "admobRealSettingsUnit" to admobRealSettingsUnit,
    )
    doLast {
        val bad = ids.filter { (_, id) -> id.contains("3940256099942544") || !id.startsWith("ca-app-pub-") }
        if (bad.isNotEmpty()) {
            throw GradleException(
                "Release build still has Google TEST AdMob ids: ${bad.keys.joinToString()}. " +
                    "Paste the real ids at the top of android/app/build.gradle.kts.",
            )
        }
    }
}
tasks.matching { it.name == "packageRelease" || it.name == "packageReleaseBundle" }
    .configureEach { dependsOn(checkReleaseAdMobIds) }
