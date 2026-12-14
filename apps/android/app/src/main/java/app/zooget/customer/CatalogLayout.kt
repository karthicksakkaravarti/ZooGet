package app.zooget.customer

import android.content.res.Resources
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp

internal val CatalogMaxWidth = 690.dp

@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun CatalogHeader(
    language: Language,
    strings: Resources,
    changeLanguage: () -> Unit,
    openOrders: () -> Unit,
    openAccount: (() -> Unit)?,
) {
    FlowRow(
        Modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.SpaceBetween,
        verticalArrangement = Arrangement.spacedBy(4.dp),
        itemVerticalAlignment = Alignment.CenterVertically,
    ) {
        Row(
            Modifier.semantics { contentDescription = "ZooGet" },
            horizontalArrangement = Arrangement.spacedBy(5.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Image(painterResource(R.drawable.zooget_mark), null, Modifier.size(24.dp, 32.dp))
            Image(painterResource(R.drawable.zooget_wordmark), null, Modifier.size(105.dp, 27.dp))
        }
        Row(horizontalArrangement = Arrangement.spacedBy(5.dp), verticalAlignment = Alignment.CenterVertically) {
            Surface(
                onClick = changeLanguage,
                modifier = Modifier.defaultMinSize(minWidth = 48.dp, minHeight = 48.dp).testTag("language-toggle"),
                shape = CircleShape,
                color = GoldWash,
            ) {
                Box(Modifier.padding(horizontal = 10.dp), contentAlignment = Alignment.Center) {
                    Text(
                        if (language == Language.English) "தமிழ்" else "English",
                        style = MaterialTheme.typography.labelMedium,
                        fontWeight = FontWeight.Bold,
                    )
                }
            }
            CatalogToolbarButton(R.drawable.ic_catalog_orders, strings.getString(R.string.orders), "open-orders", openOrders)
            if (openAccount != null) {
                CatalogToolbarButton(
                    R.drawable.ic_catalog_account, strings.getString(R.string.auth_account), "open-account", openAccount,
                )
            }
        }
    }
}

@Composable
private fun CatalogToolbarButton(icon: Int, label: String, tag: String, onClick: () -> Unit) {
    Surface(
        onClick = onClick,
        modifier = Modifier.size(48.dp).testTag(tag).semantics { contentDescription = label },
        color = Color.White,
        shape = CircleShape,
        border = BorderStroke(1.dp, Border),
    ) {
        Box(contentAlignment = Alignment.Center) {
            Icon(painterResource(icon), null, Modifier.size(20.dp), tint = Navy)
        }
    }
}

@Composable
internal fun CatalogDeliveryHeader(caption: String, title: String, status: String?, enabled: Boolean, onClick: () -> Unit) {
    Surface(color = Navy, contentColor = Cream, shape = RoundedCornerShape(20.dp)) {
        Column(Modifier.fillMaxWidth().padding(vertical = 6.dp)) {
            Surface(
                onClick = onClick,
                enabled = enabled,
                color = Navy,
                contentColor = Cream,
                modifier = Modifier.fillMaxWidth().testTag("delivery-check"),
            ) {
                Row(
                    Modifier.defaultMinSize(minHeight = 48.dp).padding(horizontal = 13.dp, vertical = 4.dp),
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Box(Modifier.size(38.dp).background(Marigold, CircleShape), contentAlignment = Alignment.Center) {
                        Icon(painterResource(R.drawable.ic_catalog_pin), null, Modifier.size(21.dp), tint = Navy)
                    }
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                        Text(caption, color = GoldWash, style = MaterialTheme.typography.labelSmall)
                        Text(title, style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.Bold)
                    }
                    Icon(painterResource(R.drawable.ic_catalog_chevron), null, Modifier.size(18.dp), tint = GoldWash)
                }
            }
            if (status != null) {
                Text(status, Modifier.padding(horizontal = 13.dp, vertical = 6.dp)
                    .semantics { liveRegion = LiveRegionMode.Polite }, color = GoldWash,
                    style = MaterialTheme.typography.bodySmall)
            }
        }
    }
}

@Composable
internal fun CatalogSearch(query: String, onQueryChange: (String) -> Unit, strings: Resources) {
    val focus = LocalFocusManager.current
    val label = strings.getString(R.string.search_groceries)
    OutlinedTextField(
        value = query,
        onValueChange = onQueryChange,
        modifier = Modifier.fillMaxWidth().testTag("catalog-search").semantics { contentDescription = label },
        placeholder = { Text(label, color = Muted) },
        leadingIcon = { Icon(painterResource(R.drawable.ic_catalog_search), null, Modifier.size(21.dp), tint = Navy) },
        trailingIcon = if (query.isEmpty()) null else {
            {
                IconButton(onClick = { onQueryChange("") }, modifier = Modifier.testTag("clear-catalog-search")) {
                    Icon(painterResource(R.drawable.ic_catalog_close), strings.getString(R.string.clear_catalog_search), tint = Muted)
                }
            }
        },
        singleLine = true,
        shape = RoundedCornerShape(15.dp),
        colors = OutlinedTextFieldDefaults.colors(
            focusedContainerColor = Color.White,
            unfocusedContainerColor = Color.White,
            focusedBorderColor = Navy,
            unfocusedBorderColor = Border,
        ),
        keyboardOptions = KeyboardOptions(autoCorrectEnabled = false, imeAction = ImeAction.Search),
        keyboardActions = KeyboardActions(onSearch = { focus.clearFocus() }),
    )
}

