package app.zooget.customer

import android.Manifest
import android.app.Application
import android.content.Context
import android.content.SharedPreferences
import android.content.pm.PackageManager
import android.location.Location
import android.location.LocationManager
import android.os.Build
import android.os.CancellationSignal
import androidx.annotation.RequiresPermission
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.core.content.ContextCompat
import androidx.core.location.LocationManagerCompat
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import java.time.Instant
import java.util.UUID
import kotlin.coroutines.resume
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONObject

internal data class PilotQuoteReview(
    val quote: PilotCheckoutQuote? = null,
    val loading: Boolean = false,
    val message: Int? = null,
)

class StorefrontViewModel(application: Application) : AndroidViewModel(application) {
    private val storefront = Storefront.fromConfig(
        BuildConfig.SUPABASE_URL,
        BuildConfig.SUPABASE_PUBLISHABLE_KEY,
        allowPreview = BuildConfig.DEBUG,
    )
    private val prefs = application.getSharedPreferences("zooget", Context.MODE_PRIVATE)
    private val connectedBasketKey = (storefront as? Storefront.Connected)?.let { "basket.${it.base.host}" }
    private val basketWrites = Mutex()
    internal val account = (storefront as? Storefront.Connected)?.let { backend ->
        PhoneAccount(
            backend.phoneAuth(),
            KeystorePhoneSessionStore(application, backend.base),
            viewModelScope,
            stagingAccountDeletionEnabled = BuildConfig.ENABLE_STAGING_ACCOUNT_DELETION && isZooGetStagingOrigin(backend.base),
            onStagingDeletionSessionRevoked = ::forgetRevokedStagingBasket,
            pilotDeletionPage = pilotAccountDeletionPage(
                backend.base, BuildConfig.PILOT_QUOTE_SUPABASE_URL, BuildConfig.PILOT_ACCOUNT_DELETION_WEB_ORIGIN,
                BuildConfig.ENABLE_PILOT_ACCOUNT_DELETION_REQUESTS,
            ),
        )
    }
    private val checkoutClient = (storefront as? Storefront.Connected)?.checkout()
    private val checkout = checkoutClient?.let { client ->
        BasketCheckout(
            client = client,
            scope = viewModelScope,
            ownerId = { signedInOwner },
            activeCredential = { account?.activeCredential() },
            onOutsideZone = ::markOutsideZone,
        )
    }
    private var connectedOwner by mutableStateOf<String?>(null)
    private val signedInOwner: String?
        get() = account?.state?.takeIf { it.signedIn }?.ownerId
    private val basketKey: String?
        get() = if (isPreview) "basket.preview" else connectedOwner?.let(::basketKeyForOwner)
    private val hasCurrentShop: Boolean
        get() = isPreview || connectedOwner?.let { it == signedInOwner } == true
    private val razorpayClient: RazorpayPaymentClient? = (storefront as? Storefront.Connected)?.let {
        it.razorpayTestPayment() ?: it.pilotRazorpayPayment()
    }
    private val razorpayCheckout = razorpayClient?.let { client ->
        RazorpayCheckout(
            client = client,
            coroutineScope = viewModelScope,
            ownerId = { signedInOwner },
            activeCredential = { account?.activeCredential() },
            saveAttempts = ::saveRazorpayAttempts,
            settleBasket = ::settleRazorpayOrder,
            closeHold = { checkout?.complete(it) },
        )
    }

    private var catalogJob: Job? = null
    private var locationJob: Job? = null

    var language by mutableStateOf(
        Language.entries.firstOrNull { it.tag == prefs.getString("language", null) } ?: Language.English,
    )
        private set
    private var storedBasket by mutableStateOf(Basket())
    private var products by mutableStateOf<List<Product>>(emptyList())
    private var catalogStatus by mutableStateOf<Int?>(R.string.catalog_loading)
    val basket: Basket get() = if (hasCurrentShop) storedBasket else Basket()
    val catalog: List<Product> get() = if (hasCurrentShop) products else emptyList()
    val catalogMessage: Int? get() = if (hasCurrentShop) catalogStatus else R.string.catalog_loading
    var locationMessage by mutableStateOf<Int?>(null)
        private set
    private var verifiedLocation by mutableStateOf<VerifiedLocation?>(null)
    internal var deliveryAddress by mutableStateOf<DeliveryAddressDetails?>(null)
        private set
    private var sandboxAttempt by mutableStateOf<CheckoutOrderAttempt?>(null)
    internal var sandboxSubmitting by mutableStateOf(false)
        private set
    internal var sandboxOrderId by mutableStateOf<UUID?>(null)
        private set
    internal var sandboxOrderMessage by mutableStateOf<Int?>(null)
        private set
    private data class PilotQuoteRecord(val owner: String, val hold: CheckoutReservation, val review: PilotQuoteReview)
    private var pilotQuoteRecord by mutableStateOf<PilotQuoteRecord?>(null)

