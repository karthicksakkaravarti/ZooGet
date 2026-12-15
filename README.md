# ZooGet

ZooGet is a grocery delivery app for the Ramanathapuram city-center pilot. The workspace contains a Next.js storefront and staff dashboard, separate native iOS customer and delivery apps, a native Android customer app and a React Native product grid embedded in the internal iOS customer build. Standalone Expo distribution is retired. The clients use the same Supabase backend.

[Brand guide and logo downloads](docs/brand.md)

[Native app testing and release plan](docs/native-apps.md)

[Customer UI architecture and internal iOS catalog test](docs/customer-ui-architecture.md)

[Saved places and coverage checks](docs/native-apps.md#change-delivery-location) covers the iPhone location sheet, delivery area recovery and checkout address protection.

[Delivery partner and dispatcher walkthrough](docs/native-apps.md#internal-staging-walkthrough) covers availability, pickup, issue reports and PIN recovery. The [staging workspace](supabase/migrations/20261210004570_staging_delivery_workspace.sql) is restricted to active riders and dispatchers. The [session checks](supabase/migrations/20261210004580_fulfillment_session_guards.sql) also protect queue reads and fulfillment writes after sign-out. On a transient database conflict, retry the same request ID.

The customer iOS app uses Home, Categories, Search, Orders and Account after sign-in. Apply [the delivery target migration](supabase/migrations/20261210004560_customer_delivery_targets.sql) after the earlier migrations. An eligible customer can see the hub's existing time target on an active order. Missing or inconsistent evidence leaves the timeline available without a time estimate. [Customer verification steps](docs/native-apps.md#verify-the-iphone-storefront)

## Run locally

Use Node.js 24 and pnpm 10.30.0.

```sh
pnpm install --frozen-lockfile
pnpm dev:web
```

Open `http://localhost:3000`. The legacy Expo harness remains available for local component regression checks with `pnpm dev:mobile`. Use an SDK-compatible development build or Expo client on a phone or simulator. The Expo server can share the local preview with a phone on the same network.

With no Supabase configuration, the apps show a sample catalog and let you preview the basket. Checkout and payments are inactive. With Supabase connected, the storefront reads from the staging data. Hosted delivery eligibility stays closed until operations supplies and approves the tested city-center polygon.

```sh
pnpm check
```

This runs workspace type checks, storefront and payment-handler regression tests, and the Next.js production build. GitHub Actions runs these checks for pull requests and pushes to `main`. A separate CI job starts a fresh local Supabase PostgreSQL 17 database, applies the migrations, and runs pgTAP. Its database is created on the runner and needs no hosted credentials.

## Connect Supabase staging

Create a staging project in Mumbai and use the versioned migrations in `supabase/`. A Supabase CLI user authorized for that project can apply them from the repository root.

```sh
supabase login
supabase link --project-ref YOUR_STAGING_PROJECT_REF
supabase db push
```

Set the project URL and publishable key together for each storefront. Copy the relevant example file or enter the values in your deployment settings.

| App | Local configuration | Variables |
| --- | --- | --- |
| Next.js | `apps/web/.env.local` | `NEXT_PUBLIC_SUPABASE_URL`, `NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY` |
| Expo | `apps/mobile/.env.local` | `EXPO_PUBLIC_SUPABASE_URL`, `EXPO_PUBLIC_SUPABASE_PUBLISHABLE_KEY` |

These client variables are public by design. Keep database passwords, secret keys, service-role keys, and deployment credentials out of this repository and client builds.

### Phone sign-in for rollout

Supabase Auth issues and verifies the OTP. The signed `send-sms` Edge Function sends it through the approved MSG91 SMS flow template. The ZooGet staging project rejects SMS dispatch. Rehearse provider acceptance and retry handling with `node --test supabase/functions/tests/auth-sms.test.ts` after installing workspace dependencies. [Supabase Send SMS Hook](https://supabase.com/docs/guides/auth/auth-hooks/send-sms-hook) · [MSG91 Send SMS](https://docs.msg91.com/en/sms/send-sms)

When live SMS is approved, apply `20261210002500_auth_sms_delivery.sql` and deploy `send-sms` to the approved production project. In that project's Edge Function secrets, set `ZOOGET_MSG91_AUTH_PROJECT_URL` to the exact project API origin, `ZOOGET_AUTH_SMS_HOOK_SECRET` to the Supabase-generated `v1,whsec_…` signing secret, and `MSG91_AUTH_KEY`, `MSG91_AUTH_SMS_TEMPLATE_ID`, and `MSG91_AUTH_SMS_OTP_VARIABLE` to the approved MSG91 credentials and template settings. Register the project's `/functions/v1/send-sms` URL as its Send SMS hook using the same signing secret. Set `ZOOGET_ENABLE_MSG91_AUTH_SMS` to `1` for the approved rollout. Remove the flag and disable the hook to stop dispatch.

Verify sign-in with an approved physical-device test number and confirm handset delivery using MSG91's delivery reports. The Edge Function logs provider acceptance, rejection, and throttling without logging phone numbers or OTPs. The private replay ledger stores a hashed delivery identifier, state, and timestamp.

### Staff verification for the paid pilot

Release `20261210004000_production_pilot_staff_mfa.sql`, Hub Operations, and the `pilot-capture-refund`, `pilot-item-refund`, and `pilot-settlement-reconciliation` Edge Functions together. In the designated Ramanathapuram pilot, staff with an active admin, picker, or dispatcher role complete authenticator verification after sign-in. The database checks the signed Supabase assurance claim on protected staff routes. The three financial Edge Functions verify the same session with Supabase Auth before accessing service credentials or the payment provider. [Supabase Auth MFA](https://supabase.com/docs/guides/auth/auth-mfa)

Keep pilot intake paused during first setup. Verify the identity and assigned role of each staff member, then have them scan the setup code in Hub Operations and enter their authenticator code. During the rehearsal, sign out and sign back in to confirm the verification step appears before staff data loads. Check catalog and order access under the assigned role. Confirm a delivery partner can see their own assignment and complete the handoff with the customer PIN. [Supabase authenticator setup](https://supabase.com/docs/guides/auth/auth-mfa/totp)

### Checkout reservations

With a signed-in customer, a verified location, and an enabled checkout hub, the storefront can hold basket stock for ten minutes. PostgreSQL validates the quantities and delivery area, records the current prices, and releases availability when the hold expires or the customer releases it. A retry after a connection failure reuses the same request ID. The migration initializes checkout in the closed state.

From a fresh local environment, run `supabase db start` and `supabase test db` to repeat the database CI job. [Supabase CI testing](https://supabase.com/docs/guides/deployment/ci/testing)

### Invite-only production pilot checkout

Apply `20261210002600_production_pilot_checkout.sql` with the other tracked migrations. Before connecting a production storefront, the database owner must run `select zooget_private.designate_production_pilot();` on the approved production project. Designation requires a closed hub and a fresh checkout database. Keep the staging project undesignated for Sandbox and Razorpay Test Mode rehearsals. The designation stays in place during a pause or recovery.

Start with intake closed. After the rollout owners approve the Ramanathapuram city-center polygon, schedule, and capacity, the database owner pins the enabled zone ID and its `admin_revision`, and the enabled checkout window policy's `revision`, in `zooget_private.pilot_checkout_policy`. The owner records invited Auth user IDs and their validity periods in `zooget_private.pilot_checkout_invites`. PostgreSQL checks the confirmed phone in the Auth account and requires a current invite, the approved polygon, and an active window with capacity for a new hold. Payment start and first binding also require the order's saved v2 delivery address. Shoppers and staff have no direct roster or approval access.

Keep intake closed until the production payment, refund, settlement and device gates pass. To pause intake, use the hub checkout control or set `intake_enabled` to false. To remove access for one shopper, revoke that invite. Geometry or schedule changes require pinning the new reviewed revisions before new intake can continue. Order history and reconciliation of previously bound payments remain available during a pause. Designation and the approvals require database-owner access. [Production Launch Plan](https://docs.google.com/document/d/1LbPPzfyb2v15VhQVaIOLhBge5ILud7MMc_Oveg0q5aI/edit)

### Approved pilot checkout quotes

Migration `20261210002700_production_pilot_checkout_quotes.sql` adds the approved pricing and consent records for designated production. With the hub paused, the database owner inserts an inactive `zooget_private.pilot_pricing_policies` revision with the finance approval reference, delivery fee and delivery tax amounts. Add `zooget_private.pilot_product_prices` rows with each approved catalog unit price and the included and additional tax in paise. Activate the revision in the same transaction as retiring the previous active revision. A catalog price change needs a matching approved price before ZooGet can issue a new quote.

`customer_checkout_quote_v1` gives the signed-in buyer the INR breakdown for their addressed reservation. `accept_checkout_quote_v1` records consent to the exact quote ID. The quote holds the merchandise subtotal, delivery fee, included tax, additional tax and payable total until the reservation expires. Included tax is part of the listed prices. Charges use the merchandise subtotal plus the delivery fee and additional tax. Payment preparation and first binding require consent to the saved amount. A confirmed order keeps the item subtotal, with the payable amount and pricing evidence linked through its payment.

The customer web, Expo, native iOS and native Android Basket screens show the breakdown and record consent. The web build reads `NEXT_PUBLIC_ZOOGET_PILOT_QUOTE_SUPABASE_URL`, Expo reads `EXPO_PUBLIC_ZOOGET_PILOT_QUOTE_SUPABASE_URL`, and both native builds read `ZOOGET_PILOT_QUOTE_SUPABASE_URL`. For an approved pilot build this value must match the connected Supabase project origin exactly. Leave it unset on staging.

Rehearse with synthetic approved amounts and capture IDs. Production pricing, the customer quote on signed pilot builds, live provider configuration, and refund and settlement rules require approval and verification before paid intake opens.

### Pilot Razorpay payment and capture

Migrations `20261210002800_production_pilot_payment_adapter.sql` and `20261210002900_production_pilot_webhook_receipts.sql` add service-only payment and webhook RPCs for the designated pilot. The `pilot-checkout-payment` Edge Function authenticates the buyer and uses the accepted quote's exact INR payable. It returns a Razorpay order only after checking its receipt, binding that order to the quote, and rechecking pilot admission. Status and confirmation can reconcile existing bindings after a pause. Checkout uses a deterministic receipt for retry, and verified capture drives order creation and stock deduction. [Razorpay order API](https://razorpay.com/docs/api/orders/create)

The separate `pilot-razorpay-webhook` Edge Function verifies the raw payload signature and expected merchant account. It commits the verified payment ID, provider order ID, amount, currency and outcome before acknowledging delivery. Exact retries preserve the original capture, and changed signed amounts or identifiers are retained for review. Capture evidence is private. Late or extra captures can require refunds, and unmatched receipts remain available for reconciliation. [Razorpay webhook verification](https://razorpay.com/docs/webhooks/validate-test)

Use the approved Supabase origin for `ZOOGET_PILOT_RAZORPAY_SUPABASE_URL`. The customer adapter requires `ZOOGET_ENABLE_RAZORPAY_PILOT_PAYMENTS=1`, `RAZORPAY_LIVE_KEY_ID` and `RAZORPAY_LIVE_KEY_SECRET`. The webhook has its own enable setting `ZOOGET_ENABLE_RAZORPAY_PILOT_WEBHOOK=1` and requires `RAZORPAY_LIVE_ACCOUNT_ID` and a distinct `RAZORPAY_LIVE_WEBHOOK_SECRET`. Keep pilot settings unset in ZooGet staging. Pause new orders through the database intake control so that webhook capture and reconciliation can continue for existing bindings.

The customer builds require a separate payment opt-in, `NEXT_PUBLIC_ENABLE_RAZORPAY_PILOT_CHECKOUT=true` for web, `EXPO_PUBLIC_ENABLE_RAZORPAY_PILOT_CHECKOUT=1` for Expo, and `ZOOGET_ENABLE_RAZORPAY_PILOT_CHECKOUT=1` for native iOS and Android. Leave these unset on staging. After the buyer accepts the quote, the apps open Razorpay with the verified payable and its bound live order. The Basket can check an interrupted payment. After the stock hold ends, the buyer can start a new basket and check earlier payments separately. A confirmed order or refund review requires server verification. Earlier payment results leave the later basket intact.

Before enabling a paid pilot, verify customer checkout on the signed builds, approved finance configuration, late and unmatched payment handling, refunds and settlements.

### Pilot payment exceptions and capture refunds

Migrations `20261210003000_production_pilot_payment_review.sql` and `20261210003100_production_pilot_capture_refunds.sql` add the **Pilot payment exceptions** tab for active Ramanathapuram city-center admins on the configured pilot build. A case shows the capture, webhook receipt, conflicting evidence, and replay history under one reference. After checking the matching order, an admin can retry the original verified receipt for an unmatched capture. A conflicting case requires investigation before any new refund submission.

For an eligible late or extra capture, review the full INR amount, enter a reason, and confirm the refund to the original payment method. ZooGet records the approved amount and attempt before contacting Razorpay. **Check refund status** reconciles provider evidence without submitting a refund. After an interrupted submission, reopen the case and explicitly retry with its recorded attempt and reason. The case resolves when an exact provider refund is verified as processed. The audit records the initiating admin and verified state transitions. [Razorpay normal refunds](https://razorpay.com/docs/api/refunds/create-normal)

`pilot-capture-refund` uses the approved `ZOOGET_PILOT_RAZORPAY_SUPABASE_URL`, the live Razorpay credentials and the dedicated `ZOOGET_ENABLE_RAZORPAY_PILOT_CAPTURE_REFUNDS=1` setting. Keep that setting unset during staging rehearsals. Before paid rollout, verify the refund operator workflow and settlement reconciliation with finance.

### Pilot settlement reconciliation

Migration `20261210003200_production_pilot_settlement_evidence.sql` lets the settlement Edge Function read verified capture and refund evidence for the active Ramanathapuram city-center admin. Hub Operations shows **Pilot settlements** when `NEXT_PUBLIC_ENABLE_RAZORPAY_PILOT_SETTLEMENTS=true` on the exact approved pilot project. The function `pilot-settlement-reconciliation` uses `ZOOGET_ENABLE_RAZORPAY_PILOT_SETTLEMENTS=1` and the existing approved project and live Razorpay settings. Leave both switches off on staging. Admins can check past settlements while intake is paused.

Select the date of the Razorpay settlement report. The report looks up pilot payments and refunds by provider ID across capture dates, compares their amount and order with ZooGet evidence, and checks each relevant Razorpay batch and UTR. Net is provider credits less debits. The merchant batch amount can include entries outside ZooGet. The report groups those entries into unattributed totals without listing individual transactions. Missing refund evidence, conflicting amounts, and batch discrepancies require review. Reports with more than 500 merchant rows or 20 relevant batches for the selected day return a limit message. [Razorpay settlement report API](https://razorpay.com/docs/api/settlements/fetch-recon) · [Razorpay settlement details API](https://razorpay.com/docs/api/settlements/fetch-with-id)

Finance must compare the merchant batch amount and UTR against the bank statement before signing off a payout. The report reads provider records and displays their status, including payouts that Razorpay has marked processed.

### Sandbox checkout and orders

Apply the migrations through `20261210000700_staging_razorpay_checkout.sql` and deploy `checkout-payment` and `razorpay-webhook` to the ZooGet staging project. In the Razorpay dashboard's **Test Mode**, generate the API key and create a webhook for `payment.captured` at `https://ylmsejecbgavymaqscjt.supabase.co/functions/v1/razorpay-webhook`. Use a separate signing secret for the webhook. Verify that test payments are captured automatically.

Store `RAZORPAY_TEST_KEY_ID`, `RAZORPAY_TEST_KEY_SECRET`, and `RAZORPAY_TEST_WEBHOOK_SECRET` in staging Edge Function secrets. Set `ZOOGET_ENABLE_RAZORPAY_TEST_PAYMENTS=1` once those values and the webhook are ready. The payment handlers require the exact staging project and a Razorpay Test Mode key ID. Add the approved customer to the existing private staging tester roster. Configure `NEXT_PUBLIC_ENABLE_STAGING_CUSTOMER_EMAIL=true` for the staging web sign-in and `NEXT_PUBLIC_ENABLE_SANDBOX_PAYMENTS=true` to expose the test payment button once the gateway is ready. [Test Mode keys](https://razorpay.com/docs/payments/dashboard/account-settings/api-keys) · [Webhook validation](https://razorpay.com/docs/webhooks/validate-test)

Sign in on the staging web storefront with the approved customer, check location in Ramanathapuram city center, hold basket items, and complete the payment using Razorpay's test details. Confirm the order in iPhone **Orders** and find the matching **Test order** in Hub Operations. Repeat with a failed payment and verify the order stays unconfirmed. The server verifies captured payments and settles each capture once. Captures that arrive after the hold expires enter the refund review ledger. [Test payment details](https://razorpay.com/docs/payments/payment-gateway/web-integration/standard/integration-steps#2-test-integration)

### Hub fulfillment

Staff sign in on `/operations` and delivery partners sign in on `/delivery`. For the staging pilot, use separate confirmed email accounts and enable staging staff email sign-in on the web deployment. An authorized database operator assigns active city-center memberships in `zooget_private.hub_staff_memberships`. Assign `picker` for picking and packing, `dispatcher` for rider assignment and handoff, and `rider` for assigned deliveries. Give the rider an active membership and a display name so dispatchers can select them.

Apply the staging migrations through `20261210000600_fulfillment_queue_details.sql`. Find the confirmed test order in **Order queue** using the same short reference shown in iPhone **Orders**. Select **Start picking**, **Mark packed**, **Assign delivery partner**, then **Dispatch**. In a separate browser session, the selected partner can open **My deliveries** and use the customer’s six-digit PIN to confirm handoff. Repeated incorrect codes temporarily lock confirmation. On iPhone, refresh the order after each update and select **Show delivery PIN** when the order is out for delivery. After handoff, refresh to see **Delivered**.

With `20261210000800_delivery_addresses.sql`, the customer iOS beta can attach a verified map pin, address line, and landmark to a stock hold. The order keeps that snapshot. Dispatchers and assigned riders see the address and landmark in the staging portal, and the assigned rider can see the same details in ZooGet Delivery. [Test the address and handoff](docs/native-apps.md#verify-delivery-address-and-handoff)

### Staging cancellation and refunds

Apply `20261210000900_staging_order_cancellation.sql` to ZooGet staging and deploy `staging-order-cancellation`. Enable `ZOOGET_ENABLE_RAZORPAY_TEST_REFUNDS=1` alongside the existing Razorpay Test Mode checkout configuration. The server requires the staging origin, the test gateway configuration, and a signed-in owner. To start a cancellation, the customer must be on the staging checkout tester roster and the order must still be **Confirmed**.

Cancelling restores the stock and removes the order from the fulfillment queue in one transaction. A Razorpay Test Mode capture receives a full test refund for the original amount. If the provider response is interrupted, **Check refund status** reuses the same refund receipt. Simulated no-charge orders show **No refund required**. Admins can review the order reference, amount, and refund state under **Cancellations** in Hub Operations. [iPhone test steps](docs/native-apps.md#verify-cancellation-and-a-test-refund)

### Staging item refunds

Apply `20261210001000_staging_item_refunds.sql` and deploy `staging-item-refund` to ZooGet staging. Enable `ZOOGET_ENABLE_RAZORPAY_TEST_ITEM_REFUNDS=1` with the existing Test Mode payments and refunds configuration.

In **Hub Operations → Item refunds**, an active hub admin can find a delivered Razorpay Test Mode order, choose an item and quantity, select **Missing item** or **Damaged item**, then review and submit the refund. The server uses the amount paid per unit and checks the remaining item quantity and refundable amount. Each request has an immutable receipt for retry. Pending refunds can be checked in the portal, and the customer can see them in iPhone Orders. The order stays **Delivered** and its stock counts stay as recorded at fulfillment. [Test an item refund](docs/native-apps.md#verify-an-item-refund)

### Staging payment review

Apply `20261210001100_staging_capture_refunds.sql` and deploy `staging-capture-refund` to ZooGet staging. Enable `ZOOGET_ENABLE_RAZORPAY_TEST_CAPTURE_REFUNDS=1` with the existing Test Mode payments and refunds configuration.

To test an expired hold, start Razorpay Test Mode checkout with an approved staging buyer and a test SKU, let the hold expire, then complete the test payment. The customer should see the refund-review message. Verify the late capture creates zero orders and leaves the test SKU's stock available.

Sign in to [Hub Operations](https://zoo-get.vercel.app/operations) as a hub admin and open **Payment review**. Find the case by its amount and capture time, choose **Review test refund**, then choose **Submit full test refund**. If it remains pending, use **Check refund status**. Each case has a durable receipt for safe retries. An extra capture against a reservation that already has a valid order shows the related order reference so staff can identify it during review. The refund applies to the selected capture and leaves the existing order intact.

### Staging stock discrepancies

Apply `20261210001200_staging_stock_discrepancies.sql` to ZooGet staging. Use a dedicated sandbox or Razorpay Test Mode order for the Ramanathapuram city-center hub.

1. Sign in to [Hub Operations](https://zoo-get.vercel.app/operations) with a picker account and start picking the test order. Report the item and the number of units missing. Leave the order in **Picking** while the discrepancy is open. The report leaves inventory and the payment unchanged.
2. Ask a hub admin to open **Stock discrepancies**. After staff physically set aside replacement units of the same item, confirm the replacement in the portal. ZooGet allocates those units only from stock available after active checkout holds and records the before and after counts.
3. Return to **Order queue** and refresh. Once every reported item is resolved, pack the full order and continue with assignment and delivery. The original quantity, price, and payment remain in the customer order.

If there is no replacement stock, the order stays on hold. Resolve after replenishment and physical verification.

### Staging product recall rehearsal

Apply `20261210001300_staging_product_recalls.sql` to ZooGet staging. Use a dedicated sandbox SKU in Ramanathapuram city center. Keep each received batch physically separate and labeled.

1. In [Hub Operations](https://zoo-get.vercel.app/operations), add a disabled SKU with zero stock. Open **Product recalls** and receive a lot with its supplier, package lot code, and unit count. When a lot is exhausted, disable the SKU and finish its existing orders and holds before receiving the next lot.
2. Place a sandbox order. Start picking as a staging picker and enter the lot code from the actual package. A trace-enabled order can be packed after all its lot codes have been verified.
3. As a hub admin, open a recall for the selected lot and record the reason. ZooGet stops new sales of the SKU, pauses affected fulfillment, and keeps the remaining units out of checkout. Review the affected order references and their lot verification status. Untagged historical orders require a separate review.
4. Verify another lot’s delivered order is absent from the affected list and that a fresh checkout cannot buy the recalled SKU. Inspect held orders before deciding on customer contact, refunds, or stock disposal.

### Staging payment reconciliation

Apply `20261210001400_staging_payment_reconciliation.sql` and deploy `staging-payment-reconciliation` to ZooGet staging. Enable `ZOOGET_ENABLE_RAZORPAY_TEST_RECONCILIATION=1` with the existing Razorpay Test Mode settings.

In [Hub Operations](https://zoo-get.vercel.app/operations), open **Payment reconciliation** as a hub admin and choose an India Standard Time capture date. Review the captured total, processed and unresolved refunds, cases needing review, and the separate no-charge sandbox totals. The report shows current refund states for captures recorded that day.

For a Razorpay Test Mode entry, choose **Verify with Razorpay**. The check reads the payment and its refunds and compares them against recorded ZooGet evidence. Review discrepancies in the corresponding admin ledger. Live bank settlement review uses settlement IDs, fees, adjustments, and bank credits. [Razorpay settlements](https://razorpay.com/docs/payments/settlements)

### Staging order receipts and support

Apply `20261210001500_staging_order_aftercare.sql` to ZooGet staging. A signed-in customer can open the original receipt and create a support case from a completed staging checkout, including a cancelled order. The receipt lists the saved items, original order total, test refunds, and real charge of ₹0.

Migration `20261210003300_production_pilot_order_aftercare.sql` adds paid-pilot receipts and support for verified orders in the approved Ramanathapuram city-center deployment. Buyers can view the saved item lines, delivery fee, included and additional tax, and the amount captured for the accepted quote. They can open a categorized support case and check its status. Receipts and support remain available to the owner during intake pauses or after invite revocation. Active hub admins can review and resolve cases from **Order support** in Hub Operations. Opening or resolving a case does not change inventory or initiate a refund.

Use `NEXT_PUBLIC_ENABLE_PILOT_ORDER_AFTERCARE=true` for the approved web build, `EXPO_PUBLIC_ENABLE_PILOT_ORDER_AFTERCARE=1` for Expo, or `ZOOGET_ENABLE_PILOT_ORDER_AFTERCARE=1` for native iOS or Android. Each switch requires the exact approved pilot Supabase origin already used for quotes. Leave the switches off on staging. The receipt uses the original verified capture. Paid cancellations and order refunds require an approved policy and independently verified refund evidence.

### Paid pilot cancellation and full refunds

Migration `20261210003400_production_pilot_order_cancellation.sql` adds a private cancellation policy. It pins an approved revision at quote issuance and allows cancellation before picking. The full refund uses the verified accepted amount, including delivery and tax, and returns to the original payment method. Publish customer-facing terms and obtain finance and operations approval before activating a revision in the designated project. The migration seeds no active revisions.

On the exact pilot build, enable aftercare and set `NEXT_PUBLIC_ENABLE_PILOT_ORDER_CANCELLATIONS=true` for web, `EXPO_PUBLIC_ENABLE_PILOT_ORDER_CANCELLATIONS=1` for Expo, or `ZOOGET_ENABLE_PILOT_ORDER_CANCELLATIONS=1` for native builds. The `pilot-order-cancellation` Edge Function has a separate live switch, `ZOOGET_ENABLE_RAZORPAY_PILOT_ORDER_CANCELLATIONS=1`. Leave these switches off on staging. An interrupted response can be reconciled from Orders. Customers can check the current refund or continue the same pending request.

The cancellation transaction competes for the same order lock as picking. It restores sellable stock only after verifying the original lot and records withheld items in **Pilot cancellations**. Razorpay retries keep the original refund identity and amount. Only verified processed refunds count toward settlement, and conflicting captures require review. [Razorpay normal refund API](https://razorpay.com/docs/api/refunds/create-normal)

In [Hub Operations](https://zoo-get.vercel.app/operations), open **Order support** as a hub admin. Use the order and case references to review the issue. Mark the case resolved after handling it, then verify the new status after refreshing the customer receipt. Payment adjustments use the existing refund workflows. [iPhone test steps](docs/native-apps.md#verify-a-staging-receipt-and-support-case)

### Paid pilot picking, shortages, and recalls

Migrations `20261210003600` and `20261210003610` add a Hub Operations queue for orders backed by a verified paid capture. Set `NEXT_PUBLIC_ENABLE_PILOT_FULFILLMENT=true` for the web build that uses the approved, designated pilot Supabase project. The flag defaults to off on staging.

1. As a hub admin, open **Product recalls** to receive a physically segregated lot for a disabled, empty SKU. Enter the supplier, package lot code, and count.
2. As a picker, start picking in **Order queue**. Compare the package lot code to the ordered lot. If units are missing, report the SKU and quantity. The order stays in picking while the case is open.
3. As a hub admin, open **Stock discrepancies**. Physically set aside replacement units of the same SKU, pack size, and original lot when the order is lot-managed. Confirm allocation in the portal. ZooGet preserves existing checkout holds and records the inventory change. The picker verifies the replacement lot before packing.
4. Pack and assign the order. Dispatch it and have the assigned rider confirm the customer’s delivery PIN. Existing paid orders remain available to staff during an intake pause.

For a recall, open the lot in **Product recalls** and record the reason. ZooGet quarantines the lot and holds fulfillment for affected orders. Review the affected orders and any capture routed to **Pilot payment exceptions**. Follow-up and refunds require the approved policy and the existing payment review workflow.

### Count and reconcile shelf stock

Migration `20261210004530_inventory_cycle_counts.sql` adds **Inventory cycle counts** to Hub Operations for active city-center pickers and admins. Select a saleable lot by its code or product name and compare the shelf count with the expected quantity. Count saleable units still on the shelf, including units allocated to accepted orders that have yet to be set aside. Exclude units already separated for an order and units in quarantine. Unpaid checkout holds stay in the count because they reserve stock in the system.

Record the physical count, reason and evidence reference. A different active admin checks the same lot and the recorded count before entering an approval reference. An eligible correction only lowers available stock. Recall or cutoff, changed stock or activity, open replacement work, and uncertain lot allocations can prevent correction. A correction also cannot reduce stock below current checkout reservations. In those cases, the recorded count remains in history for review. If an approval response is interrupted, retry the same action to recover the original result.

### Recovering paid orders on a lot date or recall hold

Migrations `20261210004400`, `20261210004410`, and `20261210004420` record verified lot dates, hide stock past the approved cutoff, and pause picking and handoff for orders that contain the affected lot. Use **Receive stock lot** to copy the printed date and record the approved sell-through date and its evidence reference. At cutoff, record the units set aside separately from the ledger quantity.

Migration `20261210004500_held_order_safety_cancellation.sql` adds staff cancellation for lot-date holds after packing. Migration `20261210004510_pre_delivery_safety_holds.sql` adds separate approval scopes for lot-date holds before packing and recall holds at any active stage. When both holds apply, ZooGet reviews the order as a recall. Obtain Finance and Operations approval for the refund and physical stock handling for each scope before activating its revision in the designated paid-pilot project. Leave the web and Edge switches off on staging. These migrations create no active policy.

Under **Pilot cancellations**, a city-center admin with verified MFA can review the hold, order stage, and full refund amount before entering the incident reference. For a recall, review affected orders in **Product recalls** and use the existing recall incident reference. If the hold changes while you review it, ZooGet refreshes the queue so you can review the current hold. Cancellation removes any delivery PIN and records all order units as withheld from sale. ZooGet retains the accepted payment and lot history. Use **Check refund status** to read provider evidence. If the refund remains pending, select **Retry pending refund** and **Confirm refund retry** to continue the same attempt. The provider request retains the original receipt and amount. [Razorpay normal refunds](https://razorpay.com/docs/api/refunds/create-normal)

Enable `NEXT_PUBLIC_ENABLE_PILOT_SAFETY_ORDER_CANCELLATIONS=true` on the approved web build. Deploy `pilot-safety-order-cancellation` and set `ZOOGET_ENABLE_RAZORPAY_PILOT_SAFETY_ORDER_CANCELLATIONS=1` only on the exact approved paid project after the cancellation, stock disposition, and settlement rehearsal passes.

### Close a paid order with an unresolved picking shortage

Migration `20261210004520_paid_picking_shortage_cancellation.sql` adds a separate `stock_shortage` approval scope for orders in picking. Finance and Operations approve that scope and the physical stock procedure before activation. The migration activates no policy.

In **Stock discrepancies**, first check that the required replacement units of the same product, pack size, and eligible lot cannot be set aside. Select **Check order cancellation eligibility**. ZooGet verifies the named shortage case is still open and no eligible replacement can be allocated with current stock and checkout holds. If the order is eligible, review the original paid amount and the shortage case under **Pilot cancellations**, enter the incident reference, and confirm the physical check. An updated case or newly available replacement requires a fresh review. A lot recall or cutoff takes priority and follows its own approval.

Cancellation keeps the original shortage and lot evidence and withholds all units on the order. It closes the replacement action, clears the customer’s active stock review, and invalidates any delivery PIN. Use the existing **Check refund status** and **Retry pending refund** controls to reconcile the same provider refund. If the ledger still shows replacement stock after a physical check, escalate the stock variance and resolve it through the approved inventory process before retrying cancellation.

### Paid pilot customer notices and item refunds

The customer’s **Receipt & support** screen shows a stock review while a shortage is open, a recall hold on an active affected order, or a recall notice after delivery. Resolving a stock shortage clears its notice. A recall hold on an order out for delivery closes access to its delivery PIN. Refund amounts and support cases appear separately.

Migrations `20261210003700` and `20261210003720` add item refunds for verified delivered paid orders. Finance and operations approve a private policy revision that specifies the eligible reasons. An active revision is pinned when each new quote is issued. A recalled item qualifies only when its delivered order links to the recalled lot. The refund uses the accepted item price and its share of additional tax, with delivery fees and delivery taxes excluded. Item refunds leave inventory unchanged.

On the exact approved pilot build, set `NEXT_PUBLIC_ENABLE_PILOT_ITEM_REFUNDS=true` for Hub Operations. The Edge Function has a separate opt-in named `ZOOGET_ENABLE_RAZORPAY_PILOT_ITEM_REFUNDS=1`. Keep both off until the policy and payment environment have been approved. An authorized hub admin reviews the exact amount under **Item refunds**. A status check reads provider evidence. If submission returns an uncertain response, refresh the case and use the original request for any retry. Cases under review stay open for reconciliation. [Razorpay normal refunds](https://razorpay.com/docs/api/refunds/create-normal)

### Paid pilot scorecard

Migration `20261210003800` adds a read-only report for the active Ramanathapuram city-center hub admin. Set `NEXT_PUBLIC_ENABLE_PILOT_OPERATIONS_SCORECARD=true` on the web build for the exact approved and designated pilot Supabase project. Leave the flag off on staging. The report stays available to authorized admins when intake is paused.

In **Hub Operations → Pilot scorecard**, select up to 31 calendar days in IST. Orders are grouped by acceptance date. The delivery clock starts at the earliest matching verified payment receipt. Delivery credit requires a verified PIN handoff within 20 minutes. Cancelled accepted orders remain in the denominator. Orders still within the delivery window keep the result provisional. Current capacity is an estimate based on accepted orders and unexpired holds. A capture in progress can briefly retain an expired hold.

Open exceptions show the current queue across dates, with references for the ten oldest overdue orders. Finance totals show captured amounts and verified processed refunds by their respective activity dates. Compare provider settlement batches and payout references with bank statements for daily sign-off. Order activity and lot checks are available as evidence. Record staffed service days, item fill, picking audits, cancellation causes, and incident checks in the pilot log.

### Staging checkout pause and reopen

Apply `20261210001600_staging_checkout_controls.sql` to ZooGet staging. Sign in to [Hub Operations](https://zoo-get.vercel.app/operations) as a hub admin, open **Checkout controls**, and review the current state. Confirm **Pause new checkout** with an operational reason. The change is recorded in the hub audit.

Verify a fresh stock hold and a new payment start are declined. An unpaid hold can still be released. Razorpay Test Mode payments already bound to a hold can settle through their existing confirmation path. Confirmed orders remain accessible for picking, delivery, and support. For a product recall, use the lot-specific recall workflow.

When conditions permit, use **Reopen checkout** with a reason. The hub and its delivery area must be enabled. Refresh the storefront and verify ordering is available again.

### Paid-pilot checkout pause and reopen

In the approved pilot project, a city-center admin who has completed staff verification can open **Pilot checkout controls** in Hub Operations. Use **Pause new checkout** and record the operational reason. Verify that new reservations and first payment bindings are declined. Previously bound payments can still reconcile, and accepted orders remain available for fulfillment and support. Refresh the audit to confirm the pause.

Use **Reopen checkout** once the hub is ready. The server checks the approved delivery boundary and enforced window policy before enabling the manual switch. The current operating interval, remaining capacity, buyer invitation, and serviceable address still govern whether a new checkout can start. Verify the switch and recheck actual storefront availability before admitting buyers.

### Staging checkout windows and capacity

Apply `20261210002100_staging_checkout_windows.sql` and `20261210002200_staging_checkout_window_admin.sql`. In [Hub Operations](https://zoo-get.vercel.app/operations), a city-center admin can schedule an interval in IST with an accepted-order limit and a reason. Confirm the approved rehearsal hours and limit before enabling enforcement. Staging starts with enforcement disabled and an empty schedule.

Enable enforcement before an upcoming window after earlier unassigned holds have drained. New checkout opens at the window start and stops at its end or when the limit is reached. The manual checkout pause still controls new intake. Hub Operations shows current and upcoming windows with accepted and held counts. Use the audit history to verify scheduling, cancellation of a future window, and enforcement changes.

A stock hold reserves one place in its original window. Releasing an unpaid hold or safely reaching its expiry frees that place. A confirmed order counts once in the original window, including after delivery or cancellation. Starting a new payment requires a valid hold in an open window. An already-bound payment can still confirm through the existing capture path after the window closes.

For the capacity rehearsal, use two synthetic buyers with separate one-unit products and one slot in a disposable database. Verify that one request wins the slot, an exact retry returns the same hold, and a release gives the slot back. Test the window cutoff with a bound payment and verify that repeated capture produces one order. Keep the configured staging policy disabled until hub staff approve rehearsal values.

### Staging account deletion rehearsal

Apply `20261210002300_staging_account_deletion.sql` and deploy `staging-account-deletion` to the ZooGet staging project. Set `ZOOGET_ENABLE_STAGING_ACCOUNT_DELETION=1` there and use the staging storefront with customer email sign-in enabled. [ZooGet account deletion](https://zoo-get.vercel.app/account/delete)

Create a fresh confirmed password account with an address in the form `zooget-deletion-<16–32 lowercase hex characters>@example.com`. Set `zooget_deletion_rehearsal` to `true` in Auth application metadata and have the database operator insert its user UUID into `zooget_private.staging_account_deletion_testers`. Keep the fixture separate from staff and checkout testers. Use a new disposable account for each test.

Open **Delete account** from the customer Account panel or go directly to the page. Sign in again with the disposable account and explicitly confirm deletion. If the response is interrupted, **Check deletion status** uses the same receipt to confirm whether deletion committed, including after a reload in the same tab. Verify that password sign-in and refresh fail for the old account and that its Auth identities, sessions, and any eligible transient holds and address snapshots were removed. The successful receipt contains a request ID, a proof hash, and the time. Staging rejects accounts with operational or payment records attached to their holds and accounts that own Storage data.

Before inviting paid customers, approve the privacy notice, data retention and deletion procedure, and handling of pending orders, refunds, and disputes. Verify the native apps' in-app entry points and the external web path with the approved customer flow. [Supabase Auth user management](https://supabase.com/docs/guides/auth/managing-user-data) · [Apple account deletion](https://developer.apple.com/help/app-review/guideline-reference/5-1-1-account-deletion) · [Google Play account deletion](https://support.google.com/googleplay/android-developer/answer/13327111)

### Paid account deletion requests

Migration `20261210004540_paid_account_deletion_requests.sql` prepares the request and receipt flow for the designated pilot. Finance and Compliance approve the customer notice, response procedure and timing before the database owner activates a request policy. The migration creates no approval and does not erase data. Keep the flow closed until the review and erasure procedure, privacy notice, and recovery checks are approved and tested. [Privacy, Retention and Deletion Review](https://docs.google.com/document/d/1B1qPCXCdrxWPRXpUtzyYpZkVPWZtF7Kk22qH1mHB-eg/edit)

On the approved public ZooGet site, **Account → Request account deletion** opens `/account/delete`. The page sends an SMS code to the number on the existing customer account. The Edge Function verifies that exact SMS challenge before submitting the request. It returns only the receipt status and timestamp to the website and signs out the session created for verification. The original app session can continue to show open orders, support and refunds. A submitted request stops new reservations, quote acceptance and first payment binding. Payments already bound can still reconcile.

On the approved environment, the Web flag is `NEXT_PUBLIC_ENABLE_PILOT_ACCOUNT_DELETION_REQUESTS=true`. The Web build requires `NEXT_PUBLIC_ZOOGET_PILOT_ACCOUNT_DELETION_WEB_ORIGIN` and the existing exact `NEXT_PUBLIC_ZOOGET_PILOT_QUOTE_SUPABASE_URL`. The `pilot-account-deletion` Edge Function requires `ZOOGET_ENABLE_PILOT_ACCOUNT_DELETION_REQUESTS=1`, `ZOOGET_PILOT_ACCOUNT_DELETION_SUPABASE_URL`, and `ZOOGET_PILOT_ACCOUNT_DELETION_WEB_ORIGIN`. Use the same designated database and exact HTTPS public site origin. The existing staging test deletion flow uses its own project and flags.

A lost response can be checked with the saved receipt while signed out. If the request did not arrive, send another SMS and retry with the same receipt. Exercise both paths with synthetic Auth and payment data. Rehearse erasure, retained payment evidence, old-session denial and backup restore before offering this flow to paid users. [Customer app settings](docs/native-apps.md#open-the-paid-account-deletion-request)

#### Review paid account deletion requests

Use **Hub Operations → Privacy review** in the designated pilot. The web flag is `NEXT_PUBLIC_ENABLE_PILOT_ACCOUNT_DELETION_REVIEW=true`, and the web build must point at the exact approved `NEXT_PUBLIC_ZOOGET_PILOT_QUOTE_SUPABASE_URL`. Each reviewer must have an active city-center admin membership, a verified authenticator session, and a separate review grant recorded by the database owner. Give Finance and Operations grants to different named people. The migration adds no grants or policy approvals.

1. Open a request by its receipt ID. Check the current blocker counts in the queue. Use the existing order, payment, refund and support tools to resolve those records in their normal workflows.
2. Have Finance verify payments and refunds, check provider disputes, and reconcile settlement against the bank evidence. Record the separate dispute and settlement outcomes, the actual verification time, and a restricted evidence reference. Keep unresolved payment attempts in review. The approved disposition policy specifies how recent the Finance check must be.
3. Have the Operations reviewer check fulfillment, holds, support, staff conflicts and any recall follow-up against the current snapshot. Record a separate restricted evidence reference. Use reference identifiers and leave customer details, provider exports and evidence contents in their approved systems.
4. Select **Approve next step** only after both decisions match the current records and the approved disposition policy. Refresh if the case changes or a write response is interrupted. A new blocker, expired Finance evidence, or revoked review grant can move the receipt back to **Under review**. The customer can use the same receipt to see its current status and original request time.

**Ready for erasure** records an eligibility decision. Account access, retained records, storage and completion notices still need the approved erasure procedure and recovery rehearsal. Keep live customer intake closed until the owners approve and verify the full process. [Privacy, Retention and Deletion Review](https://docs.google.com/document/d/1B1qPCXCdrxWPRXpUtzyYpZkVPWZtF7Kk22qH1mHB-eg/edit) · [Recovery drill](docs/recovery.md#review-paid-deletion-state-after-a-restore)

### Recovery rehearsals

- Restore a synthetic PostgreSQL backup into a fresh, restricted database with the required roles, Auth functions, and extensions. Back up the application schemas with `pg_dump -Fc` and restore with `pg_restore --exit-on-error --single-transaction`. Preserve the target's initialized `public` schema and apply the archived grants. Verify effective permissions, stock, accepted orders, support history, and owner access. Commit a test write after exporting the backup snapshot and confirm it stays outside the recovered data point. Record restore and verification times. [PostgreSQL restore](https://www.postgresql.org/docs/17/app-pgrestore.html) [Supabase backup and restore](https://supabase.com/docs/guides/platform/backups)
- Rehearse recovering a private Storage object separately. Restore a synthetic object to a new private location, compare its checksum to the saved copy, and check that anonymous requests are denied. [Supabase Storage access control](https://supabase.com/docs/guides/storage/security/access-control)
- Test web rollback through a temporary preview alias. Deploy the known-good and candidate revisions without a customer data connection. Switch the preview alias to the candidate and back, check the served revision and key routes, and verify the regular staging alias still points to its existing deployment. [Vercel preview aliases](https://vercel.com/docs/cli/alias)

Use the [ZooGet recovery drill](docs/recovery.md) to repeat the isolated database, payment, deletion and private Storage checks. Before the paid pilot, confirm managed backup retention and the recovery target with the rollout owners. Measure the recovery time and the recovery point in the approved managed environment.

Use the [Ramanathapuram pilot shift rehearsal](docs/pilot-shift-rehearsal.md) for opening, staff handoff, incident response, and finance close. Link the signed records in the existing paid-pilot evidence log.

### Weak connection rehearsal

Use a dedicated staging buyer and a single-unit test SKU. In a mobile-sized browser, allow the stock hold request to commit and interrupt its response before the customer receives it. Select **Retry** and compare both requests and the returned hold and expiry. Verify that exactly one unit remains reserved and that checkout has created zero payments or orders.

Select **Release hold** and check that the unit returns to the shopper catalog. Verify the hold is released and the stock count is intact, then hide the test SKU.

### Checkout concurrency rehearsal

Use the empty PostgreSQL 17 `zooget_recovery_seed` database from the [local recovery drill](docs/recovery.md#rehearse-locally). Apply all tracked migrations and use the private Unix socket.

```sh
python3 -B scripts/recovery/rehearse-checkout-concurrency.py \
  --pg-bin /path/to/postgresql-17/bin \
  --socket-dir /path/to/private/socket \
  --port 54998
```

The runner seeds a synthetic catalog, service area and buyers in `zooget_checkout_concurrency`. It uses 1, 8 and 16 independent connections to place two-item baskets, with an even mix of hold releases and synthetic captures. Each workload reconciles stock, reservations, orders, captures and address snapshots. The run also checks that one buyer can reserve the last unit, eight simultaneous retries produce one hold and one order, and a capture after release enters refund review with the stock available. The JSON report includes per-step p95 for local database round trips and commits. Use a fresh disposable fixture for each run.

Run the paced checkout rehearsal from the repository with Node 24 and the same private seed:

```sh
node scripts/recovery/rehearse-checkout-http.mjs \
  --pg-bin /path/to/postgresql-17/bin \
  --socket-dir /path/to/private/socket \
  --port 54998
```

The runner uses a loopback HTTP listener, the staging checkout and signed-webhook handlers, an isolated PostgreSQL clone, and simulated Auth and Razorpay responses. It reports sustained and burst arrival rates, overlap, HTTP and database timings, and reconciled stock, orders, captures, and review cases. Successful runs verify webhook replays, missed-webhook recovery, and late captures after release, then remove their synthetic database. Use `--help` for the workload controls.

For the pilot gate, measure picking and rider peak throughput in the staffed shift. Use the lower validated rate to set the managed-environment test at twice peak. Record separate results for the HTTP, database, and Test Mode payment paths at a sustained arrival rate and during a burst. [QA and launch checklist](https://docs.google.com/document/d/1Lb_vFd_LCdtdCkX5jYsc8_lLwAZ_2AR0iznvHvxtGoA/edit)

### Staging operations overview

Apply `20261210001700_staging_operations_overview.sql` to ZooGet staging. In [Hub Operations](https://zoo-get.vercel.app/operations), an active Ramanathapuram city-center admin can open **Operations overview** and see whether the storefront is accepting new orders. The overview shows queue counts and the oldest entry times in IST for active fulfillment, open stock discrepancies, unresolved Razorpay Test Mode capture review, and open support cases. For fulfillment, the age starts at order creation.

Use **Refresh overview** to request a new snapshot. Open the linked staff sections to work individual cases. At launch readiness review, verify that the view matches the ledgers and test the separate checkout, webhook, worker, and delivery alerts with their on-call owners.

### Staging delivery deadlines

Apply `20261210002400_staging_delivery_deadlines.sql` and open **Delivery deadlines** under **Operations overview** in [Hub Operations](https://zoo-get.vercel.app/operations). Select the Indian Standard Time day on which orders were accepted. The report keeps Razorpay Test Mode and no-charge sandbox orders in separate cohorts. The active overdue queue spans acceptance days and shows up to ten references, oldest first.

The server snapshots a 20-minute deadline for orders with a confirmed staging payment record. It starts the clock at the confirmed capture's server receipt time or an earlier matching, durable signed Test Mode webhook receipt, when available at the time of the snapshot. This includes queue delay when the signed receipt arrived first. Delivery completion uses a successful PIN handoff record. A handoff at the exact deadline is on time. Cancelled accepted orders remain in the denominator as misses. Missing payment and handoff evidence is visible in the report.

Before the paid pilot, reconcile the dashboard against the capture and handoff ledgers and work the oldest overdue example in the staffed rehearsal. Use declared paid-pilot dates, verified paid orders, and the approved pilot scoring procedure for the 90% gate. Test Mode and sandbox counts are rehearsal evidence. [QA, Pilot and Launch Checklist](https://docs.google.com/document/d/1Lb_vFd_LCdtdCkX5jYsc8_lLwAZ_2AR0iznvHvxtGoA/edit)

### Replace a staging delivery partner after dispatch

Apply `20261210001800_staging_delivery_reassignment.sql` to ZooGet staging. Use an **Out for delivery** test order at the Ramanathapuram city-center hub. The dispatcher should verify who has the parcel and arrange its transfer before selecting **Replace delivery partner** in [Hub Operations](https://zoo-get.vercel.app/operations). Select another active partner for the hub and record the reason.

The order stays **Out for delivery** and keeps its original address, payment, and stock effect. The previous partner loses the assignment. The replacement refreshes their deliveries. Ask the customer to hide any displayed delivery PIN and select **Show delivery PIN** again. The new partner confirms the handoff with the refreshed PIN. Verify that the customer sees **Delivered** and that only one reassignment was recorded when a request is retried.

### Replace a paid pilot delivery partner after dispatch

Apply `20261210003900_production_pilot_delivery_reassignment.sql` with the other tracked migrations. The **Replace delivery partner** action is available to an active dispatcher in the approved paid pilot queue when a verified paid order is **Out for delivery** and an alternate active rider is available for the hub. Dispatchers can recover an existing paid delivery during a pause in checkout intake.

1. Verify parcel custody and complete the physical transfer. In Hub Operations, choose the replacement rider and enter a brief operational reason.
2. If the request times out, use the displayed retry. ZooGet reuses its request ID and reloads the assignment. The order keeps its delivery address, captured payment, stock effect and original delivery deadline.
3. Have both riders refresh their queues. The old rider should lose the assignment and the replacement should see it. Ask the customer to reopen **Show delivery PIN** and share the new PIN at handoff. Verify **Delivered** after the new rider confirms it. Use the recall workflow for orders on recall hold.

### Staging payment monitoring

In the ZooGet staging project's [Logs Explorer](https://supabase.com/dashboard/project/ylmsejecbgavymaqscjt/logs/explorer), filter Edge Function logs for `zooget_payment_operation` over a bounded time range. Each handled checkout or Razorpay webhook POST emits its endpoint, action, outcome, response status, and elapsed milliseconds. When a matched signed capture includes a valid provider event timestamp, the log also includes its age in seconds at handler entry. Payment requests and webhook retries each count as an observation. [Supabase log queries](https://supabase.com/docs/guides/observability/advanced-log-filtering)

Review dependency, unexpected, and integrity failures separately from normal pending payments, expected customer denials, checkout pauses, and refund review. A signed capture with no matching ZooGet binding is recorded separately from an acknowledged ZooGet capture. Correlate changes with total observed requests for that action and time window. The structured event contains only the operational fields above. Background queue lag and delivery SLA breaches require their own measurements.

### Staging Razorpay capture queue

Apply `20261210001900_staging_razorpay_webhook_inbox.sql` and deploy `razorpay-webhook` to ZooGet staging. The inbox persists the verified capture binding and a private logged Supabase Queue message in one transaction. A repeated capture uses its original receipt. The worker applies the same inventory and payment transition used by checkout status. [Supabase Queues](https://supabase.com/docs/guides/queues) [Razorpay webhook retries](https://razorpay.com/docs/webhooks/best-practices)

In the staging database, enable Supabase Cron and register the worker as the database owner. Verify a successful run in Cron before setting `ZOOGET_ENABLE_RAZORPAY_WEBHOOK_QUEUE=1` on staging. [Supabase Cron](https://supabase.com/docs/guides/cron)

```sql
select cron.schedule(
  'zooget-staging-razorpay-capture',
  '15 seconds',
  $$select zooget_private.process_staging_razorpay_webhook_queue_v1(10)$$
);
```

Apply `20261210002000_staging_capture_worker_overview.sql` and deploy the staging web app. In [Hub Operations](https://zoo-get.vercel.app/operations), open **Operations overview** as a city-center admin. **Capture worker** shows pending captures, how many are due, the oldest pending receipt, and the number of cases needing review. It also shows the registered schedule state and the most recent successful scheduled run in the available Cron history. Refresh the overview to check a new snapshot. Investigate terminal cases against the Razorpay Test Mode ledger before taking further action.

The capture worker card warns whenever captures need review. When a capture is due, it also flags a paused or missing schedule, unavailable scheduler telemetry, missing successful runs in the available history, or a successful run at least 60 seconds before the server snapshot. The 60-second staging threshold spans four scheduled worker intervals. Refresh after investigating to see whether the warning has cleared. Use a test snapshot with a future retry to verify that pending work only triggers a scheduler warning once it becomes due.

Operators can verify the dashboard counts in a privileged SQL session.

```sql
select count(*) filter (where state = 'queued') as pending,
  min(received_at) filter (where state = 'queued') as oldest_pending_receipt,
  count(*) filter (where state = 'needs_review') as needs_review
from zooget_private.staging_razorpay_webhook_inbox;
```

Rehearse a signed Test Mode capture with the browser payment status check held until the scheduled worker settles it. Verify one order, one capture, and one stock deduction. A rollback can set the flag to `0` to resume direct webhook processing. Keep the worker running until pending receipts have drained.

#### Logical recovery for the capture queue

PGMQ 1.5.1 queue data needs an explicit export alongside the application `pg_dump`. Start a repeatable-read, read-only transaction and export its snapshot with `pg_export_snapshot()`. Pass that snapshot to `pg_dump --snapshot` for the application backup, including the inbox. In a separate read-only transaction, import the same snapshot before extracting the PGMQ rows. Keep the exporting transaction open through both reads. Store both queue exports with the application backup. [PostgreSQL synchronized snapshots](https://www.postgresql.org/docs/17/app-pgdump.html) [Extension configuration tables](https://www.postgresql.org/docs/17/extend-extensions.html#EXTEND-EXTENSIONS-CONFIG-TABLES)

Use `COPY` with explicit columns for the two logged tables. `pgmq.q_zooget_staging_razorpay_capture` has `msg_id, read_ct, enqueued_at, vt, message, headers`. `pgmq.a_zooget_staging_razorpay_capture` adds `archived_at` after `enqueued_at`. Use matching PostgreSQL and PGMQ versions when transferring binary files.

On a fresh restricted target, recreate the logged queue prerequisites and grants from the start of the inbox migration. Restore the application archive, preserving the initialized `public` schema as described above. Copy both exports into the empty queue tables as the database owner. Reseed `pgmq.q_zooget_staging_razorpay_capture_msg_id_seq` using the greatest retained `msg_id` across both tables. With no retained rows, use `setval` with value `1` and `is_called` false. With retained rows, set `is_called` true so the next message receives the next ID.

Reconcile pending and archived messages against the restored inbox and payment ledger before restarting intake. Verify that the restored worker settles each pending capture once, replays preserve the ledger and stock, and the next queued message receives an unused ID.

### Catalog and delivery area

Apply the migrations in order through `20261210000400_admin_catalog_delivery.sql`. In Supabase Authentication, create a dedicated staff user. An authorized project operator grants that confirmed user's UUID the `admin` role for `ramanathapuram-city-center` in `zooget_private.hub_staff_memberships`. That role can manage the catalog and delivery area. Assign picker, dispatcher, or rider access separately when the same staff member needs it.

```sql
insert into zooget_private.hub_staff_memberships (hub_slug, user_id, role, active)
values ('ramanathapuram-city-center', '<confirmed staff user UUID>', 'admin', true)
on conflict (hub_slug, user_id, role) do update set active = excluded.active;
```

On the ZooGet staging web deployment, set `NEXT_PUBLIC_SUPABASE_URL`, `NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY`, and `NEXT_PUBLIC_ENABLE_STAGING_STAFF_EMAIL=true`, then redeploy. Open [Hub Operations](https://zoo-get.vercel.app/operations) and sign in with the staging staff account.

1. Open **Catalog**, add a product with its English and Tamil names, unit, price in rupees, and on-hand stock, then mark it visible.
2. Open **Delivery area**. Draw the approved city-center boundary by selecting its corners, or enter the coordinates directly. Save it as a draft, review the outline, and enable delivery when the boundary is approved.
3. Check an inside and an outside location in the portal. Reopen the ZooGet staging app and use **Home → Set location** on customer iOS build 21 or later, or **Check my location** on earlier versions. The app reads the same catalog and delivery area from Supabase.

Checkout has its own hub setting. An existing active area installed outside the portal stays in use until a database operator reviews and migrates it. The portal preserves stock held by active baskets when saving inventory changes.

#### Import launch catalog drafts

Apply `20261210004100_admin_catalog_draft_import.sql`. In Hub Operations, open **Catalog** and choose **Import CSV drafts**. Download the template and prepare up to 500 products in one UTF-8 CSV with these columns.

```text
slug,name_en,name_ta,pack_size,category,price_rupees,image_url
```

Use a unique, stable product code, verified English and Tamil names, a pack size, and a positive price in rupees with up to two decimal places. Choose `pantry`, `produce`, or `household`. Leave the photo URL empty or use a direct public HTTPS image URL. Preview the batch before importing.

New products enter the Ramanathapuram hub catalog hidden with zero stock. The import keeps exact matches to existing drafts and rejects the whole batch if any other product code is already in use. If the response is interrupted, retry the same file to recover the result safely. Use the existing catalog and stock controls to prepare approved products for listing after review.

#### Add bilingual search aliases

In **Catalog**, open **Search aliases** on a product. Enter one alternate name per line, with up to eight names of 80 characters each in English and Tamil. The shopper searches both lists regardless of the selected language. Existing stock, price, photo and listing rules also apply to alias search. Aliases belong to the selected hub and can be prepared while a product is hidden.

Apply `20261210004200_catalog_search_aliases.sql` before deploying the new Hub Operations editor. The updated customer clients prefer `storefront_catalog_v3` and continue to accept the two previous catalog versions when a newer endpoint is unavailable.

#### Verify printed prices and pack details

Open **Catalog → Pack details** for a listing. Check the exact physical pack and save its printed MRP, approved English and Tamil label details, and an internal evidence reference. The same label and printed price must cover all sellable stock for the listing. Record separate listings when the pack or printed price differs across sellable stock. The shopper catalog exposes the verified customer-facing fields. Staff can access the evidence reference in Hub Operations.

The listed unit price and the paid quote's merchandise price including additional item tax must fit within a recorded printed MRP. Included item tax is already part of the listed price. Delivery fees and their taxes are separate. A price approval or disclosure that conflicts with a live basket or an approved offer needs reconciliation before it can be saved. Existing accepted quotes and payment bindings keep their recorded amounts. [Department of Consumer Affairs packaged commodity guidance](https://consumeraffairs.nic.in/sites/default/files/file-uploads/latestnews/LM_FAQs.pdf#page=7)

Apply migrations `20261210004300` and `20261210004310` together before publishing the editor. Customer builds prefer `storefront_catalog_v4` and can still read previous catalog versions. Lot expiry remains part of inventory receiving.

## Deploy the web app on Vercel

Import the GitHub repository, select **Next.js**, and set the **Root Directory** to `apps/web`. Keep **Include files outside the root directory in the Build Step** enabled for the shared workspace package. Use Node.js 24.x and the detected pnpm lockfile. Set both `NEXT_PUBLIC_SUPABASE_*` values for the preview environment when staging is ready, then redeploy to bake them into the browser build. Vercel hosts the web storefront. The native clients retain their existing app identities.
