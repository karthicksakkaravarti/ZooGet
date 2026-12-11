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
import androidx.core.content.ContextCompat
import androidx.core.location.LocationManagerCompat
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import kotlin.coroutines.resume
import kotlinx.coroutines.CancellationException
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
    private val checkout = (storefront as? Storefront.Connected)?.let { backend ->
        BasketCheckout(
            client = backend.checkout(),
            scope = viewModelScope,
            ownerId = { account?.state?.ownerId },
            activeCredential = { account?.activeCredential() },
            onOutsideZone = {
                verifiedLocation = null
                locationMessage = R.string.location_outside
            },
        )
    }
    private val prefs = application.getSharedPreferences("zooget", Context.MODE_PRIVATE)
    private val basketKey = when (storefront) {
        Storefront.Preview, Storefront.Unavailable -> "basket.preview"
        is Storefront.Connected -> "basket.${storefront.base.host}"
    }

    var language by mutableStateOf(
        Language.entries.firstOrNull { it.tag == prefs.getString("language", null) } ?: Language.English,
    )
        private set
    var basket by mutableStateOf(readBasket())
        private set
    var catalog by mutableStateOf<List<Product>>(emptyList())
        private set
    var catalogMessage by mutableStateOf<Int?>(null)
        private set
    var locationMessage by mutableStateOf<Int?>(null)
        private set
    private var verifiedLocation by mutableStateOf<VerifiedLocation?>(null)

    val isPreview: Boolean get() = storefront == Storefront.Preview
    val needsLocationPermission: Boolean get() =
        storefront is Storefront.Connected && !hasLocationPermission(getApplication())
    val catalogReady: Boolean get() = catalogMessage == null
    internal val checkoutState: CheckoutState get() = checkout?.state ?: CheckoutState.Idle()
    val basketLocked: Boolean get() = checkout?.locked == true
    val canReserve: Boolean get() = checkout?.canReserve(currentVerifiedLocation, checkoutBasket) == true

    private val currentVerifiedLocation: VerifiedLocation?
        get() = verifiedLocation?.takeIf { hasLocationPermission(getApplication()) }
    private val checkoutBasket: Basket get() = if (catalogReady) basket else Basket()

    init {
        loadCatalog()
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

    fun loadCatalog() {
        if (basketLocked) return
        when (val config = storefront) {
            Storefront.Preview -> showCatalog(sampleCatalog)
            Storefront.Unavailable -> catalogMessage = R.string.connection_unavailable
            is Storefront.Connected -> {
                if (catalogMessage == R.string.catalog_loading) return
                catalogMessage = R.string.catalog_loading
                viewModelScope.launch {
                    try {
                        showCatalog(config.catalog())
                    } catch (exception: CancellationException) {
                        throw exception
                    } catch (_: Exception) {
                        catalogMessage = R.string.catalog_error
                    }
                }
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

        val context = getApplication<Application>()
        verifiedLocation = null
        if (!hasLocationPermission(context)) {
            locationMessage = R.string.location_permission
            return
        }

        locationMessage = R.string.location_checking
        viewModelScope.launch {
            try {
                val location = currentLocation(context) ?: error("Location unavailable")
                locationMessage = if (config.serviceable(location.latitude, location.longitude)) {
                    verifiedLocation = VerifiedLocation(location.latitude, location.longitude)
                    R.string.location_inside
                } else {
                    R.string.location_outside
                }
            } catch (exception: CancellationException) {
                throw exception
            } catch (_: SecurityException) {
                locationMessage = R.string.location_permission
            } catch (_: Exception) {
                locationMessage = R.string.location_error
            }
        }
    }

    private fun showCatalog(products: List<Product>) {
        catalog = products
        if (!basketLocked) {
            val validIds = products.mapTo(mutableSetOf()) { it.id }
            persistBasket(Basket(basket.quantities.filterKeys { it in validIds }))
        }
        catalogMessage = null
    }

    private fun persistBasket(updated: Basket) {
        if (updated == basket) return
        basket = updated
        prefs.edit().putString(basketKey, JSONObject(updated.quantities).toString()).apply()
    }

    private fun readBasket(): Basket = runCatching {
        val stored = JSONObject(prefs.getString(basketKey, "{}") ?: "{}")
        Basket(
            stored.keys().asSequence().mapNotNull { id ->
                val quantity = stored.opt(id) as? Int ?: return@mapNotNull null
                if (quantity in 1..99) id to quantity else null
            }.toMap(),
        )
    }.getOrDefault(Basket())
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