    val isPreview: Boolean get() = storefront == Storefront.Preview
    internal val ordersOwner: String? get() = signedInOwner
    internal val canTrySampleTracking: Boolean
        get() = signedInOwner != null && account?.stagingEmailSignInEnabled == true
    internal val orderAftercareEnabled: Boolean
        get() = signedInOwner != null && checkoutClient?.orderAftercareEnabled == true
    internal val pilotOrderAftercareEnabled: Boolean get() = checkoutClient?.pilotAftercareEnabled == true
    internal val access: StorefrontAccess get() = storefront.accessFor(account?.state)
    internal val deliveryAddressEnabled: Boolean get() = checkoutClient?.deliveryAddressEnabled == true
    internal val pilotQuoteEnabled: Boolean get() = checkoutClient?.pilotQuoteEnabled == true
    internal val pilotQuoteReview: PilotQuoteReview
        get() = pilotQuoteRecord?.takeIf(::isCurrentPilotHold)?.review ?: PilotQuoteReview()
    internal val canReviewPilotQuote: Boolean
        get() = pilotQuoteEnabled && paymentAccountReady && payableHold?.expiresAt?.isAfter(Instant.now()) == true &&
            !pilotQuoteReview.loading
    internal val sandboxCheckoutEnabled: Boolean get() = checkoutClient?.stagingTestCheckoutEnabled == true
    internal val sandboxRecoveryPending: Boolean get() = hasCurrentShop && sandboxAttempt != null
    internal val razorpayTestCheckoutEnabled: Boolean get() = razorpayClient?.mode == RazorpayPaymentMode.Test
    internal val pilotRazorpayCheckoutEnabled: Boolean get() = razorpayClient?.mode == RazorpayPaymentMode.Pilot
    internal val razorpayRecoveryPending: Boolean get() = hasCurrentShop && razorpayCheckout?.pending == true
    internal val razorpayPendingOrder: CheckoutOrderAttempt?
        get() = razorpayCheckout?.pendingOrder?.takeIf { hasCurrentShop }
    internal val pilotPendingPayable: Long?
        get() = razorpayCheckout?.pendingAmountPaise?.takeIf { hasCurrentShop && pilotRazorpayCheckoutEnabled }
    internal val pilotPaymentExpiry: Instant?
        get() = if (hasCurrentShop) listOfNotNull(payableHold?.expiresAt, razorpayCheckout?.pilotExpiry).minOrNull() else null
    internal val previousPilotPayments: List<PreviousPilotPayment>
        get() = if (hasCurrentShop) razorpayCheckout?.previousPayments.orEmpty() else emptyList()
    internal val canCheckPreviousPilotPayment: Boolean
        get() = paymentAccountReady && checkoutState != CheckoutState.Reserving &&
            (checkoutState as? CheckoutState.Held)?.releasing != true && razorpayCheckout?.canCheckPrevious == true
    internal val razorpayState: RazorpayCheckoutState get() = razorpayCheckout?.state ?: RazorpayCheckoutState.Idle
    internal val razorpayPresentation: RazorpayPaymentPresentation?
        get() = razorpayCheckout?.presentation?.takeIf { hasCurrentShop }
    internal val locationVerified: Boolean get() = currentVerifiedLocation != null
    val needsLocationPermission: Boolean get() =
        storefront is Storefront.Connected && !hasCheckoutLocationPermission()
    val catalogReady: Boolean get() = catalogMessage == null
    internal val checkoutState: CheckoutState get() = checkout?.state ?: CheckoutState.Idle()
    private val paymentLocked: Boolean get() = sandboxSubmitting || sandboxRecoveryPending || razorpayCheckout?.locked == true
    val basketLocked: Boolean get() = checkout?.locked == true || paymentLocked
    val canReserve: Boolean get() = hasCurrentShop && !paymentLocked &&
        checkout?.canReserve(currentVerifiedLocation, checkoutBasket, deliveryAddress) == true
    internal val canReleaseCheckout: Boolean get() = hasCurrentShop && !paymentLocked &&
        (checkoutState as? CheckoutState.Held)?.releasing == false
    private val payableHold: CheckoutReservation?
        get() = (checkoutState as? CheckoutState.Held)?.takeUnless { it.releasing }?.reservation
    private val paymentAccountReady: Boolean get() = hasCurrentShop && signedInOwner != null && account?.state?.busy == false
    internal val canPlaceSandboxOrder: Boolean get() =
        sandboxCheckoutEnabled && paymentAccountReady && !sandboxSubmitting && razorpayCheckout?.locked != true &&
            (sandboxRecoveryPending || (!razorpayTestCheckoutEnabled && payableHold?.expiresAt?.isAfter(Instant.now()) == true))
    internal val canStartRazorpayCheckout: Boolean get() = paymentAccountReady && !sandboxSubmitting &&
        !sandboxRecoveryPending && razorpayCheckout?.canStart(payableHold, pilotQuoteReview.quote) == true
    internal val canCheckRazorpayStatus: Boolean get() = paymentAccountReady && razorpayCheckout?.canCheck() == true

