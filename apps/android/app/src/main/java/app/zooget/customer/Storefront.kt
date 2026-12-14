package app.zooget.customer

import java.net.URI
import java.text.Normalizer
import java.text.NumberFormat
import java.time.LocalDate
import java.time.YearMonth
import java.util.Locale
import javax.net.ssl.HttpsURLConnection
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject

private const val PilotHub = "ramanathapuram-city-center"

enum class Language(val tag: String) {
    English("en-IN"), Tamil("ta-IN");

    val locale: Locale get() = Locale.forLanguageTag(tag)
    val alternate: Language get() = if (this == English) Tamil else English
}

enum class Category(val slug: String, val label: Int) {
    Pantry("pantry", R.string.pantry),
    Produce("produce", R.string.produce),
    Household("household", R.string.household),
}

enum class LotExpiryKind(val value: String, val label: Int) {
    Expiry("expiry", R.string.lot_expiry), UseBy("use_by", R.string.lot_use_by),
}

data class Product(
    val id: String,
    val nameEn: String,
    val nameTa: String,
    val packSize: String,
    val pricePaise: Int,
    val category: Category,
    val imageUrl: URI? = null,
    val sampleImage: Int? = null,
    val aliasesEn: List<String> = emptyList(),
    val aliasesTa: List<String> = emptyList(),
    val printedMrpPaise: Int? = null,
    val labelEn: String? = null,
    val labelTa: String? = null,
    val expiryKind: LotExpiryKind? = null,
    val printedExpiry: String? = null,
    val printedBestBefore: String? = null,
) {
    fun name(language: Language): String = if (language == Language.Tamil) {
        nameTa.ifBlank { nameEn }
    } else {
        nameEn.ifBlank { nameTa }
    }

    fun packLabel(language: Language): String? = if (language == Language.Tamil) labelTa else labelEn
}

val sampleCatalog = listOf(
    Product("ponni-rice", "Ponni rice", "பொன்னி அரிசி", "1 kg", 7900, Category.Pantry),
    Product("toor-dal", "Toor dal", "துவரம் பருப்பு", "500 g", 8900, Category.Pantry),
    Product("tomatoes", "Tomatoes", "தக்காளி", "500 g", 2800, Category.Produce),
    Product("bananas", "Robusta bananas", "பச்சை வாழைப்பழம்", "6 pcs", 4800, Category.Produce),
    Product("dishwashing-bar", "Dishwashing bar", "பாத்திரம் தேய்க்கும் சோப்பு", "200 g", 2500, Category.Household),
    Product("handwash", "Handwash refill", "கை கழுவும் திரவம்", "200 mL", 4900, Category.Household),
).map { product -> product.copy(sampleImage = bundledProductArtwork(product.id)) }

private fun bundledProductArtwork(slug: String): Int? = when (slug) {
    "tomato", "tomatoes" -> R.drawable.product_tomato
    "staging-carrot-500g" -> R.drawable.product_carrot
    "staging-ponni-rice-1kg", "ponni-rice" -> R.drawable.product_ponni_rice
    "staging-dishwashing-bar-200g", "dishwashing-bar" -> R.drawable.product_dishwashing_bar
    else -> null
}

// Match the public photo URL format accepted by the catalog editor.
private val catalogImagePattern = Regex(
    """https://(?:[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z]{2,63}/(?:[A-Za-z0-9._~!$&'()*+,;=:@/-]|%[A-Fa-f0-9]{2})+""",
)
private val internalDomainSuffixes = setOf("local", "localhost", "internal")

private fun catalogImageUrl(value: String): URI? {
    if (value.length > 512 || !catalogImagePattern.matches(value)) return null
    val url = runCatching { URI(value) }.getOrNull() ?: return null
    val suffix = url.host?.substringAfterLast('.')?.lowercase(Locale.ROOT) ?: return null
    return url.takeUnless { suffix in internalDomainSuffixes }
}

private fun StorefrontReply.isMissingCatalogRpc(): Boolean =
    status == 404 && runCatching { JSONObject(body).opt("code") }.getOrNull() == "PGRST202"

private fun JSONObject.catalogAliases(field: String): List<String> {
    val aliases = optJSONArray(field) ?: error("Invalid product $field")
    require(aliases.length() <= 8) { "Invalid product $field" }
    return List(aliases.length()) { index ->
        val alias = aliases.opt(index) as? String ?: error("Invalid product $field")
        require(alias.isNotBlank() && alias.codePointCount(0, alias.length) <= 80 && alias.none(Char::isISOControl)) {
            "Invalid product $field"
        }
        alias
    }
}

