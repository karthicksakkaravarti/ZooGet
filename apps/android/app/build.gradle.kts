import groovy.json.JsonOutput
import groovy.json.JsonSlurper
import java.util.Base64

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("org.jetbrains.kotlin.plugin.compose")
}

val supabaseUrl = providers.environmentVariable("ZOOGET_SUPABASE_URL").orElse("").get().trim()
val supabaseKey = providers.environmentVariable("ZOOGET_SUPABASE_PUBLISHABLE_KEY").orElse("").get().trim()
val pilotQuoteSupabaseUrl = providers.environmentVariable("ZOOGET_PILOT_QUOTE_SUPABASE_URL").orElse("").get().trim()
val stagingEmailSignIn = providers.environmentVariable("ZOOGET_ENABLE_STAGING_EMAIL_SIGN_IN").orNull == "1"
val stagingAccountDeletion = providers.environmentVariable("ZOOGET_ENABLE_STAGING_ACCOUNT_DELETION").orNull == "1"
val deliveryAddress = providers.environmentVariable("ZOOGET_ENABLE_DELIVERY_ADDRESS").orNull == "1"
val stagingTestCheckout = providers.environmentVariable("ZOOGET_ENABLE_STAGING_TEST_CHECKOUT").orNull == "1"
val stagingRazorpayCheckout = providers.environmentVariable("ZOOGET_ENABLE_STAGING_RAZORPAY_CHECKOUT").orNull == "1"
val pilotRazorpayCheckout = providers.environmentVariable("ZOOGET_ENABLE_RAZORPAY_PILOT_CHECKOUT").orNull == "1"
val pilotOrderAftercare = providers.environmentVariable("ZOOGET_ENABLE_PILOT_ORDER_AFTERCARE").orNull == "1"
val pilotOrderCancellation = providers.environmentVariable("ZOOGET_ENABLE_PILOT_ORDER_CANCELLATIONS").orNull == "1"
val pilotAccountDeletion = providers.environmentVariable("ZOOGET_ENABLE_PILOT_ACCOUNT_DELETION_REQUESTS").orNull == "1"
val pilotAccountDeletionWebOrigin = providers.environmentVariable("ZOOGET_PILOT_ACCOUNT_DELETION_WEB_ORIGIN").orElse("").get()
val razorpaySdkEnabled = stagingRazorpayCheckout || (pilotRazorpayCheckout && supabaseKey.isNotEmpty() &&
    supabaseUrl == pilotQuoteSupabaseUrl && supabaseUrl != "https://ylmsejecbgavymaqscjt.supabase.co" &&
    Regex("https://[a-z0-9]{20}\\.supabase\\.co").matches(supabaseUrl))

fun isPublicSupabaseKey(key: String): Boolean {
    if (key.startsWith("sb_publishable_")) return true
    val jwt = key.split('.')
    if (jwt.size != 3) return false
    return runCatching {
        val payload = Base64.getUrlDecoder().decode(jwt[1]).toString(Charsets.UTF_8)
        (JsonSlurper().parseText(payload) as? Map<*, *>)?.get("role") == "anon"
    }.getOrDefault(false)
}

require(supabaseKey.isEmpty() || isPublicSupabaseKey(supabaseKey)) {
    "ZOOGET_SUPABASE_PUBLISHABLE_KEY must be a Supabase publishable or legacy anon key."
}

android {
    namespace = "app.zooget.customer"
    compileSdk = 36

    defaultConfig {
        applicationId = "app.zooget.customer"
        minSdk = 26
        targetSdk = 36
        versionCode = 1
        versionName = "0.1.0"

        buildConfigField("String", "SUPABASE_URL", JsonOutput.toJson(supabaseUrl))
        buildConfigField("String", "SUPABASE_PUBLISHABLE_KEY", JsonOutput.toJson(supabaseKey))
        buildConfigField("String", "PILOT_QUOTE_SUPABASE_URL", JsonOutput.toJson(pilotQuoteSupabaseUrl))
        buildConfigField("boolean", "ENABLE_STAGING_EMAIL_SIGN_IN", stagingEmailSignIn.toString())
        buildConfigField("boolean", "ENABLE_STAGING_ACCOUNT_DELETION", stagingAccountDeletion.toString())
        buildConfigField("boolean", "ENABLE_DELIVERY_ADDRESS", deliveryAddress.toString())
        buildConfigField("boolean", "ENABLE_STAGING_TEST_CHECKOUT", stagingTestCheckout.toString())
        buildConfigField("boolean", "ENABLE_STAGING_RAZORPAY_CHECKOUT", stagingRazorpayCheckout.toString())
        buildConfigField("boolean", "ENABLE_RAZORPAY_PILOT_CHECKOUT", pilotRazorpayCheckout.toString())
        buildConfigField("boolean", "ENABLE_PILOT_ORDER_AFTERCARE", pilotOrderAftercare.toString())
        buildConfigField("boolean", "ENABLE_PILOT_ORDER_CANCELLATIONS", pilotOrderCancellation.toString())
        buildConfigField("boolean", "ENABLE_PILOT_ACCOUNT_DELETION_REQUESTS", pilotAccountDeletion.toString())
        buildConfigField("String", "PILOT_ACCOUNT_DELETION_WEB_ORIGIN", JsonOutput.toJson(pilotAccountDeletionWebOrigin))
        manifestPlaceholders["razorpayCheckoutEnabled"] = razorpaySdkEnabled
        manifestPlaceholders["razorpayStartupMarker"] = if (razorpaySdkEnabled) "androidx.startup" else "disabled"
    }

    buildFeatures {
        buildConfig = true
        compose = true
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}

kotlin {
    compilerOptions {
        jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17)
    }
}

dependencies {
    implementation(platform("androidx.compose:compose-bom:2025.10.01"))
    implementation("androidx.activity:activity-compose:1.11.0")
    implementation("androidx.compose.foundation:foundation")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.core:core-ktx:1.17.0")
    implementation("androidx.lifecycle:lifecycle-viewmodel-ktx:2.9.4")
    implementation("com.razorpay:checkout:1.6.41") {
        // The wrapper defaults to LATEST. Pin the SDK implementation for repeatable builds.
        exclude(group = "com.razorpay", module = "standard-core")
    }
    implementation("com.razorpay:standard-core:1.7.23")
    testImplementation("junit:junit:4.13.2")
    testImplementation("org.json:json:20260814")
}

val runStagingSmoke = providers.environmentVariable("ZOOGET_RUN_STAGING_SMOKE").orElse("0")
tasks.withType<Test>().configureEach {
    inputs.property("runStagingSmoke", runStagingSmoke)
    outputs.upToDateWhen { runStagingSmoke.get() != "1" }
}
