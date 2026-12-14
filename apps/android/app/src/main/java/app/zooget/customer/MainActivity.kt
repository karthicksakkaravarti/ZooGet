package app.zooget.customer

import android.Manifest
import android.content.res.Configuration
import android.content.res.Resources
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.FilterChipDefaults
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.lifecycleScope
import androidx.lifecycle.repeatOnLifecycle
import com.razorpay.PaymentData
import com.razorpay.PaymentResultWithDataListener
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.filterNotNull
import kotlinx.coroutines.launch

internal val Navy = Color(0xFF0B2245)
internal val Marigold = Color(0xFFF5A000)
internal val Cream = Color(0xFFFFF8EC)
internal val GoldWash = Color(0xFFFFF0CF)
internal val Border = Color(0xFFE9DEC9)
internal val Muted = Color(0xFF546278)

private val ZooGetColors = lightColorScheme(
    primary = Navy,
    onPrimary = Cream,
    primaryContainer = GoldWash,
    onPrimaryContainer = Navy,
    secondary = Navy,
    onSecondary = Cream,
    secondaryContainer = GoldWash,
    onSecondaryContainer = Navy,
    background = Cream,
    onBackground = Navy,
    surface = Color.White,
    onSurface = Navy,
    onSurfaceVariant = Muted,
    outline = Color(0xFF8E826E),
    outlineVariant = Border,
)

class MainActivity : ComponentActivity(), PaymentResultWithDataListener {
    private lateinit var storefront: StorefrontViewModel
    private var pendingRefresh: Job? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge(
            statusBarStyle = SystemBarStyle.light(Color.Transparent.toArgb(), Navy.toArgb()),
            navigationBarStyle = SystemBarStyle.light(Cream.toArgb(), Navy.toArgb()),
        )
        storefront = ViewModelProvider(this)[StorefrontViewModel::class.java]
        if (storefront.razorpayTestCheckoutEnabled || storefront.pilotRazorpayCheckoutEnabled) lifecycleScope.launch {
            repeatOnLifecycle(Lifecycle.State.RESUMED) {
                snapshotFlow { storefront.razorpayPresentation }.filterNotNull().collect { payment ->
                    if (storefront.claimRazorpayPresentation(payment.id)) {
                        NativeRazorpayCheckout.clearUserData(this@MainActivity)
                        if (!NativeRazorpayCheckout.open(this@MainActivity, payment, storefront.language)) {
                            storefront.completeRazorpayPresentation(null)
                        }
                    }
                }
            }
        }
        if (storefront.pilotRazorpayCheckoutEnabled) lifecycleScope.launch {
            repeatOnLifecycle(Lifecycle.State.RESUMED) {
                snapshotFlow { storefront.pilotPaymentExpiry }.collectLatest { expiresAt ->
                    if (expiresAt != null) {
                        delay((expiresAt.toEpochMilli() - System.currentTimeMillis()).coerceAtLeast(0L) + 1L)
                        storefront.expirePaymentHold()
                    }
                }
            }
        }
        setContent {
            MaterialTheme(colorScheme = ZooGetColors) {
                ZooGetStorefront(storefront)
            }
        }
    }

    override fun onPaymentSuccess(paymentId: String?, data: PaymentData?) {
        storefront.completeRazorpayPresentation(NativeRazorpayCheckout.receiptFrom(paymentId, data))
    }

    override fun onPaymentError(code: Int, message: String?, data: PaymentData?) {
        storefront.completeRazorpayPresentation(null)
    }

    override fun onStart() {
        super.onStart()
        val account = storefront.account ?: return
        pendingRefresh = lifecycleScope.launch {
            snapshotFlow { account.state.expiresAtMillis.takeUnless { account.state.busy } }
                .collectLatest { expiresAt ->
                    if (expiresAt != null) {
                        delay((expiresAt - System.currentTimeMillis()).coerceAtLeast(1L))
                        account.restore()
                    }
                }
        }
    }

    override fun onResume() {
        super.onResume()
        storefront.onForeground()
    }

    override fun onStop() {
        pendingRefresh?.cancel()
        pendingRefresh = null
        super.onStop()
    }
}