private fun JSONObject.catalogPackLabel(field: String): String? = when (val value = get(field)) {
    JSONObject.NULL -> null
    is String -> {
        require(value.any { !it.isWhitespace() && it != '\uFEFF' } && value.codePointCount(0, value.length) <= 1_000 &&
            Normalizer.isNormalized(value, Normalizer.Form.NFC) &&
            value.codePoints().noneMatch {
                it in 0xD800..0xDFFF || (Character.isISOControl(it) && it != '\t'.code && it != '\n'.code)
            }) {
            "Invalid product $field"
        }
        value
    }
    else -> error("Invalid product $field")
}

private val printedDatePattern = Regex("[0-9]{4}-[0-9]{2}(-[0-9]{2})?")

private fun JSONObject.catalogLotDate(field: String): String? = when (val value = get(field)) {
    JSONObject.NULL -> null
    is String -> {
        require(printedDatePattern.matches(value) && value.take(4) != "0000") { "Invalid product $field" }
        if (value.length == 7) YearMonth.parse(value) else LocalDate.parse(value)
        value
    }
    else -> error("Invalid product $field")
}

private fun JSONObject.catalogExpiryKind(): LotExpiryKind? = when (val value = get("expiry_kind")) {
    JSONObject.NULL -> null
    else -> LotExpiryKind.entries.singleOrNull { it.value == value } ?: error("Invalid product expiry kind")
}

internal suspend fun readStorefrontCatalog(
    accessToken: String?,
    useBundledArt: Boolean,
    post: suspend (String, JSONObject, String?) -> StorefrontReply,
): List<Product> {
    val parameters = JSONObject().put("p_hub_slug", PilotHub)
    // Only an absent RPC authorizes an older request. Permission and service failures stay failures.
    var version = 5
    var reply = post("storefront_catalog_v$version", parameters, accessToken)
    while (version > 1 && reply.isMissingCatalogRpc()) {
        version--
        reply = post("storefront_catalog_v$version", parameters, accessToken)
    }
    check(reply.status in 200..299) { "Storefront request failed" }
    val rows = JSONArray(reply.body)
    val products = List(rows.length()) { index ->
        val row = rows.getJSONObject(index)
        val category = Category.entries.singleOrNull { it.slug == row.opt("category") }
            ?: error("Unknown product category")
        val price = row.opt("price_paise") as? Int ?: error("Invalid product price")
        require(price > 0)
        val id = row.requiredText("id")
        val slug = row.opt("slug") as? String ?: id
        val printedMrp = if (version >= 4) {
            when (val value = row.get("printed_mrp_paise")) {
                JSONObject.NULL -> null
                is Int -> value.also { require(it >= price) { "Invalid printed MRP" } }
                else -> error("Invalid printed MRP")
            }
        } else null
        val labelEn = if (version >= 4) row.catalogPackLabel("label_en") else null
        val labelTa = if (version >= 4) row.catalogPackLabel("label_ta") else null
        require((labelEn == null) == (labelTa == null)) { "Incomplete product pack labels" }
        val expiryKind = if (version >= 5) row.catalogExpiryKind() else null
        val expiry = if (version >= 5) row.catalogLotDate("printed_expiry") else null
        val bestBefore = if (version >= 5) row.catalogLotDate("printed_best_before") else null
        require((expiryKind == null) == (expiry == null)) { "Incomplete printed expiry" }
        Product(
            id = id,
            nameEn = row.requiredText("name_en"),
            nameTa = row.requiredText("name_ta"),
            packSize = row.requiredText("pack_size"),
            pricePaise = price,
            category = category,
            imageUrl = (row.opt("image_url") as? String)?.let(::catalogImageUrl),
            sampleImage = if (useBundledArt) bundledProductArtwork(slug) else null,
            aliasesEn = if (version >= 3) row.catalogAliases("aliases_en") else emptyList(),
            aliasesTa = if (version >= 3) row.catalogAliases("aliases_ta") else emptyList(),
            printedMrpPaise = printedMrp,
            labelEn = labelEn,
            labelTa = labelTa,
            expiryKind = expiryKind,
            printedExpiry = expiry,
            printedBestBefore = bestBefore,
        )
    }
    require(products.map { it.id }.toSet().size == products.size)
    return products
}

