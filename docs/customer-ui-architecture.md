# ZooGet customer interface

## One customer app on each platform

ZooGet keeps its SwiftUI and Kotlin customer apps. Starting with internal Build 25, iPhone Home embeds the React Native storefront and category filters. This incremental approach is called brownfield integration. Expo remains a local component and regression test tool. Customers install ZooGet. Riders install ZooGet Delivery. Both retain their existing TestFlight groups and bundle identifiers.

[Requested design reference](https://blinkit.com/blog/building-blinkits-own-react-native-design-library/) describes a reusable component library, documented variants and checks on each platform. Blinkit's [June 2021 report](https://lambda.blinkit.com/the-final-call-the-good-and-the-bad-of-react-native-eaea62395319) described about 80% React Native at that time. For ZooGet the useful measure is how reliably a customer can find, add and order the right item on each device.

## Current boundaries

| Surface | Today | Share first | Keep with the existing owner |
| --- | --- | --- | --- |
| Customer iPhone | SwiftUI, four tabs | Published Home with the existing basket on internal Build 25 | Account, Keychain, navigation, location, payment, order recovery |
| Customer Android | Kotlin and Compose | Same catalog states and touch targets | Session, permissions, payment callback and lifecycle |
| Shared shopping code | React Native, TypeScript | Embedded product section and reusable cards | The host passes catalog, language, counts and basket lock |
| Web and Hub Operations | Next.js | Shared TypeScript catalog rules, colors and price formatting | Staff authorization, order queue and deployment configuration |
| Delivery iPhone | SwiftUI, five tabs | Typography, spacing, bilingual interaction patterns | Rider access, assignment, navigation, handoff and incident data |

The clients read the same Supabase contracts. Categories, catalog facts, address coverage, inventory holds, final prices and order transitions remain server decisions. Product, price, photo, stock and coverage changes from [Hub Operations](https://zoo-get.vercel.app/operations) appear when the app refreshes that data. Admins can publish a Home layout using the components and fields supported by the installed build. Executable iPhone changes continue to go through internal TestFlight. No over-the-air update channel was introduced.

## Phase 1 on internal Build 25

Sign into [Hub Operations](https://zoo-get.vercel.app/operations) as the Ramanathapuram city-center staging admin. Open **Storefront** next to **Catalog**. Draft changes are local to this tab. The phone preview approximates availability using the admin catalog. The shopping app uses the customer catalog after stock and safety checks.

1. Begin on **Home** with **All** selected, an empty search field and no sort filter. Add an item, note its price and return to **All**.
2. In **Storefront**, choose Leaf, edit both banner titles, add a listed product under **Featured products** and move **Handpicked for you** above **Campaign banner**. Check the English and Tamil previews.
3. Choose **Publish layout** and confirm. Check the published version increased. Other staging customers for this hub can see it on their next refresh.
4. Pull down on the scrolling products area, return from Search or bring the app to the foreground. Check the new banner, order and leading product. Check the same basket and price, native address picker, language switch and Orders tab. A search or category filter temporarily shows just the matching grid.
5. Choose **Undo last publish**, confirm and refresh. The previous layout returns as a higher revision. If another admin has already published, refresh in the portal and review their changes before you edit again.

The [migration](../supabase/migrations/20261210004590_storefront_home.sql) seeds Winter. It validates English and Tamil titles, palettes, section keys and up to 12 unique product IDs. Product listings are required. Unavailable picks drop out automatically. The first available pick leads the banner, otherwise the first available catalog product leads it. Missing or incompatible configuration keeps the last good layout in memory or the bundled Winter default on cold launch. An inaccessible embedded view, accessibility text sizes, catalog failures and out-of-area recovery use native screens.

Only the [bundled renderer](../apps/mobile/catalog-home.tsx) interprets the layout. It receives display data through the native bridge. Supabase remains authoritative for the catalog. Swift handles credentials, saved addresses, the basket, checkout and recovery. New component types, actions, tabs and schemas still require an app build. The Android, delivery and web shopping clients do not render this configuration.

### Reproducing the Home build

Use the simulator prerequisites below. Run `scripts/test-embedded-catalog.sh <simulator-udid> --home` for the isolated Home UI suite. The simulator fixtures use a frozen catalog response and three published states. For the internal archive follow the signing steps below, using `catalog-home.tsx` with `EXPO_UNSTABLE_TREE_SHAKING=1 EXPO_UNSTABLE_METRO_OPTIMIZE_GRAPH=1` and `python3 scripts/prepare-catalog-pilot.py "$work" --internal --home`. Keep the staging guard and internal-only export. Confirm the new build is Testing in **ZooGet Internal**.

## Earlier embedded Categories builds

[Tokens](../apps/mobile/src/tokens.ts) take ZooGet's palette from the shared core and define spacing, typography, 48-point controls, card widths and large-text behavior. The [product section](../apps/mobile/src/catalog/ProductSection.tsx) takes a list, locale, quantity map, lock state and a quantity callback. It has no sign-in, payment or navigation dependency. The [card](../apps/mobile/src/catalog/ProductCard.tsx) displays supplied names, pack, prices, dates and label details. The [quantity control](../apps/mobile/src/catalog/QuantityControl.tsx) uses the same constraints as its host. A photo failure falls back to known sample artwork for test products or category imagery.

### Embedded Categories check

The [JavaScript entry](../apps/mobile/catalog-native.tsx) registers a single React Native surface. The [SwiftUI host](../apps/ios/CatalogPilot/EmbeddedCatalog.swift) passes catalog rows, quantities, matching favourite IDs, a lock flag and language. A short-lived surface identifier and revision bind taps to that render. The host rechecks the session, product and limit before changing the existing basket. Tapping a card opens native details. The heart updates the same saved products as Home. React Native receives no session identifier, credential, address, PIN, payment information or navigation authority. It cannot set prices. A missing bundle, an explicit render failure or a readiness timeout returns to native browsing.

Both the simulator and internal variants use the existing customer target and its Swift Package Manager payment dependency. The [test script](../scripts/test-embedded-catalog.sh) creates an isolated build directory. It links React Native core, its dependencies and Hermes without adding the Expo application delegate or its separate payment SDK. The default checked-in project stays native. The generated internal variant is an explicit staging build. The [React Native integration guide](https://reactnative.dev/docs/integration-with-existing-apps) explains the native host pattern.

Use Node 24, the locked workspace dependencies, CocoaPods, XcodeGen and a booted iOS simulator. The script expects the three prebuilt React Native frameworks under `apps/mobile/ios/Pods`. If absent, generate those dependencies in a clean checkout with `cd apps/mobile && corepack pnpm exec expo prebuild --platform ios --no-install && cd ios && pod install`. No additional app needs to launch. From the repository root run the checks below. Replace the simulator ID with a booted simulator from `xcrun simctl list devices booted`.

```sh
node --test scripts/expo-product-section.test.mjs
scripts/test-embedded-catalog.sh <simulator-udid>
```

Only simulator tests use synthetic account fixtures. Internal iPhone builds bundle the component code and read product data through the same native Supabase client as Home.

### Creating the internal archive

Use the pinned Release device frameworks for React, ReactNativeDependencies and Hermes. Create a clean directory for each archive. The build preparation script checks their Release markers and ARM64 slices, copies the runtime before changing permissions, and adds a device staging check. The default invocation without `--internal` targets the simulator.

```sh
work=$(mktemp -d "${TMPDIR:-/tmp}/ZooGetInternal.XXXXXXXX")
(
  cd apps/mobile
  CI=1 EXPO_OFFLINE=1 EXPO_NO_DOTENV=1 EXPO_NO_TELEMETRY=1 corepack pnpm exec expo export:embed \
    --platform ios --entry-file catalog-native.tsx --dev false --max-workers 2 \
    --bundle-output "$work/main.jsbundle" --assets-dest "$work"
)
python3 scripts/prepare-catalog-pilot.py "$work" --internal
```

Archive the ZooGet scheme from `$work/ZooGet.xcodeproj` with the existing customer signing team, unique build number and approved staging settings. Verify the bundle identifier, bundled JS, images, ARM64 executables, framework privacy manifests, native Razorpay SDK, disabled paid pilot flags and deep code signature. Export as **TestFlight Internal Only** with the original build number. Verify the [customer group](native-apps.md#distribution) after processing.

### Testing Build 24

1. Update **ZooGet** through **ZooGet Internal** and sign in as usual. Select the **Categories** tab in the bottom bar. Home shortcuts open the matching shopping aisle. Switch to Home and tap the bottom Categories tab to open the winter screen again.
2. On the blue **Preview** screen, try the horizontal category row, search for rice, sort, open the tea special and add an item. The 15-minute estimate, address example, discounts and 17 sample products are illustrative. A separate memory-only model powers the sample basket, details and favourites. Checkout is disabled there. Leaving the preview discards sample changes.
3. Tap **Shop catalog** for staging. The existing Supabase catalog and basket should be unchanged. Tap **Winter preview** to return to the seasonal screen. The blue button stays available while the shopping basket is locked.
4. If a test checkout is already open, close its sheet and select **Categories**. The seasonal screen includes **Return to test checkout**. Add a sample item, then use the return button and verify that the original checkout still has the same items and amount. No payment or release is needed to view the preview. The original reservation timer continues to run.
5. Check the seasonal screen with accessibility text sizes. It uses SwiftUI for larger text and as a fallback if the React Native view fails to load. Both renderers use the isolated sample model.
6. For the combined staging build, follow the archive steps above with `catalog-internal.tsx` and `--internal --winter-catalog`. For the matching simulator test, use the same entry with `--winter-catalog` alone. The standalone `catalog-winter-preview.tsx` and `--winter-preview` are restricted to a separate simulator ID. Never archive that simulator app. The standard Build 22 entry remains independent of the winter artwork.

### Testing Build 22

1. In TestFlight update **ZooGet** in **ZooGet Internal**. Sign in with the usual staging account. Use a serviceable saved address if needed.
2. Open **Categories**. Compare scrolling and responsiveness with **Home**. Filter by category, save a product using the heart, open its details and change the quantity.
3. Confirm Favourites and the basket show the changes. Switch to Home, return to Categories and check the same count in Tamil. Checkout, sign-in, location, order history and payment remain native.
4. Use normal system text sizes and a nonempty catalog of up to 60 products to exercise the embedded grid. Accessibility sizes and larger catalogs use the native grid. Empty or failed catalog loads use the existing native status and retry UI. The fallback keeps browsing available if the embedded surface cannot start.

## Before expanding beyond this internal test

1. Compare the native and embedded categories using the same ordered set of 50 sample products, images, locales, text sizes, device and cache conditions. Include compact and large iPhones.
2. Measure cold and warm first usable frame, tap response, scroll frame drops, peak and retained memory after repeated navigation, app size and accessibility. Record repetitions and distributions. Do not infer speed from a screenshot.
3. Check VoiceOver, large Tamil labels, offline startup, stale callbacks, account switches, very rapid taps, price and stock changes, long catalogs, locked checkout, favourites and product details. Preserve native navigation, restore and fallback behavior. Validate the signed archive and privacy reports with a single payment SDK.
4. Keep distribution internal until device measurements and tester feedback support expanding the integration. Android needs a compatible React Native toolchain and a Compose host, with equivalent lifecycle and recovery tests. Google Play remains on hold.

Android and Next.js retain their existing renderers. The iOS variant uses a bundled runtime with no remote layout or code delivery.