    private val currentVerifiedLocation: VerifiedLocation?
        get() = verifiedLocation?.takeIf { hasCurrentShop && hasCheckoutLocationPermission() }
    private val checkoutBasket: Basket get() = if (catalogReady) basket else Basket()

    init {
        if (isPreview) {
            storedBasket = readBasket()
            showCatalog(sampleCatalog)
        } else if (account != null) {
            viewModelScope.launch {
                snapshotFlow { signedInOwner }.collect { owner ->
                    catalogJob?.cancel()
                    locationJob?.cancel()
                    products = emptyList()
                    catalogStatus = R.string.catalog_loading
                    verifiedLocation = null
                    deliveryAddress = null
                    locationMessage = null
                    connectedOwner = owner
                    storedBasket = readBasket()
                    sandboxAttempt = basketKey?.takeIf { sandboxCheckoutEnabled }?.let { key ->
                        prefs.getString(sandboxKey(key), null)?.let(CheckoutOrderAttempt::decode)
                    }
                    razorpayCheckout?.restore(owner, basketKey?.let(::readRazorpayAttempts).orEmpty())
                    sandboxOrderId = null
                    sandboxOrderMessage = null
                    pilotQuoteRecord = null
                    if (owner != null) loadCatalog()
                }
            }
        }
    }

    fun changeLanguage() {
        language = language.alternate
        prefs.edit().putString("language", language.tag).apply()
    }

    fun changeQuantity(productId: String, delta: Int) {
        if (basketLocked || !catalogReady || catalog.none { it.id == productId }) return
        sandboxOrderId = null
        sandboxOrderMessage = null
        razorpayCheckout?.resetResult()
        persistBasket(basket.change(productId, delta))
    }

    fun onForeground() {
        account?.restore()
        expirePaymentHold()
        if (!hasCheckoutLocationPermission() && verifiedLocation != null) {
            verifiedLocation = null
            deliveryAddress = null
            locationMessage = locationPermissionMessage()
        }
    }

    internal fun expirePaymentHold() {
        checkout?.expireIfNeeded()
        razorpayCheckout?.expirePilotHold()
    }

    internal fun confirmDeliveryAddress(address: DeliveryAddressDetails) {
        if (deliveryAddressEnabled && !basketLocked && locationVerified) deliveryAddress = address
    }

    fun reserveCheckout() {
        if (!canReserve) return
        sandboxOrderId = null
        sandboxOrderMessage = null
        razorpayCheckout?.resetResult()
        checkout?.reserve(currentVerifiedLocation, checkoutBasket, deliveryAddress)
    }

    fun releaseCheckout() {
        if (!canReleaseCheckout) return
        pilotQuoteRecord = null
        checkout?.release()
    }

