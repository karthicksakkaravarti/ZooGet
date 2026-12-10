# ZooGet native apps

ZooGet has four client targets. The native builds are being evaluated alongside Expo during the Ramanathapuram city-center pilot.

| Target | Project | Distribution |
| --- | --- | --- |
| iOS customer | SwiftUI in `apps/ios` | iPhone simulator and internal TestFlight |
| Android customer | Kotlin and Jetpack Compose in `apps/android` | Android debug APK for the pilot team |
| Cross-platform customer | React Native and Expo in `apps/mobile` | Expo Go for comparison |
| Web storefront and staff dashboard | Next.js in `apps/web` | Vercel, with staff operations at `/operations` |

## Pilot phases

1. Verify the native storefronts with the sample catalog. Check English and Tamil, search and categories, basket quantities, and persistence after relaunch.
2. Install the native iOS beta from internal TestFlight and the Android debug APK. Compare the same tasks in all three mobile implementations on real devices.
3. Configure the native apps with the existing Supabase staging project's URL and publishable key. Verify catalog permissions and delivery coverage for the approved city-center polygon.
4. Add native sign-in, checkout, and order tracking. Rehearse the delivery handoff with the existing staff dashboard. Use the device tests to choose which implementation to release.

## Build locally

Build the iOS app with the `ZooGet` Xcode scheme. The project targets iOS 17 and uses Xcode 26 for App Store Connect uploads. Regenerate `ZooGet.xcodeproj` with `xcodegen generate` from `apps/ios` after changing `project.yml`.

```sh
xcodebuild -project apps/ios/ZooGet.xcodeproj -scheme ZooGet \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' test
```

Build Android with JDK 17 or newer and Android SDK API 36. The app supports Android API 26 and newer. Point `ANDROID_HOME` at the SDK before running Gradle.

```sh
cd apps/android
./gradlew :app:testDebugUnitTest :app:assembleDebug
adb install -r app/build/outputs/apk/debug/app-debug.apk
```

For staging, pass `ZOOGET_SUPABASE_URL` and `ZOOGET_SUPABASE_PUBLISHABLE_KEY` as Xcode build settings for iOS or export them as environment variables before running Gradle for Android. Supply both together. The native apps use the existing city-center catalog and coverage RPCs.

## Verify staging connectivity

On the development Mac, `.env.zooget-staging` holds the local publishable client settings and is ignored by Git. Run the Android client against staging from the repository root.

```sh
source ./.env.zooget-staging
cd apps/android
ZOOGET_RUN_STAGING_SMOKE=1 ZOOGET_EXPECT_CLOSED_STAGING=1 \
  ./gradlew :app:testDebugUnitTest --tests app.zooget.customer.StagingStorefrontTest
```

The optional `ZOOGET_EXPECT_CLOSED_STAGING` flag checks the empty catalog and the city-center reference point while the hub is closed. Leave the flag unset once staging has test inventory or an approved delivery area. The test always checks that the outside control is unserviceable.

For a side-by-side iOS simulator check, use `PRODUCT_BUNDLE_IDENTIFIER=app.zooget.customer.staging` with the same client settings. An empty catalog and an unavailable location are expected while the hub is closed. [The staging SQL verification](https://supabase.com/dashboard/project/ylmsejecbgavymaqscjt/sql/f9d81ae9-4d0f-4fd4-85ab-f98347c59328) exercises stock filtering and inside, boundary, and outside coverage with fixtures that roll back before the query finishes.

## Verify native phone sign-in

The native account screens accept Indian mobile numbers with an optional `+91` prefix and verify a six-digit SMS code. Configured builds use the Supabase publishable key for public auth requests and the signed-in user's token for session actions. Each app stores its session in the platform's protected storage, restores it after relaunch, and supports signing out from that device.

In the ZooGet staging project, connect a ZooGet SMS provider in **Authentication → Sign In / Providers → Phone**, enable Phone, and keep phone confirmation enabled. Store provider credentials in Supabase. Use a staging-only test number with a short expiry or an authorized tester's number to rehearse SMS delivery. Supabase requires a configured SMS provider for its hosted fixed-code test numbers. [Supabase phone sign-in](https://supabase.com/docs/guides/auth/phone-login) · [Supabase test OTPs](https://supabase.com/docs/guides/auth/testing-auth-flows)

On each signed staging build, request a code, reject an incorrect code, and confirm the correct code. Reopen the app to check session restoration, then sign out and reopen again. Test the expired-code and resend flows. Demo builds keep the sample catalog available for browsing. Checkout and order history have their own release checks.

The native test commands above include auth tests with fixture responses for OTP, refresh, and sign-out. They run without phone credentials or an SMS provider.

## Distribution

Keep one ZooGet iOS app record for the bundle identifier used by the native beta. Expo Go can run beside the TestFlight build. A second standalone iOS build installed at the same time needs a distinct bundle identifier.

For each internal iOS beta, archive with the authorized Apple Developer team and upload a new build number to the matching App Store Connect record. Wait for Apple processing, then select the build for the internal testing group. Use the debug APK for Android pilot devices.

Keep Supabase service-role keys and distribution credentials out of the app and repository. Use the sample catalog when staging configuration is absent. For a configured app, treat errors or empty results as staging responses so testers can distinguish them from sample data.