private fun searchableCatalogText(text: String): String =
    Normalizer.normalize(text.lowercase(Locale.ROOT), Normalizer.Form.NFC)

fun visibleProducts(products: List<Product>, category: Category?, query: String): List<Product> {
    val term = searchableCatalogText(query.trim())
    return products.filter { product ->
        (category == null || product.category == category) &&
            (term.isEmpty() || searchableCatalogText(product.nameEn).contains(term) ||
                searchableCatalogText(product.nameTa).contains(term) ||
                searchableCatalogText(product.packSize).contains(term) ||
                product.aliasesEn.any { searchableCatalogText(it).contains(term) } ||
                product.aliasesTa.any { searchableCatalogText(it).contains(term) })
    }
}

data class Basket(val quantities: Map<String, Int> = emptyMap()) {
    val count: Int get() = quantities.values.sum()
    fun quantity(id: String): Int = quantities[id] ?: 0

    fun change(id: String, delta: Int): Basket {
        val updated = (quantity(id) + delta).coerceIn(0, 99)
        return Basket(if (updated == 0) quantities - id else quantities + (id to updated))
    }

    fun subtotal(products: List<Product>): Long = products.sumOf { it.pricePaise.toLong() * quantity(it.id) }
}

fun formatPrice(paise: Long, language: Language): String =
    NumberFormat.getCurrencyInstance(language.locale).apply {
        minimumFractionDigits = 0
        maximumFractionDigits = 2
    }.format(paise.toBigDecimal().movePointLeft(2))

internal enum class StorefrontAccess { Shop, SignIn, Restoring, Retry, Unavailable }

private val hostedSupabaseOrigin = Regex("https://[a-z0-9]{20}\\.supabase\\.co")

internal fun pilotQuoteAllowed(base: URI, approvedOrigin: String): Boolean =
    hostedSupabaseOrigin.matches(approvedOrigin) && base.toString() == approvedOrigin && !isZooGetStagingOrigin(base)

internal fun pilotAftercareAllowed(base: URI, approvedOrigin: String, optedIn: Boolean): Boolean =
    optedIn && pilotQuoteAllowed(base, approvedOrigin)

internal fun Storefront.accessFor(account: PhoneAccountState?): StorefrontAccess = when (this) {
    Storefront.Preview -> StorefrontAccess.Shop
    Storefront.Unavailable -> StorefrontAccess.Unavailable
    is Storefront.Connected -> when {
        account == null -> StorefrontAccess.Unavailable
        account.restoring -> StorefrontAccess.Restoring
        account.needsRestore -> StorefrontAccess.Retry
        account.signedIn -> StorefrontAccess.Shop
        account.expiresAtMillis != null -> StorefrontAccess.Restoring
        else -> StorefrontAccess.SignIn
    }
}

sealed interface Storefront {
    data object Preview : Storefront
    data object Unavailable : Storefront

    class Connected(val base: URI, private val publishableKey: String) : Storefront {
        internal fun phoneAuth() = PhoneAuthClient.connect(base, publishableKey)
        internal fun checkout(): CheckoutClient {
            val staging = isZooGetStagingOrigin(base)
            val addresses = staging && BuildConfig.ENABLE_DELIVERY_ADDRESS
            val pilotQuote = pilotQuoteAllowed(base, BuildConfig.PILOT_QUOTE_SUPABASE_URL)
            val pilotAftercare = pilotAftercareAllowed(
                base, BuildConfig.PILOT_QUOTE_SUPABASE_URL, BuildConfig.ENABLE_PILOT_ORDER_AFTERCARE,
            )
            return CheckoutClient(
                stagingAftercareEnabled = staging,
                deliveryAddressEnabled = addresses || pilotQuote,
                postSandbox = if (addresses && BuildConfig.ENABLE_STAGING_TEST_CHECKOUT) ::postSandboxOrder else null,
                pilotQuoteEnabled = pilotQuote,
                pilotAftercareEnabled = pilotAftercare,
                postPilotCancellation = if (pilotAftercare && BuildConfig.ENABLE_PILOT_ORDER_CANCELLATIONS) {
                    ::postPilotOrderCancellation
                } else null,
                post = ::postRpc,
            )
        }

