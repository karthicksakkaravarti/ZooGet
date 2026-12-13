package app.zooget.customer

import android.Manifest
import android.app.Application
import android.content.Context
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
import java.util.UUID
import kotlin.coroutines.resume
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONObject

class StorefrontViewModel(application: Application) : AndroidViewModel(application) {
    private val storefront = Storefront.fromConfig(
        BuildConfig.SUPABASE_URL,
        BuildConfig.SUPABASE_PUBLISHABLE_KEY,
    )
    internal val account = (storefront as? Storefront.Connected)?.let { backend ->
        PhoneAccount(backend.phoneAuth(), KeystorePhoneSessionStore(application, backend.base), viewModelScope)
    }
    private val checkoutClient = (storefront as? Storefront.Connected)?.checkout()
    private val checkout = checkoutClient?.let { client ->
        BasketCheckout(
            client = client,
            scope = viewModelScope,
            ownerId = { signedInOwner },
            activeCredential = { account?.activeCredential() },
            onOutsideZone = {
                verifiedLocation = null
                locationMessage = R.string.location_outside
            },
        )
    }
    private val prefs = application.getSharedPreferences("zooget", Context.MODE_PRIVATE)
    private val connectedBasketKey = (storefront as? Storefront.Connected)?.let { "basket.${it.base.host}" }
    private var connectedOwner by mutableStateOf<String?>(null)
    private val signedInOwner: String?
        get() = account?.state?.takeIf { it.signedIn }?.ownerId
    private val basketKey: String?
        get() = if (isPreview) "basket.preview" else connectedOwner?.let { "$connectedBasketKey.$it" }
    private val hasCurrentShop: Boolean
        get() = isPreview || connectedOwner?.let { it == signedInOwner } == true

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

    val isPreview: Boolean get() = storefront == Storefront.Preview
    internal val ordersOwner: String? get() = signedInOwner
    internal val canTrySampleTracking: Boolean
        get() = signedInOwner != null && account?.stagingEmailSignInEnabled == true
    internal val orderAftercareEnabled: Boolean
        get() = signedInOwner != null && checkoutClient?.stagingAftercareEnabled == true
    internal val access: StorefrontAccess get() = storefront.accessFor(account?.state)
    val needsLocationPermission: Boolean get() =
        storefront is Storefront.Connected && !hasLocationPermission(getApplication())
    val catalogReady: Boolean get() = catalogMessage == null
    internal val checkoutState: CheckoutState get() = checkout?.state ?: CheckoutState.Idle()
    val basketLocked: Boolean get() = checkout?.locked == true
    val canReserve: Boolean get() = checkout?.canReserve(currentVerifiedLocation, checkoutBasket) == true

    private val currentVerifiedLocation: VerifiedLocation?
        get() = verifiedLocation?.takeIf { hasCurrentShop && hasLocationPermission(getApplication()) }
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
                    locationMessage = null
                    connectedOwner = owner
                    storedBasket = readBasket()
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
        persistBasket(basket.change(productId, delta))
    }

    fun onForeground() {
        account?.restore()
        checkout?.expireIfNeeded()
        if (!hasLocationPermission(getApplication()) && verifiedLocation != null) {
            verifiedLocation = null
            locationMessage = R.string.location_permission
        }
    }

    fun reserveCheckout() {
        checkout?.reserve(currentVerifiedLocation, checkoutBasket)
    }

    fun releaseCheckout() {
        checkout?.release()
    }

    internal suspend fun loadOrders(): List<CustomerOrder> =
        withOrderCredential { client, token -> client.orders(token) }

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
        if (!hasLocationPermission(context)) {
            locationMessage = R.string.location_permission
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
                if (credential.ownerId == signedInOwner) locationMessage = R.string.location_permission
            } catch (_: Exception) {
                if (credential.ownerId == signedInOwner) locationMessage = R.string.location_error
            }
        }
    }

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
