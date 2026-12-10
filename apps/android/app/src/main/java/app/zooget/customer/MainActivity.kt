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
import androidx.compose.foundation.layout.heightIn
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
import androidx.lifecycle.ViewModelProvider

private val Navy = Color(0xFF0B2245)
private val Marigold = Color(0xFFF5A000)
private val Cream = Color(0xFFFFF8EC)
private val GoldWash = Color(0xFFFFF0CF)
private val Border = Color(0xFFE9DEC9)
private val Muted = Color(0xFF546278)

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

class MainActivity : ComponentActivity() {
    private lateinit var storefront: StorefrontViewModel

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge(
            statusBarStyle = SystemBarStyle.light(Color.Transparent.toArgb(), Navy.toArgb()),
            navigationBarStyle = SystemBarStyle.light(Cream.toArgb(), Navy.toArgb()),
        )
        storefront = ViewModelProvider(this)[StorefrontViewModel::class.java]
        setContent {
            MaterialTheme(colorScheme = ZooGetColors) {
                ZooGetStorefront(storefront)
            }
        }
    }

    override fun onStart() {
        super.onStart()
        storefront.account?.restore()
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

    var query by rememberSaveable { mutableStateOf("") }
    var categoryName by rememberSaveable { mutableStateOf<String?>(null) }
    var basketOpen by rememberSaveable { mutableStateOf(false) }
    var accountOpen by rememberSaveable { mutableStateOf(false) }
    val category = Category.entries.firstOrNull { it.name == categoryName }
    val products = store.catalog
    val filtered = remember(products, category, query) { visibleProducts(products, category, query) }
    val basket = if (store.catalogReady) store.basket else Basket()
    val minimumCardWidth = (150 * LocalDensity.current.fontScale.coerceIn(1f, 1.7f)).dp
    val requestLocation = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
        store.checkLocation()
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
                            strings.getString(R.string.ordering_closed),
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
                        store.account?.let { account ->
                            val signedIn = account.state.phone != null || account.state.needsRestore
                            TextButton(onClick = {
                                account.restore()
                                accountOpen = true
                            }) {
                                Text(strings.getString(if (signedIn) R.string.auth_account else R.string.auth_signin))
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
                            onClick = {
                                if (store.needsLocationPermission) {
                                    requestLocation.launch(arrayOf(
                                        Manifest.permission.ACCESS_FINE_LOCATION,
                                        Manifest.permission.ACCESS_COARSE_LOCATION,
                                    ))
                                } else {
                                    store.checkLocation()
                                }
                            },
                            enabled = store.locationMessage != R.string.location_checking,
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
                    ProductCard(product, basket.quantity(product.id), language, strings) {
                        store.changeQuantity(product.id, 1)
                    }
                }
            }
        }
    }

    if (basketOpen) {
        ModalBottomSheet(onDismissRequest = { basketOpen = false }, containerColor = Cream) {
            BasketContents(products, basket, language, strings, { basketOpen = false }, store::changeQuantity)
        }
    }
    if (accountOpen) {
        store.account?.let { AccountSheet(it, strings, onClose = { accountOpen = false }) }
    }
}

@Composable
private fun ProductCard(
    product: Product,
    quantity: Int,
    language: Language,
    strings: Resources,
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
                enabled = quantity < 99,
                modifier = Modifier.fillMaxWidth().semantics { contentDescription = addLabel },
                colors = ButtonDefaults.buttonColors(containerColor = GoldWash, contentColor = Navy),
            ) { Text(strings.getString(R.string.add)) }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun BasketContents(
    products: List<Product>,
    basket: Basket,
    language: Language,
    strings: Resources,
    close: () -> Unit,
    changeQuantity: (String, Int) -> Unit,
) {
    Column(Modifier.fillMaxWidth().padding(horizontal = 20.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
            Text(
                strings.getString(R.string.basket),
                Modifier.semantics { heading() },
                style = MaterialTheme.typography.titleLarge,
                fontWeight = FontWeight.Bold,
            )
            TextButton(onClick = close) { Text(strings.getString(R.string.close)) }
        }
        if (basket.count == 0) {
            Text(strings.getString(R.string.basket_empty), color = Muted)
        } else {
            LazyColumn(Modifier.heightIn(max = 360.dp), verticalArrangement = Arrangement.spacedBy(7.dp)) {
                items(products.filter { basket.quantity(it.id) > 0 }, key = { it.id }) { product ->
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
                                    onClick = { changeQuantity(product.id, -1) },
                                    modifier = Modifier.semantics { contentDescription = remove },
                                ) { Text("−") }
                                Text(count.toString())
                                TextButton(
                                    onClick = { changeQuantity(product.id, 1) },
                                    enabled = count < 99,
                                    modifier = Modifier.semantics { contentDescription = add },
                                ) { Text("+") }
                            }
                        }
                    }
                }
            }
            HorizontalDivider(color = Border)
            FlowRow(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                Text(strings.getString(R.string.subtotal), fontWeight = FontWeight.Bold)
                Text(formatPrice(basket.subtotal(products), language))
            }
        }
        Text(strings.getString(R.string.ordering_closed), Modifier.padding(bottom = 20.dp), color = Muted)
    }
}