        internal fun razorpayTestPayment(): RazorpayTestPaymentClient? {
            if (!razorpayTestPaymentAllowed(
                    base, publishableKey, BuildConfig.ENABLE_DELIVERY_ADDRESS, BuildConfig.ENABLE_STAGING_RAZORPAY_CHECKOUT,
                )
            ) return null
            return RazorpayTestPaymentClient(::postRazorpayTestPayment)
        }

        internal fun pilotRazorpayPayment(): PilotRazorpayPaymentClient? {
            if (!pilotRazorpayPaymentAllowed(
                    base, BuildConfig.PILOT_QUOTE_SUPABASE_URL, publishableKey, BuildConfig.ENABLE_RAZORPAY_PILOT_CHECKOUT,
                )
            ) return null
            return PilotRazorpayPaymentClient(::postPilotRazorpayPayment)
        }

        internal suspend fun catalog(accessToken: String?): List<Product> =
            readStorefrontCatalog(accessToken, useBundledArt = isZooGetStagingOrigin(base), post = ::postRpc)

        internal suspend fun serviceable(latitude: Double, longitude: Double, accessToken: String?): Boolean {
            if (latitude !in -90.0..90.0 || longitude !in -180.0..180.0) return false
            val params = JSONObject().put("p_latitude", latitude).put("p_longitude", longitude)
            val rows = rpc("check_serviceability_v1", params, accessToken)
            require(rows.length() == 1)
            return rows.getJSONObject(0).opt("serviceable") as? Boolean
                ?: error("Invalid delivery coverage")
        }

        private suspend fun rpc(name: String, params: JSONObject, accessToken: String?): JSONArray {
            val reply = postRpc(name, params, accessToken)
            check(reply.status in 200..299) { "Storefront request failed" }
            return JSONArray(reply.body)
        }

        private suspend fun postRpc(name: String, params: JSONObject, accessToken: String?): StorefrontReply =
            postJson("/rest/v1/rpc/$name", params, accessToken)

        private suspend fun postSandboxOrder(params: JSONObject, accessToken: String): StorefrontReply =
            postJson("/functions/v1/staging-test-checkout", params, accessToken, 20_000)

        private suspend fun postRazorpayTestPayment(params: JSONObject, accessToken: String): StorefrontReply =
            postJson("/functions/v1/checkout-payment", params, accessToken, 20_000)

        private suspend fun postPilotRazorpayPayment(params: JSONObject, accessToken: String): StorefrontReply =
            postJson("/functions/v1/pilot-checkout-payment", params, accessToken, 35_000)

        private suspend fun postPilotOrderCancellation(params: JSONObject, accessToken: String): StorefrontReply =
            postJson("/functions/v1/pilot-order-cancellation", params, accessToken, 40_000)

        private suspend fun postJson(
            path: String,
            params: JSONObject,
            accessToken: String?,
            readTimeoutMillis: Int = 8_000,
        ): StorefrontReply = withContext(Dispatchers.IO) {
            val connection = base.resolve(path).toURL().openConnection() as HttpsURLConnection
            try {
                connection.requestMethod = "POST"
                connection.instanceFollowRedirects = false
                connection.useCaches = false
                connection.connectTimeout = 8_000
                connection.readTimeout = readTimeoutMillis
                connection.setRequestProperty("apikey", publishableKey)
                connection.setRequestProperty("Content-Type", "application/json")
                if (accessToken != null) connection.setRequestProperty("Authorization", "Bearer $accessToken")
                connection.doOutput = true
                connection.outputStream.use { it.write(params.toString().toByteArray(Charsets.UTF_8)) }
                val status = connection.responseCode
                val stream = if (status in 200..299) connection.inputStream else connection.errorStream
                StorefrontReply(status, stream?.bufferedReader()?.use { it.readText() }.orEmpty())
            } finally {
                connection.disconnect()
            }
        }
    }

    companion object {
        fun fromConfig(url: String, key: String, allowPreview: Boolean = false): Storefront {
            if (url.isBlank() && key.isBlank() && allowPreview) return Preview
            val base = runCatching { URI(url) }.getOrNull()
            if (base == null || base.scheme != "https" || base.host.isNullOrBlank() ||
                base.userInfo != null || base.query != null || base.fragment != null ||
                base.path !in setOf("", "/") || key.isBlank()
            ) return Unavailable
            return Connected(base, key)
        }
    }
}

private fun JSONObject.requiredText(field: String): String =
    (opt(field) as? String)?.takeIf { it.isNotBlank() } ?: error("Invalid product $field")
