# ZooGet native apps

ZooGet has five client targets. The native builds are being evaluated alongside Expo during the Ramanathapuram city-center pilot.

| Target | Project | Distribution |
| --- | --- | --- |
| iOS customer | SwiftUI in `apps/ios` | iPhone simulator and internal TestFlight |
| iOS delivery partner | SwiftUI in `apps/ios` | iPhone simulator and internal TestFlight |
| Android customer | Kotlin and Jetpack Compose in `apps/android` | Android emulator for QA and Google Play internal testing for distribution |
| Cross-platform customer | React Native and Expo in `apps/mobile` | Custom builds on Android emulator and iOS Simulator. iPhone distribution uses internal TestFlight. |
| Web storefront and staff dashboard | Next.js in `apps/web` | Vercel, with staff operations at `/operations` |

## Pilot phases

1. Verify the native storefronts with the sample catalog. Check English and Tamil, search and categories, basket quantities, and persistence after relaunch.
2. Install the native iOS beta from internal TestFlight and the Android beta from the Google Play internal testing track after it is available. Compare the same tasks in all three mobile implementations on real devices.
3. Configure the native apps with the existing Supabase staging project's URL and publishable key. Verify catalog permissions and delivery coverage for the approved city-center polygon.
4. Verify native sign-in and checkout stock reservations on both platforms, including retry, release, and expiry.
5. Verify order history, delivery tracking, and the delivery partner handoff with a no-charge iPhone order. Then complete a Razorpay Test Mode payment on the staging web storefront and verify that the same test order appears in the customer app and Hub Operations. [Sandbox checkout setup](../README.md#sandbox-checkout-and-orders)
6. Complete a Razorpay Test Mode payment inside the customer iOS app. Verify the resulting order and repeat with an interrupted payment to check recovery. [iPhone test steps](#pay-for-a-staging-order-on-iphone)
7. Set a delivery pin and landmark before payment. Check that the same address reaches the order, Hub Operations, and the assigned rider. [Delivery address test steps](#verify-delivery-address-and-handoff)
8. Cancel a confirmed test order before picking and verify stock and the refund status. [Cancellation test steps](#verify-cancellation-and-a-test-refund)
9. Refund one missing or damaged item from a delivered Test Mode order. Check the amount and status on the customer iPhone. [Item refund test steps](#verify-an-item-refund)

## Build locally

Build the iOS customer app with the `ZooGet` Xcode scheme and the partner app with `ZooGetDelivery`. The project targets iOS 17 and uses Xcode 26 for App Store Connect uploads. Regenerate `ZooGet.xcodeproj` with `xcodegen generate` from `apps/ios` after changing `project.yml`.

```sh
xcodebuild -project apps/ios/ZooGet.xcodeproj -scheme ZooGet \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' test
xcodebuild -project apps/ios/ZooGet.xcodeproj -scheme ZooGetDelivery \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' test
```

Build Android with JDK 17 or newer and Android SDK API 36. The app supports Android API 26 and newer. Point `ANDROID_HOME` at the SDK before running Gradle.

```sh
cd apps/android
./gradlew :app:testDebugUnitTest :app:assembleDebug
adb install -r app/build/outputs/apk/debug/app-debug.apk
```

For staging, pass `ZOOGET_SUPABASE_URL` and `ZOOGET_SUPABASE_PUBLISHABLE_KEY` as Xcode build settings for iOS or export them as environment variables before running Gradle for Android. Supply both together. The native apps use the existing city-center catalog and coverage RPCs.

## Verify the iPhone storefront

Install the customer build from **ZooGet Internal** in TestFlight and sign in to staging. Use the following checks on an iPhone. Record the build, iOS version, language, text size and result. Keep addresses, tokens and PINs out of screenshots and bug reports.

1. Check the five tabs **Home**, **Categories**, **Search**, **Orders** and **Account**. Select the delivery area and drop-off address. Try search in English and Tamil, switch tabs and return. The query should survive the switch.
2. Open a product, verify the pack and price, save a favourite and adjust the quantity. Check the floating basket count and subtotal. A savings banner should only appear with an eligible printed MRP above the selling price. Open the banner to verify the item.
3. Relaunch the app and check the basket and favourites. Sign out and use a second test account. The first customer's items and updates must stay private. Check the Tamil layout at larger text sizes.
4. Verify the address, quantities and **Test Mode** label before checking out. Confirm a ₹0 real charge and match the order in Hub Operations. If a response is interrupted, use the recovery action. Check for a single order and a single stock deduction.
5. In **Orders**, open the bell, select an update and check the progress timeline. The inbox shows the latest order and refund changes when the app refreshes. Background push delivery is still pending. A verified time comes from the existing server target, without live rider GPS. A held, stale or unverified order must omit the time. Check that the PIN is hidden when leaving the order.
6. Open **Receipt & support** and check payment, refund and support status. Use **Buy again** on a delivered order. Check the current pack, price and availability before adding quantities. No quantity, order or charge should be created merely by opening the sheet.

In [Hub Operations](https://zoo-get.vercel.app/operations), open **Products**, edit the SKU, and enter a direct public HTTPS image link in **Product photo URL**. Use an approved photo of the exact item and save. Refresh the iPhone storefront to see the change. Clear the field to remove the catalog photo. The staging build includes illustrative photos for its four sample SKUs.

## Verify the Android storefront

Open an unconfigured Android debug build on an emulator to use the sample catalog. Release builds require the Supabase settings and a customer session. Pick a category, search by product name or pack size, and adjust an item using **Add**, **−**, and **+** on its card. Confirm that the sticky basket and the open basket show the same count and item subtotal. Toggle Tamil and relaunch to check that the language and basket are restored. Repeat with larger system text to check the category labels and quantity controls on a narrow screen.

In the configured staging build, sign in and select the delivery bar. Verify the drop-off using precise location, add an address, and check that the basket opens with the same address. Verify that the catalog displays the approved product photo from Hub Operations. Unavailable photos show a placeholder or an illustrative image for the matching staging sample SKU. The app reads catalog photos through `storefront_catalog_v2` and uses the older catalog response when the v2 function is absent.

## Verify Expo checkout and payment recovery

Use the **ZooGet Expo** comparison app with bundle ID `app.zooget.customer.expo`. For Android, use Node 24, the Android SDK and NDK versions declared by React Native, and the existing emulator. Set the exact staging Supabase URL and publishable key in `apps/mobile/.env.local`. Enable `EXPO_PUBLIC_ENABLE_STAGING_EMAIL_SIGN_IN=1`, `EXPO_PUBLIC_ENABLE_DELIVERY_ADDRESS=1`, and `EXPO_PUBLIC_ENABLE_STAGING_RAZORPAY_CHECKOUT=1`. From `apps/mobile`, run `pnpm exec expo run:android` to generate and launch the custom build. This build includes the native Razorpay module. [Expo development builds](https://docs.expo.dev/develop/development-builds/introduction/) [Razorpay React Native SDK](https://github.com/razorpay/react-native-razorpay)

1. Sign in as an enrolled staging customer, use the precise drop-off location in Ramanathapuram city center, and confirm the house number, street, and landmark in **Basket**. Add a stocked fixture and select **Hold these items**. Verify the quoted total and address.
2. Select **Pay in Test Mode**. Close the app while the Razorpay checkout is open. Reopen ZooGet Expo, open **Basket**, and select **Check payment status**, then **Resume test payment**. Verify the same staged reservation and Razorpay order. The account session is stored in SecureStore. The saved checkout holds the original reservation, amount, expiry, and item quantities.
3. Use a Razorpay supported test payment method and select **Success** on the demo bank page. Verify one test capture, one order, one stock deduction, and a ₹0 real charge. In **Orders** and Hub Operations, match the order reference and original address. [Razorpay test payment details](https://razorpay.com/docs/payments/payments/test-card-details)

Configure a separate App Store Connect record and internal TestFlight group before distributing the Expo comparison on an iPhone. Physical UPI app handoff remains part of an approved rollout rehearsal.

On Android, the staging address check requires precise permission and a recent position fix. Expo falls back to the Android framework provider on devices without Google Play services. [Expo location providers](https://docs.expo.dev/versions/v58.0.0/sdk/location-next/)

## Android release bundle checks in CI

The Android CI job runs the JVM tests and builds an unsigned app bundle with JDK 17 and Android SDK 36. It verifies the package `app.zooget.customer`, minimum API 26, target API 36, release version, and non-debuggable manifest with Bundletool. The CI log shows the manifest values and how many tests ran or were skipped. The job disables staging smoke tests and keeps the unsigned bundle on the runner. Play signing, distribution, and physical-device testing are separate release steps.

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

When testing a newly listed product on iOS, select **All** and clear any search. Build 6 refreshes the catalog when you return to ZooGet and offers **Refresh catalog** on the empty screen. On build 5, close ZooGet from the App Switcher and reopen it to fetch a new catalog. The location button checks coverage separately.

## Verify native sign-in and storefront access

Configured iOS and Android builds start on the ZooGet welcome screen. A valid Supabase session opens the storefront. When the app restores a valid session on relaunch, it can open the storefront directly. Signing out returns to welcome. The unconfigured sample build opens its local catalog for demos.

Phone sign-in accepts Indian mobile numbers with an optional `+91` prefix and verifies a six-digit SMS code. Configured builds use the Supabase publishable key for sign-in requests and the signed-in user's token for catalog, coverage, and checkout requests. Each app stores its session in the platform's protected storage and keeps connected baskets scoped to the signed-in account. Connected baskets created by earlier builds used a shared device key, so the first basket under the new account key starts empty.

In the ZooGet staging project, connect a ZooGet SMS provider in **Authentication → Sign In / Providers → Phone**, enable Phone, and keep phone confirmation enabled. Store provider credentials in Supabase. Use a staging-only test number with a short expiry or an authorized tester's number to rehearse SMS delivery. Supabase requires a configured SMS provider for its hosted fixed-code test numbers. [Supabase phone sign-in](https://supabase.com/docs/guides/auth/phone-login) · [Supabase test OTPs](https://supabase.com/docs/guides/auth/testing-auth-flows)

On each signed staging build, start without a session and verify that the storefront is gated. Try incorrect credentials, sign in successfully, and reopen the app to check session restoration. Sign out and reopen again to confirm the storefront stays locked. Verify that a second account opens its own basket. Check the welcome form in English and Tamil with the keyboard open and with larger system text. Once SMS is configured, also test incorrect and expired codes and resend.

The native test commands above include auth tests with fixture responses for OTP, refresh, and sign-out. They run without phone credentials or an SMS provider.

## Internal testing with email

For a ZooGet staging build, set `ZOOGET_ENABLE_STAGING_EMAIL_SIGN_IN=1` alongside the existing Supabase client settings. Pass it as an Xcode build setting or export it before building Android. When both the flag and the ZooGet staging server match, the welcome screen uses email so the team can test while SMS is off. Other connected builds use phone sign-in. The staging form uses a verified customer's email and password and creates an ordinary Supabase session. Store the password separately from the app and repository.

## Rehearse account deletion from the native apps

Build the iOS or Android customer app with `ZOOGET_ENABLE_STAGING_ACCOUNT_DELETION=1`, `ZOOGET_ENABLE_STAGING_EMAIL_SIGN_IN=1`, and the exact ZooGet staging Supabase settings. Install the iPhone build through the ZooGet Internal TestFlight group. Use an enrolled disposable account created specifically for each rehearsal. [Staging account deletion setup](../README.md#staging-account-deletion-rehearsal)

1. Sign into the native app with the disposable account. In **Account**, select **Delete test account** and confirm that the browser opens the staging deletion page. Repeat in Tamil. The page asks you to sign in again before you can confirm deletion.
2. Return to the app without submitting deletion. Verify the same account stays signed in. Reopen the page, sign in again with the same disposable account, and confirm deletion. Keep the web receipt until the page reports success.
3. Return to ZooGet. The app checks its existing session and returns to sign-in after Supabase rejects the deleted account's refresh token. Verify that the old password cannot sign in again. If returning before connectivity is restored, reconnect and reopen ZooGet to retry the session check.

Use the same flow in **ZooGet Expo** with `EXPO_PUBLIC_ENABLE_STAGING_ACCOUNT_DELETION=1`, `EXPO_PUBLIC_ENABLE_STAGING_EMAIL_SIGN_IN=1`, and the exact staging Supabase configuration. Distribute the iPhone build through the separate ZooGet Expo internal TestFlight group. If the connection fails during the return check, select **Check session** after reconnecting. A confirmed deletion closes the storefront and clears the deleted account's active Expo shopping state.

### Open the paid account deletion request

Set `ZOOGET_ENABLE_PILOT_ACCOUNT_DELETION_REQUESTS=1` on an approved native iOS or Android customer build. Use `ZOOGET_PILOT_ACCOUNT_DELETION_WEB_ORIGIN` for the approved HTTPS ZooGet site and the existing `ZOOGET_PILOT_QUOTE_SUPABASE_URL` for the exact designated Supabase origin. Expo reads `EXPO_PUBLIC_ENABLE_PILOT_ACCOUNT_DELETION_REQUESTS=1`, `EXPO_PUBLIC_ZOOGET_PILOT_ACCOUNT_DELETION_WEB_ORIGIN`, and `EXPO_PUBLIC_ZOOGET_PILOT_QUOTE_SUPABASE_URL`.

From a signed-in phone account, select **Account → Request account deletion**. The app opens `/account/delete` on the approved site in the selected language. Confirm a fresh SMS challenge on the website, then check the request receipt. Return to the app to check order and refund access during review. Staging iPhone builds use their existing TestFlight test-account flow. Use synthetic identities for the paid-flow rehearsal until the approval gates pass. [Paid account deletion requests](../README.md#paid-account-deletion-requests)

## Verify native stock reservations

Checkout uses `reserve_checkout_v1` and `release_checkout_v1` from the checkout reservations migration. A new hold requires a signed-in customer, a nonempty basket, and verified city-center delivery coverage. The app displays the prices and expiry returned by Supabase. On an ambiguous failure, retry with the same request identifier and basket. Release or expiry makes the stock available again.

For a hosted rehearsal, apply `20261210000100_checkout_reservations.sql` to the isolated staging project and prepare approved staging coverage and inventory. Enable checkout there only for the rehearsal. Test that a second account cannot release the first account's hold and cannot reserve its held stock. A hold left behind when the app process is terminated expires on the server after ten minutes.

## Place a no-charge staging order on iPhone

Use the earlier no-charge iOS beta or archive a build with `ZOOGET_ENABLE_STAGING_TEST_CHECKOUT=1` and `ZOOGET_ENABLE_STAGING_RAZORPAY_CHECKOUT` unset. Install through internal TestFlight and sign in as the approved staging customer. Check location from inside the published city-center delivery area, add a stocked product, and open **Basket**. Choose **Hold basket items**, then **Place test order**. The confirmation shows that the order is a test and no money was charged. Open **Orders** to see the confirmed order and its delivery progress.

The rehearsal uses the Supabase stock hold and order workflow. The separate staging function checks the signed-in customer and a private allowlist, then settles the test reservation without contacting a payment provider. Test orders use a distinct sandbox identifier for reconciliation. Razorpay test card and webhook testing require the gateway setup in the [sandbox checkout runbook](../README.md#sandbox-checkout-and-orders).

To enable the rehearsal, apply the staging test checkout migration, deploy `staging-test-checkout` to the ZooGet staging project, set the server flag `ZOOGET_ENABLE_STAGING_TEST_CHECKOUT=1`, and add the verified customer to the private tester allowlist. Then enable checkout for the existing city-center staging hub. To stop new test orders, turn off the function flag and the hub checkout switch.

## Verify a no-charge Android order with a delivery address

Build against the exact ZooGet staging URL and publishable key with `ZOOGET_ENABLE_STAGING_EMAIL_SIGN_IN=1`, `ZOOGET_ENABLE_DELIVERY_ADDRESS=1`, and `ZOOGET_ENABLE_STAGING_TEST_CHECKOUT=1`. Use the existing staging address and sandbox migrations and the server checkout opt-in. Enroll a disposable buyer in the staging checkout roster and use a dedicated in-stock fixture. [Sandbox checkout setup](../README.md#sandbox-checkout-and-orders)

1. Sign in and open **Basket** with one fixture item. At the simulated drop-off, select **Use my location** and grant precise location. Check outside the city-center zone first and confirm that the app blocks address confirmation and stock reservation.
2. Check a point inside the zone. Select **Add address details**, enter the street address and landmark, and select **Confirm address**. Select **Hold these items**. The saved address and landmark should appear with the hold.
3. Select **Place test order**. Verify that the order shows ₹0 charged and appears in **Orders** with the same address and landmark. To test recovery, interrupt the connection during submission, relaunch, and use **Check test order**. The app uses the original reservation ID. Verify one order and one stock deduction.
4. In **Hub Operations**, pick, pack, assign, and dispatch the test order. Confirm that the assigned rider receives the same address. Reveal the Android customer PIN after dispatch, complete the handoff, and refresh the order. The delivered order retains the address and hides the PIN.

Android uses the device's current location as the drop-off point for this flow. Field verification on physical devices and managed Play distribution are rollout checks. [Google Play internal testing](https://support.google.com/googleplay/android-developer/answer/9845334)

## Pay for a staging order on Android

Build with the ZooGet staging URL and publishable key, `ZOOGET_ENABLE_STAGING_EMAIL_SIGN_IN=1`, `ZOOGET_ENABLE_DELIVERY_ADDRESS=1`, and `ZOOGET_ENABLE_STAGING_RAZORPAY_CHECKOUT=1`. Use an approved checkout tester and the existing staged `checkout-payment` and `razorpay-webhook` setup. For a new hold, the Razorpay flag takes precedence if the no-charge sandbox flag is also enabled. A saved sandbox order can still finish on its original checkout flow. [Sandbox checkout setup](../README.md#sandbox-checkout-and-orders)

1. Add an in-stock fixture to the basket, verify the drop-off, enter the address, and select **Hold these items**.
2. Select **Pay in Test Mode** and verify the Razorpay checkout shows the held total. Use a payment method in the Razorpay test instructions and choose **Success** on the mock bank screen. Razorpay simulates the payment with a ₹0 real charge. [Razorpay test payment details](https://razorpay.com/docs/payments/payments/test-card-details)
3. Open **Orders** after ZooGet confirms the payment. Match the order reference, total, and address in Hub Operations. Verify that the hold produced one order and one stock deduction.
4. For recovery, interrupt the SDK before paying, relaunch ZooGet, and open **Basket**. Select **Check payment status**, then **Resume test payment** while the hold is active. The app reuses the same reservation and Razorpay order. An expired hold can be cleared after a status check reports no capture. If an interrupted payment was captured, the server may already have placed the order when the app checks it.

## Pay for a staging order on iPhone

ZooGet customer iOS `0.1.0 (8)` includes Razorpay Test Mode and is available to **ZooGet Internal**. Install or update ZooGet from TestFlight on your iPhone. [ZooGet Internal builds](https://appstoreconnect.apple.com/teams/4b1e881e-0c43-424e-af75-52d4394b8a8b/apps/6845697701/testflight/groups/b68207ee-9090-4933-9f4d-60ff77764e45/builds)

1. Sign in with your approved staging customer email and password. On Build 8, tap **Check my location** inside Ramanathapuram city center. From Build 9, [confirm a delivery address](#verify-delivery-address-and-handoff).
2. Add a stocked item and open **Basket**. Tap **Hold basket items**. Verify the held total and expiry time, then tap **Pay in Test Mode** beside the held amount.
3. If Razorpay asks for a mobile contact, enter it on the Razorpay screen and tap **Continue**. Then select **Card** and use the test Visa number `4100 2800 0000 1007`, a future expiry, and any three-digit CVV. You can also choose a listed bank under **Netbanking**. Choose **Success** when Razorpay shows the mock bank page. Razorpay simulates the payment with a ₹0 real charge. [Razorpay iOS test payment details](https://razorpay.com/docs/payments/payment-gateway/ios-integration/standard/integration-steps#2-test-integration)
4. Wait for **Test payment confirmed** and tap **View Orders**. Match the order reference and total with the test order in Hub Operations. [Hub Operations](https://zoo-get.vercel.app/operations)
5. For a separate recovery test, open Razorpay and dismiss it before completing payment. Reopen **Basket**, or relaunch ZooGet and reopen **Basket**, then tap **Check payment status** if it appears. An unpaid hold can be resumed while it is active. After expiry, **Return to basket** lets you start a fresh hold once the app has checked the earlier payment.

Set `ZOOGET_ENABLE_STAGING_RAZORPAY_CHECKOUT=1` and `ZOOGET_ENABLE_STAGING_EMAIL_SIGN_IN=1` when archiving the `ZooGet` scheme with the ZooGet staging URL and publishable key. The Razorpay option is scoped to the exact ZooGet staging project and a signed-in email account. To start a payment, the server requires checkout enabled for the city-center hub and the customer on its private tester roster. Follow the server runbook to deploy `checkout-payment` and `razorpay-webhook`, configure Test Mode credentials and automatic capture, and set `ZOOGET_ENABLE_RAZORPAY_TEST_PAYMENTS=1` in Supabase. The native app receives the public Test Mode key ID from the server and uses the held INR total returned by Supabase. [Sandbox checkout setup](../README.md#sandbox-checkout-and-orders)

| `checkout-payment` response | Customer app behavior |
| --- | --- |
| `pending` | A `start` response with a valid Razorpay order opens the SDK while the same stock hold is active. `status` checks for a captured payment, including after the app relaunches. |
| `confirmed` | The server checks the signed callback sent by `confirm` or finds the capture during a status check. The app clears the held basket items and displays the ZooGet order reference after server confirmation. |
| `refund_required` | The app displays refund review and keeps the basket items. The server records captures for review when it cannot fulfill the stock hold, including after expiry. |

## Verify delivery address and handoff

Use customer iOS **0.1.0 (21)**, **ZooGet Delivery 0.1.0 (5)**, and [Hub Operations](https://zoo-get.vercel.app/operations) on staging. Install both apps through their internal TestFlight groups. Use synthetic details for these checks.

1. In **Home → Set location**, select **Use current location** or **Add new address**. You can also search for an area or street. Expand the map and move it under the pin. Enter a house number and street and a nearby landmark. Pick **Home**, **Work** or **Other** and tap **Confirm delivery address**. The server checks the pin before enabling checkout.
2. Add an in-stock item, hold the basket, and complete a [Razorpay Test Mode payment](#pay-for-a-staging-order-on-iphone). Verify the address and landmark in the order details. Change the saved address after checkout and verify the placed order keeps its original address.
3. In Hub Operations, match the order reference, pick and pack the order, verify the address as a dispatcher, and assign it to the staging rider. In **ZooGet Delivery**, open the assignment and verify the address, landmark, and Maps route. Match the parcel and confirm pickup.
4. Dispatch the order. Reveal the six-digit PIN in customer **Orders** and enter it in **ZooGet Delivery**. Refresh customer **Orders** to verify **Delivered** and check that the rider's active assignment is gone.

Apply migration `20261210000800_delivery_addresses.sql` to staging before distributing the customer build. Archive the customer scheme with `ZOOGET_ENABLE_DELIVERY_ADDRESS=1` and the existing staging sign-in and payment settings. Checkout uses `reserve_checkout_v2` and validates the pin again while holding stock. The customer reads the snapshot with `customer_orders_v3`. The existing `hub_fulfillment_v1` includes address details for the dispatcher and the active rider assigned to that order. Older orders may only have a Maps pin.

### Change delivery location

- Tap the location header, the address action in **Account**, or the delivery address in **Basket**. Save two serviceable locations. Pin one, search by label or landmark across both languages, and relaunch. Check that pinning changes the order of the list and keeps the confirmed destination. Edit and remove an entry. Confirm that removing the selected place requires a new choice.
- Try a pin outside the staging boundary. The Home screen explains coverage, shows up to two saved addresses, and offers **Choose another location**. Browsing and the basket remain available. Select a saved address and check that it must pass the hub check again. If an address change fails or is interrupted, relaunch and confirm the previous address cannot authorize a new order automatically.
- Deny location permission. The manual map remains available. Test poor connectivity and a search with no results. Saved matches use local lookup. Unmatched search terms of two or more characters go to Apple Maps after a pause. A local match also offers explicit Apple Maps search. The pin still requires confirmation with house details.
- Confirm that addresses stay hidden in the app switcher and when signing into a second account. Check VoiceOver, large text and Tamil. Move the pin with the directional accessibility actions. Do not attach customer addresses, credentials, payment identifiers or handoff PINs to QA reports.

The customer app stores saved addresses in this iPhone's Keychain, separated by backend project and customer. A previous single address migrates on first read. Device sync is disabled. A protected write records an interrupted selection before checking a replacement. Stock holds and retries use their original address. A recovered payment with no local address snapshot shows a neutral message.

## Verify cancellation and a test refund

Use **ZooGet customer 0.1.0 (10)** from **ZooGet Internal**. Place a new Razorpay Test Mode order and leave it **Confirmed** in Hub Operations.

1. Open the order under **Orders** and tap **Cancel order**. Review the confirmation and choose **Cancel test order**.
2. Check **Cancelled** and the displayed test refund amount. If Razorpay is still processing, tap **Check refund status** to check the same refund again. A processed test refund should show **Test refund processed**. This rehearses a refund of a simulated payment.
3. In **Hub Operations → Cancellations**, match the order reference and refund amount. Check that the order is gone from **Order queue** and that its stock has returned. Try another test order after starting picking and verify the customer cancellation action is unavailable.

Archive the customer app with `ZOOGET_ENABLE_STAGING_ORDER_CANCELLATION=1` after deploying the [staging cancellation backend](../README.md#staging-cancellation-and-refunds). The opt-in uses `customer_orders_v4` so the owner can see cancelled orders and refund status. The earlier customer apps use their existing order APIs.

## Verify an item refund

Use **ZooGet customer 0.1.0 (11)** from **ZooGet Internal**. Place a Razorpay Test Mode order with at least two units or products, then pick, dispatch, and deliver it using the PIN.

1. Open [Hub Operations](https://zoo-get.vercel.app/operations) as a staging hub admin and choose **Item refunds**. Search for the delivered order reference.
2. Select one item, the quantity to refund, and the reason. Tap **Review test refund** and verify the amount matches the price paid for that quantity. Tap **Submit test refund**. For a pending refund, choose **Check refund status**.
3. Open the order on the customer iPhone and refresh. Check the item, quantity, amount, and status in **Item refunds**. The order stays **Delivered**.

Archive with `ZOOGET_ENABLE_STAGING_ITEM_REFUNDS=1` after applying the [staging item refund setup](../README.md#staging-item-refunds). The customer app reads the owner-only refund history from `customer_orders_v5`. Hub Operations uses the admin-only ledger and the separate staging Edge Function to submit a refund.

## Verify a staging receipt and support case

1. Update the customer app through **ZooGet Internal** in TestFlight, then sign in with your staging customer account. Open **Orders**, select a test order, and tap **Receipt & support**.
2. Verify the saved items and original total, the test payment method, and the ₹0 real charge. If the order was refunded in staging, verify its refund amount and state.
3. Choose an issue and tap **Send support request**. A hub admin can find the same reference and mark it resolved in **Order support**. Tap **Refresh receipt** to see **Resolved**.

Enable `ZOOGET_ENABLE_STAGING_ORDER_AFTERCARE=1` when archiving the customer scheme with the existing staging flags. Apply the [staging order aftercare migration](../README.md#staging-order-receipts-and-support) before distributing the beta. [ZooGet Internal builds](https://appstoreconnect.apple.com/teams/4b1e881e-0c43-424e-af75-52d4394b8a8b/apps/6845697701/testflight/groups/b68207ee-9090-4933-9f4d-60ff77764e45/builds)

## Verify native orders and delivery tracking

Open **Orders** in the signed-in shop. Select an order to see its items, total, and progress from confirmation to delivery. Refresh after staff advance an order. The app fetches the delivery PIN when the customer requests it for an order that is out for delivery. A delivered order hides the PIN.

To rehearse on an internal staging build, sign in with the staging account, open **Orders**, and choose **Try sample tracking**. Open the order that is out for delivery and reveal its six-digit sample PIN. Open the delivered sample and check that the reveal action is gone. Switch the language to Tamil and repeat. The sample flow uses its own example orders and stays available when the staging order service is still being set up.

For a hosted rehearsal with staff, apply the checkout, payment, and fulfillment migrations to the ZooGet staging project in order. Use the [hub fulfillment runbook](../README.md#hub-fulfillment) to create a confirmed sandbox order, advance it through delivery, and confirm that a second customer sees their own order history. The native apps use `customer_orders_v2` and `get_order_delivery_pin_v1` with the signed-in customer's token.

## Verify native delivery handoff

### Internal staging walkthrough

Use [ZooGet Internal](https://appstoreconnect.apple.com/teams/4b1e881e-0c43-424e-af75-52d4394b8a8b/apps/6845697701/testflight/groups/b68207ee-9090-4933-9f4d-60ff77764e45/builds) for customers and [ZooGet Delivery Internal](https://appstoreconnect.apple.com/teams/4b1e881e-0c43-424e-af75-52d4394b8a8b/apps/6846137033/testflight/groups/2eaee6c4-6cb1-46d7-a03b-f3c43caa7240/builds) for riders. Test the two apps with different accounts. Use a dispatcher account in [Hub Operations](https://zoo-get.vercel.app/operations).

1. In Delivery, open **Dashboard** and choose **I’m available**. Refresh **Orders** in Hub Operations and check the partner's availability and update time. This signal expires with the declaring session. Assignments remain under dispatcher control.
2. Keep the dashboard open. Pack a test order and assign it to that rider. Check **Active** after refreshing or waiting for the next foreground check. A new assignment shows a badge and an alert. Existing work appears immediately after signing in. Background push is pending.
3. Open the reference, match the parcel and confirm pickup. Refresh the portal and check the timestamp. Send a category-only issue and confirm that the dispatcher can resolve it. Verify that closing the issue leaves the order status unchanged. Reassigning to a different partner should clear the previous partner’s access.
4. Dispatch from Hub Operations. Open the route in Maps and return. Confirm that the app rechecks access. Test the wrong PIN once, then enter the customer's current PIN. Verify **Delivered** in customer Orders. Check **History** for the reference and handoff time only. Use the original request when recovering an interrupted confirmation.
5. Check Tamil and large text in **Profile**, then sign out. Verify the protected screens disappear. **Earnings** links to history while rates, payout rules and a ledger await approval.

### Configuration and recovery

Build the `ZooGetDelivery` scheme with the ZooGet staging URL, publishable key, and `ZOOGET_ENABLE_STAGING_EMAIL_SIGN_IN=1`. Install both apps from TestFlight on the tester’s iPhone. Sign into **ZooGet Delivery** with the staged account that has the city-center rider role. The two apps keep separate Keychain sessions.

In [Hub Operations](https://zoo-get.vercel.app/operations), pick and pack a test order and assign it to the rider. Refresh **My deliveries** in ZooGet Delivery and open the matching order reference. The partner can view the drop-off in Maps, and the handoff confirmation appears after staff dispatch the order. Open **Orders** in the customer app, refresh, and choose **Show delivery PIN**. Enter that PIN in ZooGet Delivery and confirm. Refresh the customer order to see **Delivered**. Recheck an interrupted confirmation from ZooGet Delivery before retrying another handoff. The app keeps the original request ID for this recovery.

### Verify paid pilot delivery handoff

Use the `ZooGetDelivery` scheme with the approved pilot Supabase URL and publishable key. Set `ZOOGET_ENABLE_PILOT_FULFILLMENT=1` and set `ZOOGET_PILOT_QUOTE_SUPABASE_URL` to that same approved Supabase origin. Leave `ZOOGET_ENABLE_STAGING_EMAIL_SIGN_IN` unset for the pilot build. The web `/delivery` portal uses the same pilot project approval and `NEXT_PUBLIC_ENABLE_PILOT_FULFILLMENT` setting as Hub Operations. The native app uses a separate Keychain session per project and stores interrupted handoffs by project and rider.

1. Provision two rider accounts with an active Ramanathapuram city-center rider membership. Verify the pilot SMS provider with their registered phone numbers. Install the approved native build from **ZooGet Delivery Internal** and sign in with an SMS code. Rider sign-in uses existing accounts.
2. Assign a verified paid pilot order to the first rider in Hub Operations. Check the matching reference, drop-off, and landmark in the native app and on `/delivery`. Sign in as the second rider and confirm the first rider’s order is absent. Check that only verified paid assignments appear.
3. Dispatch the order, then complete the handoff using the customer’s six-digit delivery PIN. Refresh the customer order to verify **Delivered**. For an interrupted confirmation, refresh the paid queue before retrying. If the assignment has left the queue, verify its final state in Hub Operations.
4. In an isolated pilot rehearsal, place an assigned order on recall hold after opening its details. Refresh the rider queue and check that the hold is visible and the app removes both the Maps action and the PIN form. Verify a cached valid PIN is rejected by the server while the hold is active. Record the operator follow-up in the pilot evidence log.

## Distribution

Distribute every ZooGet iPhone beta through internal TestFlight. Use the iOS Simulator for local installation and development checks.

The customer app uses `app.zooget.customer` and the **ZooGet Internal** group. **ZooGet Delivery** uses `app.zooget.delivery`, SKU `ZOOGET-DELIVERY-IOS`, and the **ZooGet Delivery Internal** group. The delivery group automatically distributes eligible Xcode uploads to its internal testers. [Customer builds](https://appstoreconnect.apple.com/teams/4b1e881e-0c43-424e-af75-52d4394b8a8b/apps/6845697701/testflight/groups/b68207ee-9090-4933-9f4d-60ff77764e45/builds) · [Delivery partner builds](https://appstoreconnect.apple.com/teams/4b1e881e-0c43-424e-af75-52d4394b8a8b/apps/6846137033/testflight/groups/2eaee6c4-6cb1-46d7-a03b-f3c43caa7240/builds)

For each internal iOS beta, archive with the authorized Apple Developer team and upload a new build number to the matching App Store Connect record. Verify the processed build in the matching internal group.

For the Razorpay customer beta, upload Build 8 using **TestFlight Internal Only** and verify **ZooGet Internal** is the only assigned group.

For the customer app, set `ZOOGET_ASC_KEY_ID` and `ZOOGET_ASC_KEY_PATH` to use an Apple API key with ZooGet build management access. Keep the private `.p8` file outside the repository. A team key also requires `ZOOGET_ASC_ISSUER_ID`. After Apple finishes processing, run the assignment command with the uploaded version and build number. It adds the customer build and reads back the group membership.

```sh
node scripts/assign-testflight-build.mjs 0.1.0 8
```

For manual assignment, open **ZooGet Internal → Builds**, select **+**, choose the processed build, and verify it appears in the group. [ZooGet Internal builds](https://appstoreconnect.apple.com/teams/4b1e881e-0c43-424e-af75-52d4394b8a8b/apps/6845697701/testflight/groups/b68207ee-9090-4933-9f4d-60ff77764e45/builds)

For **ZooGet Expo**, use Node 24 and run `pnpm install --frozen-lockfile` from the repository root. Set the staging values and checkout flags described above in `apps/mobile/.env.local`. From `apps/mobile`, run `pnpm exec expo prebuild --platform ios --no-install`, then run `pod install` in `apps/mobile/ios`. Open `ZooGetExpo.xcworkspace` and archive the `ZooGetExpo` Release scheme for a generic iOS device with the authorized team. Verify version `0.1.0 (1)` and bundle ID `app.zooget.customer.expo` for the first candidate.

In Organizer, choose **TestFlight Internal Only**. Use the separate **ZooGet Expo** App Store Connect record and verify that the processed build belongs to its intended internal group. [Apple distribution documentation](https://developer.apple.com/documentation/xcode/distributing-your-app-for-beta-testing-and-releases) · [Internal tester setup](https://developer.apple.com/help/app-store-connect/test-a-beta-version/add-internal-testers)

Check the archived Expo app's `Info.plist` for `NSPhotoLibraryUsageDescription` and `NSPhotoLibraryAddUsageDescription`. The Expo file system and Razorpay frameworks link Photos APIs. The descriptions cover the optional payment-image save in Razorpay checkout. [Apple Photos purpose strings](https://developer.apple.com/documentation/bundleresources/information-property-list/nsphotolibraryusagedescription)

Distribute Android pilot builds through the Google Play internal testing track once the ZooGet developer account and app signing are available. Use the emulator for local debug APK checks. [Google Play internal testing](https://support.google.com/googleplay/android-developer/answer/9845334)

Keep Supabase service-role keys and distribution credentials out of the app and repository. Use the sample catalog when staging configuration is absent. For a configured app, treat errors or empty results as staging responses so testers can distinguish them from sample data.