@OptIn(ExperimentalLayoutApi::class, ExperimentalMaterial3Api::class)
@Composable
private fun ZooGetStorefront(store: StorefrontViewModel) {
    val language = store.language
    val context = LocalContext.current
    val configuration = LocalConfiguration.current
    val strings = remember(context, configuration, language) {
        val localized = Configuration(configuration).apply { setLocale(language.locale) }
        context.createConfigurationContext(localized).resources
    }

    val access = store.access
    if (access == StorefrontAccess.Shop) {
        CatalogScreen(store, language, strings)
    } else {
        WelcomeScreen(store.account, access, language, strings, store::changeLanguage)
    }
}

@OptIn(ExperimentalLayoutApi::class, ExperimentalMaterial3Api::class)
@Composable
private fun CatalogScreen(store: StorefrontViewModel, language: Language, strings: Resources) {
    var query by rememberSaveable { mutableStateOf("") }
    var categoryName by rememberSaveable { mutableStateOf<String?>(null) }
    var basketOpen by rememberSaveable { mutableStateOf(false) }
    var accountOpen by rememberSaveable { mutableStateOf(false) }
    var ordersOpen by rememberSaveable(store.ordersOwner) { mutableStateOf(false) }
    if (ordersOpen) {
        OrdersScreen(store, language, strings) { ordersOpen = false }
        return
    }
    val category = Category.entries.firstOrNull { it.name == categoryName }
    val products = store.catalog
    val filtered = remember(products, category, query) { visibleProducts(products, category, query) }
    val basket = if (store.catalogReady) store.basket else Basket()
    val minimumCardWidth = (150 * LocalDensity.current.fontScale.coerceIn(1f, 1.7f)).dp
    val requestLocation = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
        store.checkLocation()
    }
    val checkLocation: () -> Unit = {
        if (store.needsLocationPermission) {
            requestLocation.launch(arrayOf(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION))
        } else {
            store.checkLocation()
        }
    }

    Scaffold(
        containerColor = Cream,
        bottomBar = {
            Surface(color = Cream) {
                Column(Modifier.navigationBarsPadding()) {
                    HorizontalDivider(color = Border)
                    Row(
                        Modifier.fillMaxWidth().padding(horizontal = 18.dp, vertical = 8.dp),
                        horizontalArrangement = Arrangement.spacedBy(12.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text(
                            strings.getString(checkoutLabel(store)),
                            Modifier.weight(1f),
                            color = Muted,
                            style = MaterialTheme.typography.bodySmall,
                        )
                        Button(
                            onClick = { basketOpen = true },
                            colors = ButtonDefaults.buttonColors(containerColor = Marigold, contentColor = Navy),
                        ) { Text(strings.getString(R.string.basket_count, basket.count)) }
                    }
                }
            }
        },
    ) { insets ->
        LazyVerticalGrid(
            columns = GridCells.Adaptive(minimumCardWidth),
            modifier = Modifier.padding(insets),
            contentPadding = PaddingValues(horizontal = 18.dp, vertical = 14.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            item(span = { GridItemSpan(maxLineSpan) }) {
                FlowRow(
                    Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    itemVerticalAlignment = Alignment.CenterVertically,
                ) {
                    Row(
                        Modifier.semantics(mergeDescendants = true) {
                            contentDescription = "ZooGet"
                        },
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Image(painterResource(R.drawable.zooget_mark), null, Modifier.size(28.dp, 36.dp))
                        Image(painterResource(R.drawable.zooget_wordmark), null, Modifier.width(110.dp).height(28.dp))
                    }
                    FlowRow(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                        TextButton(onClick = { ordersOpen = true }) {
                            Text(strings.getString(R.string.orders))
                        }
                        if (store.account != null) {
                            TextButton(onClick = { accountOpen = true }) {
                                Text(strings.getString(R.string.auth_account))
                            }
                        }
                        TextButton(onClick = store::changeLanguage) {
                            Text(if (language == Language.English) "தமிழ்" else "English")
                        }
                    }
                }
            }
            item(span = { GridItemSpan(maxLineSpan) }) {
                Card(
                    shape = RoundedCornerShape(20.dp),
                    modifier = Modifier.fillMaxWidth(),
                    colors = CardDefaults.cardColors(containerColor = Navy, contentColor = Cream),
                ) {
                    Column(Modifier.padding(20.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                        Text(strings.getString(R.string.city_center), color = Marigold, fontWeight = FontWeight.Bold)
                        Text(
                            strings.getString(R.string.hero_title),
                            Modifier.semantics { heading() },
                            style = MaterialTheme.typography.headlineMedium,
                            fontWeight = FontWeight.ExtraBold,
                        )
                        Text(strings.getString(R.string.hero_copy))
                        Button(
                            onClick = checkLocation,
                            enabled = !store.basketLocked && store.locationMessage != R.string.location_checking,
                            colors = ButtonDefaults.buttonColors(containerColor = Marigold, contentColor = Navy),
                        ) { Text(strings.getString(R.string.check_location)) }
                        store.locationMessage?.let { message ->
                            Text(strings.getString(message), Modifier.semantics { liveRegion = LiveRegionMode.Polite })
                        }
                    }
                }
            }
            item(span = { GridItemSpan(maxLineSpan) }) {
                Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text(
                        strings.getString(R.string.shop_title),
                        Modifier.semantics { heading() },
                        style = MaterialTheme.typography.titleLarge,
                        fontWeight = FontWeight.Bold,
                    )
                    if (store.isPreview) Text(strings.getString(R.string.sample_catalog), color = Muted)
                    OutlinedTextField(
                        value = query,
                        onValueChange = { query = it },
                        modifier = Modifier.fillMaxWidth(),
                        singleLine = true,
                        label = { Text(strings.getString(R.string.search_groceries)) },
                    )
                    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        for (option in listOf(null) + Category.entries) {
                            FilterChip(
                                selected = category == option,
                                onClick = { categoryName = option?.name },
                                label = { Text(strings.getString(option?.label ?: R.string.all_categories)) },
                                colors = FilterChipDefaults.filterChipColors(
                                    selectedContainerColor = Navy,
                                    selectedLabelColor = Cream,
                                ),
                            )
                        }
                    }
                }
            }
            val message = store.catalogMessage
            when {
                message != null -> item(span = { GridItemSpan(maxLineSpan) }) {
                    Column(Modifier.semantics { liveRegion = LiveRegionMode.Polite }) {
                        Text(strings.getString(message), color = Muted)
                        if (message == R.string.catalog_error) {
                            TextButton(onClick = store::loadCatalog) {
                                Text(strings.getString(R.string.try_again))
                            }
                        }
                    }
                }
                filtered.isEmpty() -> item(span = { GridItemSpan(maxLineSpan) }) {
                    val empty = if (products.isEmpty()) R.string.catalog_empty else R.string.search_empty
                    Text(strings.getString(empty), color = Muted)
                }
                else -> items(filtered, key = { it.id }) { product ->
                    ProductCard(product, basket.quantity(product.id), language, strings, store.basketLocked) {
                        store.changeQuantity(product.id, 1)
                    }
                }
            }
        }
    }

    if (basketOpen) {
        ModalBottomSheet(onDismissRequest = { basketOpen = false }, containerColor = Cream) {
            BasketContents(store, products, basket, strings, { basketOpen = false }, checkLocation) {
                basketOpen = false
                ordersOpen = true
            }
        }
    }
    if (accountOpen) {
        store.account?.let { AccountSheet(it, language, strings, onClose = { accountOpen = false }) }
    }
}