@Composable
internal fun CatalogCategoryPicker(category: Category?, strings: Resources, select: (Category?) -> Unit) {
    BoxWithConstraints(Modifier.fillMaxWidth()) {
        val columns = if (maxWidth < 300.dp || LocalDensity.current.fontScale >= 1.35f) 2 else 4
        Column(Modifier.selectableGroup(), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(strings.getString(R.string.shop_categories), Modifier.semantics { heading() },
                style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.Bold)
            for (options in (listOf(null) + Category.entries).chunked(columns)) {
                Row(Modifier.fillMaxWidth().height(IntrinsicSize.Min), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    for (option in options) {
                        val selected = option == category
                        val shape = RoundedCornerShape(13.dp)
                        Surface(
                            modifier = Modifier.weight(1f).fillMaxHeight().clip(shape)
                                .selectable(selected = selected, role = Role.Tab, onClick = { select(option) })
                                .testTag("category-${option?.slug ?: "all"}"),
                            color = if (selected) GoldWash else Color.White,
                            shape = shape,
                            border = BorderStroke(if (selected) 1.5.dp else 1.dp, if (selected) Navy else Border),
                        ) {
                            Column(horizontalAlignment = Alignment.CenterHorizontally) {
                                CategoryArtwork(option)
                                Box(Modifier.fillMaxWidth().weight(1f).defaultMinSize(minHeight = 36.dp)
                                    .padding(horizontal = 4.dp, vertical = 5.dp), contentAlignment = Alignment.Center) {
                                    Text(strings.getString(option?.label ?: R.string.all_categories), textAlign = TextAlign.Center,
                                        style = MaterialTheme.typography.labelSmall, fontWeight = FontWeight.Bold)
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun CategoryArtwork(category: Category?) {
    val asset = when (category) {
        Category.Pantry -> R.drawable.category_pantry
        Category.Produce -> R.drawable.category_produce
        Category.Household -> R.drawable.category_household
        null -> null
    }
    Box(Modifier.fillMaxWidth().height(50.dp).background(GoldWash), contentAlignment = Alignment.Center) {
        if (asset != null) {
            Image(painterResource(asset), null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
        } else {
            Icon(painterResource(R.drawable.ic_catalog_grid), null, Modifier.size(24.dp), tint = Navy)
        }
    }
}

@Composable
internal fun CatalogProductCard(
    product: Product, quantity: Int, language: Language, strings: Resources, locked: Boolean, adjust: (Int) -> Unit,
) {
    val name = product.name(language)
    Surface(color = Color.White, shape = RoundedCornerShape(17.dp), border = BorderStroke(1.dp, Border)) {
        Column(Modifier.fillMaxWidth().padding(10.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            val photoShape = RoundedCornerShape(11.dp)
            StorefrontProductPhoto(product, Modifier.fillMaxWidth().aspectRatio(1.42f).clip(photoShape).background(Cream)) {
                Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                    Icon(painterResource(R.drawable.ic_catalog_bag), null, Modifier.size(33.dp), tint = Muted)
                }
            }
            Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
                Text(name, style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.Bold)
                Text(product.packSize, color = Muted, style = MaterialTheme.typography.bodySmall)
                Text(formatPrice(product.pricePaise.toLong(), language),
                    style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.ExtraBold)
                product.printedMrpPaise?.let { mrp ->
                    Text(strings.getString(R.string.printed_mrp, formatPrice(mrp.toLong(), language)),
                        color = Muted, style = MaterialTheme.typography.bodySmall)
                }
                product.expiryKind?.let { kind ->
                    product.printedExpiry?.let { date ->
                        Text(strings.getString(kind.label, date), color = Muted, style = MaterialTheme.typography.bodySmall)
                    }
                }
                product.printedBestBefore?.let { date ->
                    Text(strings.getString(R.string.lot_best_before, date), color = Muted, style = MaterialTheme.typography.bodySmall)
                }
            }
            product.packLabel(language)?.let { label ->
                CatalogPackDetails(product.id, name, label, strings)
            }
            if (quantity == 0) {
                Button(
                    onClick = { adjust(1) }, enabled = !locked,
                    modifier = Modifier.fillMaxWidth().defaultMinSize(minHeight = 48.dp).testTag("add-${product.id}")
                        .semantics { contentDescription = strings.getString(R.string.add_item, name) },
                    shape = RoundedCornerShape(12.dp),
                    contentPadding = PaddingValues(horizontal = 6.dp, vertical = 8.dp),
                    colors = ButtonDefaults.buttonColors(containerColor = GoldWash, contentColor = Navy),
                ) {
                    Text("+", style = MaterialTheme.typography.titleMedium)
                    Text(strings.getString(R.string.add), modifier = Modifier.padding(start = 6.dp))
                }
            } else {
                CatalogQuantity(product.id, name, quantity, strings, locked, adjust = adjust)
            }
        }
    }
}

@Composable
private fun CatalogPackDetails(id: String, name: String, label: String, strings: Resources) {
    var open by rememberSaveable(id) { mutableStateOf(false) }
    TextButton(
        onClick = { open = true },
        modifier = Modifier.fillMaxWidth().defaultMinSize(minHeight = 48.dp).testTag("pack-details-$id")
            .semantics { contentDescription = strings.getString(R.string.product_pack_details, name) },
        contentPadding = PaddingValues(horizontal = 6.dp, vertical = 8.dp),
    ) {
        Text(strings.getString(R.string.pack_details), color = Navy)
    }
    if (open) {
        AlertDialog(
            onDismissRequest = { open = false },
            title = { Text(strings.getString(R.string.pack_details)) },
            text = {
                Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(name, fontWeight = FontWeight.Bold)
                    Text(label)
                }
            },
            confirmButton = { TextButton(onClick = { open = false }) { Text(strings.getString(R.string.close)) } },
        )
    }
}

@Composable
internal fun CatalogQuantity(
    id: String, name: String, quantity: Int, strings: Resources, locked: Boolean, adjust: (Int) -> Unit,
    modifier: Modifier = Modifier, tagPrefix: String = "",
) {
    Row(
        modifier.fillMaxWidth().background(GoldWash, RoundedCornerShape(12.dp)),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        IconButton(onClick = { adjust(-1) }, enabled = !locked && quantity > 0,
            modifier = Modifier.size(48.dp).testTag("${tagPrefix}remove-$id")
                .semantics { contentDescription = strings.getString(R.string.remove_item, name) }) {
            Text("−", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold)
        }
        Text(quantity.toString(), Modifier.weight(1f).testTag("${tagPrefix}quantity-$id"),
            style = MaterialTheme.typography.labelLarge, fontWeight = FontWeight.Bold, textAlign = TextAlign.Center)
        IconButton(onClick = { adjust(1) }, enabled = !locked && quantity < 99,
            modifier = Modifier.size(48.dp).testTag("${tagPrefix}add-$id")
                .semantics { contentDescription = strings.getString(R.string.add_item, name) }) {
            Text("+", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold)
        }
    }
}

@Composable
internal fun CatalogBasketBar(status: String, label: String, subtotal: String, subtotalLabel: String, open: () -> Unit) {
    Surface(color = Cream) {
        Column(Modifier.fillMaxWidth().navigationBarsPadding(), horizontalAlignment = Alignment.CenterHorizontally) {
            HorizontalDivider(color = Border)
            Column(Modifier.widthIn(max = CatalogMaxWidth).fillMaxWidth().padding(horizontal = 18.dp, vertical = 7.dp),
                verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(status, style = MaterialTheme.typography.bodySmall, color = Muted)
                Surface(
                    onClick = open,
                    modifier = Modifier.fillMaxWidth().testTag("open-basket")
                        .semantics { contentDescription = "$label, $subtotalLabel $subtotal" },
                    color = Navy,
                    contentColor = Cream,
                    shape = RoundedCornerShape(14.dp),
                ) {
                    BoxWithConstraints(Modifier.fillMaxWidth().defaultMinSize(minHeight = 48.dp)
                        .padding(horizontal = 13.dp, vertical = 7.dp)) {
                        val stacked = maxWidth < 235.dp || LocalDensity.current.fontScale >= 1.55f
                        Row(horizontalArrangement = Arrangement.spacedBy(9.dp), verticalAlignment = Alignment.CenterVertically) {
                            Icon(painterResource(R.drawable.ic_catalog_basket), null, Modifier.size(23.dp), tint = Marigold)
                            if (stacked) {
                                Column(Modifier.weight(1f)) {
                                    Text(label, fontWeight = FontWeight.Bold)
                                    Text(subtotal, fontWeight = FontWeight.Bold)
                                }
                            } else {
                                Text(label, Modifier.weight(1f), fontWeight = FontWeight.Bold)
                                Text(subtotal, fontWeight = FontWeight.Bold)
                            }
                            Icon(painterResource(R.drawable.ic_catalog_chevron), null, Modifier.size(18.dp), tint = GoldWash)
                        }
                    }
                }
            }
        }
    }
}