    internal fun reviewPilotQuote() = requestPilotQuote()

    internal fun acceptPilotQuote(shownQuote: PilotCheckoutQuote) {
        if (shownQuote.acceptedAt == null && pilotQuoteReview.quote == shownQuote) requestPilotQuote(shownQuote)
    }

    private fun isCurrentPilotHold(record: PilotQuoteRecord): Boolean =
        hasCurrentShop && signedInOwner == record.owner && payableHold == record.hold &&
            record.hold.expiresAt.isAfter(Instant.now())

    private fun requestPilotQuote(accepting: PilotCheckoutQuote? = null) {
        if (!canReviewPilotQuote) return
        val client = checkoutClient ?: return
        val owner = signedInOwner ?: return
        val hold = payableHold ?: return
        val pending = PilotQuoteRecord(owner, hold, PilotQuoteReview(quote = accepting, loading = true))
        pilotQuoteRecord = pending
        viewModelScope.launch {
            try {
                val credential = account?.activeCredential()?.takeIf { it.ownerId == owner }
                if (pilotQuoteRecord !== pending || !isCurrentPilotHold(pending)) return@launch
                if (credential == null) {
                    updatePilotReview(pending, PilotQuoteReview(accepting, message = R.string.hold_sign_in))
                    return@launch
                }
                val quote = if (accepting == null) client.pilotCheckoutQuote(hold, credential.accessToken) else
                    client.acceptPilotCheckoutQuote(hold, accepting, credential.accessToken)
                updatePilotReview(pending, PilotQuoteReview(quote))
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (rejected: CheckoutRejected) {
                updatePilotReview(pending, PilotQuoteReview(accepting, message = rejected.failure.messageId))
            } catch (_: Exception) {
                // Consent can commit before its response arrives. Retry the same offered quote.
                updatePilotReview(pending, PilotQuoteReview(accepting, message = R.string.pilot_quote_failed))
            }
        }
    }

    private fun updatePilotReview(pending: PilotQuoteRecord, review: PilotQuoteReview) {
        if (pilotQuoteRecord === pending && isCurrentPilotHold(pending)) {
            pilotQuoteRecord = pending.copy(review = review)
        }
    }

    internal fun startRazorpayCheckout() {
        if (canStartRazorpayCheckout) razorpayCheckout?.start(payableHold, pilotQuoteReview.quote)
    }

    internal fun checkRazorpayStatus() {
        if (canCheckRazorpayStatus) razorpayCheckout?.checkStatus()
    }

    internal fun checkPreviousPilotPayment(id: UUID) {
        if (canCheckPreviousPilotPayment) razorpayCheckout?.checkPreviousStatus(id)
    }

    internal fun claimRazorpayPresentation(id: UUID): Boolean =
        hasCurrentShop && razorpayCheckout?.claimPresentation(id) == true

    internal fun completeRazorpayPresentation(receipt: RazorpayPaymentReceipt?) {
        razorpayCheckout?.completePresentation(receipt)
    }

    internal fun abandonExpiredRazorpay() {
        if (paymentAccountReady) razorpayCheckout?.abandonExpired()
    }

    private fun readRazorpayAttempts(key: String): List<RazorpayOrderAttempt> {
        val saved = prefs.getString(nativeRazorpayAttemptKey(key), null) ?: return emptyList()
        return if (pilotRazorpayCheckoutEnabled) decodePilotRazorpayJournal(saved)
        else listOfNotNull(RazorpayOrderAttempt.decode(saved))
    }

    private fun SharedPreferences.Editor.writeRazorpayAttempts(
        key: String, attempts: List<RazorpayOrderAttempt>,
    ): SharedPreferences.Editor {
        val journalKey = nativeRazorpayAttemptKey(key)
        return when {
            attempts.isEmpty() -> remove(journalKey)
            pilotRazorpayCheckoutEnabled -> putString(journalKey, encodePilotRazorpayJournal(attempts))
            else -> putString(journalKey, attempts.single().encode())
        }
    }

    private suspend fun saveRazorpayAttempts(owner: String, attempts: List<RazorpayOrderAttempt>): Boolean {
        val key = basketKey?.takeIf { owner == signedInOwner && hasCurrentShop } ?: return false
        return withContext(Dispatchers.IO) { prefs.edit().writeRazorpayAttempts(key, attempts).commit() }
    }

    private suspend fun settleRazorpayOrder(
        owner: String, attempt: RazorpayOrderAttempt, remainingAttempts: List<RazorpayOrderAttempt>,
    ): Boolean {
        if (!pilotRazorpayCheckoutEnabled) return settleOrderBasket(owner, attempt.order, ::razorpayAttemptKey)
        return basketWrites.withLock {
            val key = basketKey?.takeIf { owner == signedInOwner && hasCurrentShop } ?: return@withLock false
            val sameHold = payableHold?.id == attempt.order.reservationId &&
                pilotQuoteReview.quote?.id == attempt.pilotTerms?.quoteId
            val remaining = attempt.order.remainingBasket(basket).takeIf { sameHold }
            val saved = withContext(Dispatchers.IO) {
                val editor = prefs.edit().writeRazorpayAttempts(key, remainingAttempts)
                if (remaining != null) editor.putString(key, JSONObject(remaining.quantities).toString())
                editor.commit()
            }
            if (!saved || owner != signedInOwner) return@withLock false
            if (remaining != null) storedBasket = remaining
            checkout?.complete(attempt.order.reservationId)
            loadCatalog()
            true
        }
    }

    private fun nativeRazorpayAttemptKey(key: String): String =
        if (pilotRazorpayCheckoutEnabled) pilotRazorpayAttemptKey(key) else razorpayAttemptKey(key)

    internal fun placeSandboxOrder() {
        if (!canPlaceSandboxOrder) return
        val client = checkoutClient ?: return
        val owner = signedInOwner ?: return
        val key = basketKey ?: return
        val recovered = sandboxAttempt
        val attempt = recovered ?: (checkoutState as? CheckoutState.Held)?.reservation?.let(::CheckoutOrderAttempt) ?: return

        sandboxSubmitting = true
        sandboxOrderMessage = null
        viewModelScope.launch {
            try {
                val credential = account?.activeCredential()?.takeIf { it.ownerId == owner && signedInOwner == owner }
                if (credential == null) {
                    if (signedInOwner == owner) sandboxOrderMessage = R.string.hold_sign_in
                    return@launch
                }

                if (recovered == null) {
                    val saved = withContext(Dispatchers.IO) {
                        prefs.edit().putString(sandboxKey(key), attempt.encode()).commit()
                    }
                    if (owner != signedInOwner) return@launch
                    if (!saved) {
                        sandboxOrderMessage = R.string.sandbox_order_save_failure
                        return@launch
                    }
                    sandboxAttempt = attempt
                }
                val order = client.placeStagingTestOrder(attempt.reservationId, attempt.subtotalPaise, credential.accessToken)
                if (owner != signedInOwner) return@launch
                finishSandboxOrder(owner, attempt, order.orderId)
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (rejected: SandboxOrderRejected) {
                if (owner == signedInOwner) rejectSandboxOrder(key, owner, recovered != null, rejected.failure)
            } catch (_: Exception) {
                // A lost response may follow a committed order. The same saved reservation is the retry key.
                if (owner == signedInOwner && sandboxAttempt == null) sandboxOrderMessage = R.string.sandbox_order_failed
            } finally {
                sandboxSubmitting = false
            }
        }
    }

    private suspend fun finishSandboxOrder(owner: String, attempt: CheckoutOrderAttempt, orderId: UUID) {
        val saved = settleOrderBasket(owner, attempt, ::sandboxKey)
        if (owner != signedInOwner) return
        if (saved) {
            sandboxAttempt = null
            sandboxOrderId = orderId
        } else {
            sandboxOrderMessage = R.string.sandbox_order_save_failure
        }
    }

    private suspend fun settleOrderBasket(owner: String, attempt: CheckoutOrderAttempt, journalKey: (String) -> String): Boolean =
        basketWrites.withLock {
            val key = basketKey?.takeIf { owner == signedInOwner && hasCurrentShop } ?: return@withLock false
            val remaining = attempt.remainingBasket(basket)
            val saved = withContext(Dispatchers.IO) {
                prefs.edit().putString(key, JSONObject(remaining.quantities).toString()).remove(journalKey(key)).commit()
            }
            if (!saved || owner != signedInOwner) return@withLock false
            storedBasket = remaining
            checkout?.complete(attempt.reservationId)
            loadCatalog()
            true
        }

    private fun basketKeyForOwner(owner: String): String? = connectedBasketKey?.let { "$it.$owner" }

    private suspend fun forgetRevokedStagingBasket(owner: String) = basketWrites.withLock {
        val key = basketKeyForOwner(owner) ?: return@withLock
        withContext(Dispatchers.IO) {
            check(prefs.edit().remove(key).commit()) { "Saved basket could not be cleared" }
        }
    }

    private suspend fun rejectSandboxOrder(key: String, owner: String, recovered: Boolean, failure: SandboxOrderFailure) {
        // Tester authorization is checked before the server can return an earlier confirmed order.
        if (recovered && failure == SandboxOrderFailure.Forbidden) {
            sandboxOrderMessage = R.string.sandbox_order_recovery_unavailable
            return
        }
        val cleared = withContext(Dispatchers.IO) { prefs.edit().remove(sandboxKey(key)).commit() }
        if (owner != signedInOwner) return
        if (!cleared) {
            sandboxOrderMessage = R.string.sandbox_order_save_failure
            return
        }
        sandboxAttempt = null
        checkout?.expireIfNeeded()
        if (failure == SandboxOrderFailure.OutsideZone) markOutsideZone()
        sandboxOrderMessage = when (failure) {
            SandboxOrderFailure.Closed -> R.string.hold_closed
            SandboxOrderFailure.OutsideZone -> R.string.hold_outside_zone
            SandboxOrderFailure.Expired -> R.string.hold_expired
            SandboxOrderFailure.StockUnavailable -> R.string.hold_stock_unavailable
            SandboxOrderFailure.Forbidden -> R.string.sandbox_order_unavailable
            SandboxOrderFailure.PaymentConflict -> R.string.sandbox_order_conflict
            SandboxOrderFailure.InvalidRequest, SandboxOrderFailure.BelowMinimum -> R.string.sandbox_order_failed
        }
    }

    private fun sandboxKey(basketKey: String): String = "$basketKey.sandbox-order"

    internal suspend fun loadOrders(): List<CustomerOrder> =
        withOrderCredential { client, token -> client.orders(token) }

    internal suspend fun updatePilotCancellation(order: CustomerOrder, submit: Boolean) =
        withOrderCredential { client, token -> client.updatePilotCancellation(order, submit, token) }

    internal suspend fun loadDeliveryPin(order: CustomerOrder): String? {
        require(order.status == CustomerOrderStatus.OutForDelivery)
        return withOrderCredential { client, token -> client.deliveryPin(order.id, token) }
    }

    internal suspend fun loadOrderReceipt(orderId: UUID): OrderReceipt? =
        withOrderCredential { client, token -> client.orderReceipt(orderId, token) }

    internal suspend fun openOrderSupport(request: OrderSupportRequest): OrderSupportTicket =
        withOrderCredential { client, token -> client.openOrderSupport(request, token) }

    private suspend fun <Result> withOrderCredential(
        request: suspend (CheckoutClient, String) -> Result,
    ): Result {
        val client = checkNotNull(checkoutClient)
        val credential = checkNotNull(account?.currentCredential())
        val result = request(client, credential.accessToken)
        check(signedInOwner == credential.ownerId)
        return result
    }

    fun loadCatalog() {
        val config = storefront as? Storefront.Connected ?: return
        val credential = account?.currentCredential() ?: return
        if (connectedOwner != credential.ownerId || catalogJob?.isActive == true) return
        catalogStatus = R.string.catalog_loading
        catalogJob = viewModelScope.launch {
            try {
                val result = config.catalog(credential.accessToken)
                if (credential.ownerId == signedInOwner) showCatalog(result)
            } catch (exception: CancellationException) {
                throw exception
            } catch (_: Exception) {
                if (credential.ownerId == signedInOwner) catalogStatus = R.string.catalog_error
            }
        }
    }

    fun checkLocation() {
        if (basketLocked || locationMessage == R.string.location_checking) return
        val config = storefront as? Storefront.Connected
        if (config == null) {
            locationMessage = if (isPreview) R.string.location_preview else R.string.connection_unavailable
            return
        }
        val credential = account?.currentCredential() ?: return
        if (connectedOwner != credential.ownerId) return

        val context = getApplication<Application>()
        verifiedLocation = null
        deliveryAddress = null
        if (!hasCheckoutLocationPermission()) {
            locationMessage = locationPermissionMessage()
            return
        }

        locationMessage = R.string.location_checking
        locationJob = viewModelScope.launch {
            try {
                val location = currentLocation(context) ?: error("Location unavailable")
                val serviceable = config.serviceable(location.latitude, location.longitude, credential.accessToken)
                if (credential.ownerId != signedInOwner) return@launch
                locationMessage = if (serviceable) {
                    verifiedLocation = VerifiedLocation(location.latitude, location.longitude)
                    R.string.location_inside
                } else {
                    R.string.location_outside
                }
            } catch (exception: CancellationException) {
                throw exception
            } catch (_: SecurityException) {
                if (credential.ownerId == signedInOwner) locationMessage = locationPermissionMessage()
            } catch (_: Exception) {
                if (credential.ownerId == signedInOwner) locationMessage = R.string.location_error
            }
        }
    }

    private fun markOutsideZone() {
        verifiedLocation = null
        deliveryAddress = null
        locationMessage = R.string.location_outside
    }

    private fun hasCheckoutLocationPermission(): Boolean = if (deliveryAddressEnabled) {
        ContextCompat.checkSelfPermission(getApplication<Application>(), Manifest.permission.ACCESS_FINE_LOCATION) ==
            PackageManager.PERMISSION_GRANTED
    } else {
        hasLocationPermission(getApplication())
    }

    private fun locationPermissionMessage(): Int =
        if (deliveryAddressEnabled) R.string.delivery_location_precise_permission else R.string.location_permission

    private fun showCatalog(products: List<Product>) {
        this.products = products
        if (!basketLocked) {
            val validIds = products.mapTo(mutableSetOf()) { it.id }
            persistBasket(Basket(basket.quantities.filterKeys { it in validIds }))
        }
        catalogStatus = null
    }

    private fun persistBasket(updated: Basket) {
        val key = basketKey ?: return
        if (updated == basket) return
        storedBasket = updated
        prefs.edit().putString(key, JSONObject(updated.quantities).toString()).apply()
    }

    private fun readBasket(): Basket {
        val key = basketKey ?: return Basket()
        return runCatching {
            val stored = JSONObject(prefs.getString(key, "{}") ?: "{}")
            Basket(
                stored.keys().asSequence().mapNotNull { id ->
                    val quantity = stored.opt(id) as? Int ?: return@mapNotNull null
                    if (quantity in 1..99) id to quantity else null
                }.toMap(),
            )
        }.getOrDefault(Basket())
    }
}

private fun hasLocationPermission(context: Context): Boolean =
    ContextCompat.checkSelfPermission(context, Manifest.permission.ACCESS_COARSE_LOCATION) ==
        PackageManager.PERMISSION_GRANTED

@RequiresPermission(anyOf = [Manifest.permission.ACCESS_COARSE_LOCATION, Manifest.permission.ACCESS_FINE_LOCATION])
private suspend fun currentLocation(context: Context): Location? {
    val manager = context.getSystemService(LocationManager::class.java) ?: return null
    val providers = buildList {
        if (Build.VERSION.SDK_INT >= 31) add(LocationManager.FUSED_PROVIDER)
        add(LocationManager.NETWORK_PROVIDER)
        if (ContextCompat.checkSelfPermission(context, Manifest.permission.ACCESS_FINE_LOCATION) ==
            PackageManager.PERMISSION_GRANTED
        ) add(LocationManager.GPS_PROVIDER)
    }
    return withTimeoutOrNull(12_000) {
        providers.filter(manager::isProviderEnabled).firstNotNullOfOrNull { provider ->
            suspendCancellableCoroutine { continuation ->
                val signal = CancellationSignal()
                continuation.invokeOnCancellation { signal.cancel() }
                LocationManagerCompat.getCurrentLocation(manager, provider, signal, ContextCompat.getMainExecutor(context)) {
                    continuation.resume(it)
                }
            }
        }
    }
}