@Composable
private fun ProductCard(
    product: Product,
    quantity: Int,
    language: Language,
    strings: Resources,
    locked: Boolean,
    add: () -> Unit,
) {
    val name = product.name(language)
    val addLabel = strings.getString(R.string.add_item, name)
    Card(
        colors = CardDefaults.cardColors(containerColor = Color.White),
        shape = RoundedCornerShape(16.dp),
    ) {
        Column(Modifier.fillMaxWidth().padding(14.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text(strings.getString(product.category.label), color = Muted, style = MaterialTheme.typography.labelMedium)
            Text(name, fontWeight = FontWeight.SemiBold)
            Text(product.packSize, color = Muted, style = MaterialTheme.typography.bodySmall)
            Text(formatPrice(product.pricePaise.toLong(), language), fontWeight = FontWeight.Bold)
            Button(
                onClick = add,
                enabled = !locked && quantity < 99,
                modifier = Modifier.fillMaxWidth().semantics { contentDescription = addLabel },
                colors = ButtonDefaults.buttonColors(containerColor = GoldWash, contentColor = Navy),
            ) { Text(strings.getString(R.string.add)) }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun BasketContents(
    store: StorefrontViewModel,
    products: List<Product>,
    basket: Basket,
    strings: Resources,
    close: () -> Unit,
    checkLocation: () -> Unit,
    openOrders: () -> Unit,
) {
    val language = store.language
    val held = (store.checkoutState as? CheckoutState.Held)?.reservation
    val pendingOrder = store.razorpayPendingOrder
    val lines = products.filter { basket.quantity(it.id) > 0 }
    LazyColumn(
        Modifier.fillMaxWidth(),
        contentPadding = PaddingValues(start = 20.dp, end = 20.dp, bottom = 20.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        item {
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
                Text(
                    strings.getString(R.string.basket),
                    Modifier.semantics { heading() },
                    style = MaterialTheme.typography.titleLarge,
                    fontWeight = FontWeight.Bold,
                )
                TextButton(onClick = close) { Text(strings.getString(R.string.close)) }
            }
        }
        if (held != null) {
            items(held.items, key = { it.productId }) { line ->
                Card(colors = CardDefaults.cardColors(containerColor = Color.White)) {
                    Column(Modifier.fillMaxWidth().padding(12.dp)) {
                        Text(line.name(language), fontWeight = FontWeight.SemiBold)
                        Text(strings.getString(R.string.hold_line, formatPrice(line.unitPricePaise.toLong(), language), line.quantity), color = Muted)
                        Text(formatPrice(line.totalPaise, language), fontWeight = FontWeight.Bold)
                    }
                }
            }
        } else if (pendingOrder != null) {
            val quantity = pendingOrder.quantities.values.sum()
            item { Text(strings.getQuantityString(R.plurals.razorpay_test_held_items, quantity, quantity), color = Muted) }
        } else if (lines.isEmpty()) {
            item { Text(strings.getString(R.string.basket_empty), color = Muted) }
        } else {
            items(lines, key = { it.id }) { product ->
                val name = product.name(language)
                val remove = strings.getString(R.string.remove_item, name)
                val add = strings.getString(R.string.add_item, name)
                val count = basket.quantity(product.id)
                Card(colors = CardDefaults.cardColors(containerColor = Color.White)) {
                    Column(Modifier.fillMaxWidth().padding(12.dp)) {
                        Text(name, fontWeight = FontWeight.SemiBold)
                        Text(formatPrice(product.pricePaise.toLong(), language), color = Muted)
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            TextButton(
                                onClick = { store.changeQuantity(product.id, -1) },
                                enabled = !store.basketLocked,
                                modifier = Modifier.semantics { contentDescription = remove },
                            ) { Text("−") }
                            Text(count.toString())
                            TextButton(
                                onClick = { store.changeQuantity(product.id, 1) },
                                enabled = !store.basketLocked && count < 99,
                                modifier = Modifier.semantics { contentDescription = add },
                            ) { Text("+") }
                        }
                    }
                }
            }
        }
        if (held != null || pendingOrder != null || lines.isNotEmpty()) {
            item {
                HorizontalDivider(color = Border)
                FlowRow(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    Text(strings.getString(R.string.subtotal), fontWeight = FontWeight.Bold)
                    Text(formatPrice(held?.subtotalPaise ?: pendingOrder?.subtotalPaise ?: basket.subtotal(products), language))
                }
            }
        }
        if (store.deliveryAddressEnabled && (held != null || pendingOrder == null && lines.isNotEmpty())) {
            item {
                DeliveryAddressSection(
                    strings = strings,
                    address = held?.deliveryAddress ?: store.deliveryAddress,
                    locationMessage = store.locationMessage,
                    locationVerified = store.locationVerified,
                    checking = store.locationMessage == R.string.location_checking,
                    locked = store.basketLocked,
                    onCheckLocation = checkLocation,
                    onConfirm = store::confirmDeliveryAddress,
                    held = held != null,
                )
            }
        }
        item { CheckoutActions(store, strings, lines.isNotEmpty(), checkLocation, openOrders) }
    }
}

@Composable
private fun CheckoutActions(
    store: StorefrontViewModel,
    strings: Resources,
    hasItems: Boolean,
    checkLocation: () -> Unit,
    openOrders: () -> Unit,
) {
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        val state = store.checkoutState
        when (state) {
            is CheckoutState.Held -> {
                val time = remember(state.reservation.expiresAt, store.language) {
                    DateTimeFormatter.ofLocalizedTime(FormatStyle.SHORT)
                        .withLocale(store.language.locale)
                        .withZone(ZoneId.of("Asia/Kolkata"))
                        .format(state.reservation.expiresAt)
                }
                CheckoutNotice(strings, R.string.hold_until, time)
                if (state.releaseFailed) CheckoutNotice(strings, R.string.hold_release_error)
                Button(onClick = store::releaseCheckout, enabled = store.canReleaseCheckout) {
                    Text(strings.getString(if (state.releasing) R.string.hold_pending else R.string.hold_release))
                }
            }
            CheckoutState.Reserving -> CheckoutNotice(strings, R.string.hold_pending)
            is CheckoutState.Retry -> {
                CheckoutNotice(strings, R.string.hold_retry)
                Button(onClick = store::reserveCheckout, enabled = store.canReserve) {
                    Text(strings.getString(R.string.try_again))
                }
            }
            is CheckoutState.Idle -> {
                state.message?.let { CheckoutNotice(strings, it) }
                when {
                    store.canReserve -> Button(onClick = store::reserveCheckout) {
                        Text(strings.getString(R.string.hold_reserve))
                    }
                    hasItems && !store.isPreview && !store.basketLocked && !store.deliveryAddressEnabled -> {
                        CheckoutNotice(strings, store.locationMessage ?: R.string.hold_location)
                        TextButton(onClick = checkLocation, enabled = store.locationMessage != R.string.location_checking) {
                            Text(strings.getString(R.string.check_location))
                        }
                    }
                }
            }
        }
        if (store.pilotQuoteEnabled) {
            if (state is CheckoutState.Held && !state.releasing && !store.razorpayRecoveryPending) {
                PilotQuoteActions(store, strings)
            }
            if (!store.pilotRazorpayCheckoutEnabled) {
                CheckoutNotice(strings, R.string.pilot_quote_payment_unavailable)
            } else if (store.pilotQuoteReview.quote?.acceptedAt != null ||
                store.razorpayRecoveryPending || store.razorpayState != RazorpayCheckoutState.Idle
            ) {
                PilotRazorpayCheckoutActions(store, strings, openOrders)
            }
            if (store.pilotRazorpayCheckoutEnabled) PreviousPilotPaymentActions(store, strings, openOrders)
            return@Column
        }
        val showSandbox = store.sandboxCheckoutEnabled && (store.sandboxRecoveryPending || store.sandboxSubmitting ||
            store.sandboxOrderId != null || store.sandboxOrderMessage != null ||
            (!store.razorpayTestCheckoutEnabled && state is CheckoutState.Held))
        if (showSandbox) {
            SandboxOrderActions(
                strings = strings,
                submitting = store.sandboxSubmitting,
                canSubmit = store.canPlaceSandboxOrder,
                retry = store.sandboxRecoveryPending,
                orderReference = store.sandboxOrderId?.toString()?.take(8)?.uppercase(),
                message = store.sandboxOrderMessage,
                onPlace = store::placeSandboxOrder,
                onViewOrders = openOrders,
            )
        } else if (store.razorpayTestCheckoutEnabled && (state is CheckoutState.Held || store.razorpayState != RazorpayCheckoutState.Idle)) {
            RazorpayCheckoutActions(store, strings, openOrders)
        } else {
            Text(strings.getString(checkoutLabel(store)), color = Muted)
        }
    }
}

@Composable
private fun PilotQuoteActions(store: StorefrontViewModel, strings: Resources) {
    val review = store.pilotQuoteReview
    val quote = review.quote
    review.message?.let { CheckoutNotice(strings, it) }
    if (quote == null) {
        if (review.loading) {
            CheckoutNotice(strings, R.string.pilot_quote_loading)
        } else {
            Button(onClick = store::reviewPilotQuote, enabled = store.canReviewPilotQuote) {
                Text(strings.getString(if (review.message == null) R.string.pilot_quote_review else R.string.try_again))
            }
        }
        return
    }

    Card(colors = CardDefaults.cardColors(containerColor = Color.White)) {
        Column(Modifier.fillMaxWidth().padding(14.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Text(
                strings.getString(R.string.pilot_quote_title),
                Modifier.semantics { heading() },
                style = MaterialTheme.typography.titleMedium,
                fontWeight = FontWeight.Bold,
            )
            val amounts = listOf(
                R.string.subtotal to quote.merchandisePaise,
                R.string.pilot_quote_delivery to quote.deliveryFeePaise,
                R.string.pilot_quote_tax_included to quote.includedTaxPaise,
                R.string.pilot_quote_tax_additional to quote.additionalTaxPaise,
                R.string.pilot_quote_payable to quote.payablePaise,
            )
            for ((label, amount) in amounts) {
                val total = label == R.string.pilot_quote_payable
                if (total) HorizontalDivider(color = Border)
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    Text(strings.getString(label), Modifier.weight(1f), fontWeight = if (total) FontWeight.Bold else null)
                    Text(formatPrice(amount, store.language), fontWeight = if (total) FontWeight.Bold else null)
                }
            }
            if (quote.cancellationPolicyRevision != null) {
                Text(strings.getString(R.string.pilot_quote_cancellation_terms), color = Muted)
            }
        }
    }
    if (quote.acceptedAt != null) {
        CheckoutNotice(strings, R.string.pilot_quote_accepted)
    } else {
        Button(onClick = { store.acceptPilotQuote(quote) }, enabled = store.canReviewPilotQuote) {
            Text(strings.getString(if (review.loading) R.string.pilot_quote_accepting else R.string.pilot_quote_accept))
        }
    }
}

private fun checkoutLabel(store: StorefrontViewModel): Int = when {
    store.account == null -> R.string.ordering_closed
    store.pilotRazorpayCheckoutEnabled -> R.string.pilot_payment_review_first
    store.pilotQuoteEnabled -> R.string.pilot_quote_payment_unavailable
    store.razorpayTestCheckoutEnabled -> R.string.razorpay_test_no_charge
    store.sandboxCheckoutEnabled -> R.string.sandbox_order_no_charge
    else -> R.string.hold_only
}

@Composable
internal fun CheckoutNotice(strings: Resources, message: Int, vararg formatArgs: Any) {
    Text(strings.getString(message, *formatArgs), Modifier.semantics { liveRegion = LiveRegionMode.Polite }, color = Muted)
}
