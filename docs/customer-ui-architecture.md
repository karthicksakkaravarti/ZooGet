# ZooGet customer interface

## One customer app on each platform

ZooGet keeps its SwiftUI and Kotlin customer apps. Starting with internal Build 25, iPhone Home embeds the React Native storefront and category filters. This incremental approach is called brownfield integration. Expo remains a local component and regression test tool. Customers install ZooGet. Riders install ZooGet Delivery. Both retain their existing TestFlight groups and bundle identifiers.

[Requested design reference](https://blinkit.com/blog/building-blinkits-own-react-native-design-library/) describes a reusable component library, documented variants and checks on each platform. Blinkit's [June 2021 report](https://lambda.blinkit.com/the-final-call-the-good-and-the-bad-of-react-native-eaea62395319) described about 80% React Native at that time. For ZooGet the useful measure is how reliably a customer can find, add and order the right item on each device.

## Current boundaries

| Surface | Today | Share first | Keep with the existing owner |
| --- | --- | --- | --- |
| Customer iPhone | SwiftUI, four tabs | Custom Home, compact cards and a floating cart on internal Build 27 | Account, Keychain, navigation, location, payment, order recovery |
| Customer Android | Kotlin and Compose | Same catalog states and touch targets | Session, permissions, payment callback and lifecycle |
| Shared shopping code | React Native, TypeScript | Embedded product section and reusable cards | The host passes catalog, language, counts and basket lock |
| Web and Hub Operations | Next.js | Shared TypeScript catalog rules, colors and price formatting | Staff authorization, order queue and deployment configuration |
| Delivery iPhone | SwiftUI, five tabs | Typography, spacing, bilingual interaction patterns | Rider access, assignment, navigation, handoff and incident data |

The clients read the same Supabase contracts. Categories, catalog facts, address coverage, inventory holds, final prices and order transitions remain server decisions. Product, price, photo, stock and coverage changes from [Hub Operations](https://zoo-get.vercel.app/operations) appear when the app refreshes that data. Admins can publish a Home layout using the components and fields supported by the installed build. Executable iPhone changes continue to go through internal TestFlight. No over-the-air update channel was introduced.

## Compact shopping and checkout on customer iPhone Build 27

Once assigned to **ZooGet Internal**, install ZooGet 0.1.0 (27) through TestFlight. Build 26 uses the previous product cards and basket. These changes target the customer iPhone app and the web preview. The delivery app and Play distribution are unchanged.

1. In [Storefront](https://zoo-get.vercel.app/operations#storefront), select **Layout → Product grid → Columns**. New grids start at three. Existing designs keep their published count. Select three for a compact row and check the phone preview in both languages. Smaller screens and larger text can reduce the column count.
2. Tap **ADD** on two products in the preview. Check the floating **View cart** count, thumbnails and subtotal. Adjust quantities, switch shop tabs, and dismiss the summary. Preview quantities and hearts are temporary and cannot place an order. Publishing only changes the design.
3. In the iPhone app, refresh Home. Add two products, change a quantity and open **View cart**. Compare its count with the quantities in Checkout. A stock hold and a pending payment can lock edits. Open Search from an editable cart to add more items. Moving a line to Favourites saves the product and removes its full quantity from the cart.
4. Check recommendations against the available catalog. Offers require a genuine higher printed MRP. The Share button prepares only the shopping list. Never include address, payment or account details in a shared list.
5. Select a serviceable test address. Review the item subtotal and hold stock, then check the amount and **Test mode** before continuing. An item hold alone does not create an order. The native payment flow still checks server status before showing confirmation. On smaller screens and with large text, scroll to reach the address and payment actions.
6. Check the return animation, the cart after changing tabs and the larger text and Reduce Motion settings. iOS 18 and later can zoom from the cart into Checkout. Older systems and Reduce Motion use the standard presentation.
7. If a payment is pending after a restart, **Review checkout** uses the saved payment amount. When the original item list is unavailable, the app hides Share and the item count until the payment is resolved. The simulator test `testRestoredPaymentDoesNotShareOrAnnounceTheRefreshedCart` changes a ₹28 item to ₹42 between launches and verifies that the pending total stays ₹28.

The native host remains the single source of cart quantities across embedded Home, native Search, Favourites, repeat orders and Checkout. No new payment endpoints or database migrations are needed. Run the Home scheme checks below, including `testCompactCardsFloatingCartAndCheckoutRoundTrip`. The standard customer scheme also covers the suggestion, Favourites, address, hold and payment flows using isolated simulator data.

## Storefront on customer iPhone Build 26

Open [Hub Operations → Storefront](https://zoo-get.vercel.app/operations#storefront) in a new tab and sign in as the Ramanathapuram city center staging admin. The Store group in the sidebar contains **Catalog** for products and **Storefront** for Home. Reload any old editor tab before making changes. The [V2 migration](../supabase/migrations/20261210004600_store_design.sql) imports the last published Build 25 layout once. Older clients keep reading V1. Each version has its own publication history.

1. Under **Themes**, select a design or choose **New theme**. Name it and adjust header, gradient, canvas, text, buttons, tiles, corners and decoration. The selected theme becomes the default when published.
2. Under **Shop tabs**, name a tab in English and Tamil. Use a category, the full catalog or **Choose products**. Drag listed items into the selection in display order. Assign an icon or image, reorder tabs and choose **Make default** on the starting tab.
3. Under **Layout**, drag a block onto the page list or phone. The arrow buttons also work for touch and keyboard users. To replace a campaign, hide it or remove it. Add an image banner, set its height and optionally choose a tab to open. Clear both titles for artwork without text. Set **Visible on** to restrict a block to specific tabs.
4. A tab controls which available items its shelves, campaigns, grids and search can show. A block can narrow that selection. A campaign leads with the first matching product and shows up to four other tab shortcuts. Empty product sections disappear. Include a grid on tabs where customers should see every assigned item. A search or tab bar at the start stays pinned when space allows.
5. Use the right-hand preview or **Preview** on a narrow screen. Check English and Tamil, banner links, search and the default tab. The [page model](../packages/core/src/design-page.ts) and customer catalog response are shared. Font metrics and device size can vary. Native address, basket and payment interactions require the iPhone app.
6. Edits and new image previews stay in the current browser tab until confirmation. Undo and redo are local. **Publish layout** opens a second review starting on the default tab. Only confirm a design suitable for everyone using this hub on Build 26. If another admin published first, refresh and review before editing again.
7. In TestFlight open ZooGet Build 26, sign in and pull down on Home, return from Search or bring the app to the foreground. Check the header and background during a slow pull, switch tabs, compare prices and verify the basket survives refresh. **Undo last publish** restores the prior design at a higher revision. Refresh again to see it.

### Publication boundaries

A layout supports up to 20 editable themes, 24 shop tabs and 64 blocks. Search and the tab bar are optional singletons. Add multiple campaigns, image banners, text blocks, spaces, tab tiles, shelves and product grids. A manual selection accepts up to 100 unique listings. The full layout must fit 160 KiB. Keep the native app navigation separate from the shop tabs.

The portal accepts JPEG, PNG and WebP files up to 12 MiB and 40 megapixels. It flattens transparent areas onto white, strips metadata and scales the longest side to at most 1920 pixels. Confirmation sends the referenced JPEGs to the public storefront-media bucket with unique immutable names and a 2 MiB limit each. Only use public artwork. Uploads happen before the revision write and may remain if a publish fails. Removing or undoing a banner leaves stored files available to earlier revisions.

The [shared contract](../packages/core/src/store-design.ts) accepts only known display fields and internal tab links. The database checks membership, revision, hub listings and storage metadata. The embedded renderer receives no staff credentials or payment data. Missing or incompatible configuration retains the current valid layout or uses the bundled default on cold launch. The native store handles unavailable embedded views and out-of-area recovery. Supabase controls availability and prices. Swift handles credentials, address, basket, checkout and recovery. New executable features, block types or top-level app destinations require another build. Android, delivery and web shopping clients currently use their own screens.

### Reproducing the Home build

Use the simulator prerequisites below. Run `scripts/test-embedded-catalog.sh <simulator-udid> --home` for the isolated Home UI suite. The simulator fixtures use a frozen catalog response, a publication and rollback sequence, and a custom banner with a manually assigned tab. For the internal archive follow the signing steps below, using `catalog-home.tsx` with `EXPO_UNSTABLE_TREE_SHAKING=1 EXPO_UNSTABLE_METRO_OPTIMIZE_GRAPH=1` and `python3 scripts/prepare-catalog-pilot.py "$work" --internal --home`. Keep the staging guard and internal-only export. Confirm the new build is Testing in **ZooGet Internal**.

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
