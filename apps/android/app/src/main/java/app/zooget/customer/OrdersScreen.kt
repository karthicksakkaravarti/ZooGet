package app.zooget.customer

import android.content.res.Resources
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.LifecycleResumeEffect
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import java.time.temporal.ChronoUnit
import java.util.Locale
import java.util.UUID
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch

private sealed interface OrderHistory {
    data object Loading : OrderHistory
    data object Unavailable : OrderHistory
    data class Ready(val orders: List<CustomerOrder>) : OrderHistory
}

private data class PilotOrderAction(val order: CustomerOrder, val submit: Boolean)

@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun OrdersScreen(
    store: StorefrontViewModel,
    language: Language,
    strings: Resources,
    close: () -> Unit,
) {
    var sample by remember { mutableStateOf(store.isPreview) }
    val owner = store.ordersOwner
    var selectedId by remember(sample, owner) { mutableStateOf<UUID?>(null) }
    var cancellationConfirmation by remember(sample, owner) { mutableStateOf<UUID?>(null) }
    var pilotAction by remember(sample, owner) { mutableStateOf<PilotOrderAction?>(null) }
    var pilotActionError by remember(sample, owner) { mutableStateOf<UUID?>(null) }
    var refresh by remember(sample, owner) { mutableIntStateOf(0) }
    var history by remember(sample, refresh, owner) {
        mutableStateOf<OrderHistory>(if (sample) OrderHistory.Ready(sampleOrders) else OrderHistory.Loading)
    }
    LaunchedEffect(sample, refresh, owner) {
        if (!sample) {
            history = try {
                OrderHistory.Ready(store.loadOrders())
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                OrderHistory.Unavailable
            }
        }
    }
    val selected = (history as? OrderHistory.Ready)?.orders?.find { it.id == selectedId }
    val checkFulfillment = !sample && store.orderAftercareEnabled
    var fulfillmentNotice by remember(owner, selectedId, checkFulfillment) { mutableStateOf<OrderFulfillmentNotice?>(null) }
    var checkingFulfillment by remember(owner, selectedId, checkFulfillment) { mutableStateOf(checkFulfillment) }
    var fulfillmentRefresh by remember { mutableIntStateOf(0) }
    LifecycleResumeEffect(Unit) {
        fulfillmentRefresh++
        onPauseOrDispose {}
    }
    LaunchedEffect(owner, selected?.id, selected?.status, refresh, fulfillmentRefresh, checkFulfillment) {
        if (!checkFulfillment || selected == null) return@LaunchedEffect
        checkingFulfillment = true
        try {
            store.loadOrderReceipt(selected.id)?.let { fulfillmentNotice = it.fulfillmentNotice }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            // The PIN endpoint still checks the current fulfillment status when requested.
        } finally {
            checkingFulfillment = false
        }
    }
    LaunchedEffect(pilotAction, owner) {
        val action = pilotAction ?: return@LaunchedEffect
        pilotActionError = null
        try {
            val refund = store.updatePilotCancellation(action.order, action.submit)
            (history as? OrderHistory.Ready)?.let { current ->
                history = current.copy(orders = current.orders.map { order ->
                    if (order.id == action.order.id) order.copy(
                        status = CustomerOrderStatus.Cancelled, fullRefundAmountPaise = null, pilotRefund = refund,
                    ) else order
                })
            }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            pilotActionError = action.order.id
            refresh++
        }
        pilotAction = null
    }
    val goBack: () -> Unit = {
        when {
            selectedId != null -> {
                cancellationConfirmation = null
                selectedId = null
            }
            sample && !store.isPreview -> sample = false
            else -> close()
        }
    }
    BackHandler(onBack = goBack)
    val backLabel = if (selectedId != null || (sample && !store.isPreview)) R.string.orders else R.string.back_to_shop
    val confirmationAmount = selected?.takeIf { it.id == cancellationConfirmation }?.fullRefundAmountPaise

    if (selected != null && confirmationAmount != null) {
        AlertDialog(
            onDismissRequest = { cancellationConfirmation = null },
            title = { Text(strings.getString(R.string.pilot_order_cancel)) },
            text = {
                Text(strings.getString(R.string.pilot_order_cancel_confirm, formatPrice(confirmationAmount, language)))
            },
            dismissButton = {
                TextButton(onClick = { cancellationConfirmation = null }) {
                    Text(strings.getString(R.string.pilot_order_keep))
                }
            },
            confirmButton = {
                TextButton(onClick = {
                    cancellationConfirmation = null
                    if (pilotAction == null) pilotAction = PilotOrderAction(selected, submit = true)
                }) { Text(strings.getString(R.string.pilot_order_cancel)) }
            },
        )
    }

    Scaffold(containerColor = Cream) { insets ->
        LazyColumn(
            modifier = Modifier.padding(insets),
            contentPadding = PaddingValues(horizontal = 20.dp, vertical = 16.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            item {
                Column(verticalArrangement = Arrangement.spacedBy(5.dp)) {
                    FlowRow(
                        Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.SpaceBetween,
                    ) {
                        TextButton(onClick = goBack) { Text(strings.getString(backLabel)) }
                        if (!sample && history != OrderHistory.Loading) {
                            TextButton(enabled = pilotAction == null, onClick = {
                                cancellationConfirmation = null
                                pilotActionError = null
                                refresh++
                            }) { Text(strings.getString(R.string.refresh_orders)) }
                        }
                    }
                    val title = when {
                        selected != null -> strings.getString(R.string.order_reference, selected.shortReference())
                        sample -> strings.getString(R.string.sample_tracking)
                        else -> strings.getString(R.string.orders)
                    }
                    Text(
                        title,
                        Modifier.semantics { heading() },
                        style = MaterialTheme.typography.headlineMedium,
                        fontWeight = FontWeight.ExtraBold,
                    )
                    if (sample) Text(strings.getString(R.string.sample_tracking_description), color = Muted)
                }
            }
            if (selected != null) {
                fulfillmentNotice?.let { notice ->
                    item { OrderFulfillmentNoticeBanner(notice, strings) }
                }
                item {
                    OrderProgress(selected, language, strings)
                }
                if (!sample && (selected.fullRefundAmountPaise != null || selected.pilotRefund != null ||
                        pilotActionError == selected.id)) {
                    item(key = "cancellation-${selected.id}-$owner") {
                        PilotOrderCancellationCard(
                            order = selected,
                            language = language,
                            strings = strings,
                            busy = pilotAction != null,
                            failed = pilotActionError == selected.id,
                            confirm = { if (pilotAction == null) cancellationConfirmation = selected.id },
                            updateRefund = { submit ->
                                if (pilotAction == null) pilotAction = PilotOrderAction(selected, submit)
                            },
                        )
                    }
                }
                if (selected.status == CustomerOrderStatus.OutForDelivery && !checkingFulfillment &&
                    fulfillmentNotice?.blocksDeliveryPin != true) {
                    item(key = "pin-${selected.id}-$owner-$refresh-$fulfillmentRefresh") {
                        DeliveryPinCard(strings, sample) {
                            if (sample) sampleDeliveryPin else store.loadDeliveryPin(selected)
                        }
                    }
                }
                item {
                    OrderItems(selected, language, strings)
                }
                if (!sample && store.orderAftercareEnabled) {
                    item(key = "aftercare-${selected.id}-$owner-${selected.pilotRefund?.status}") {
                        OrderAftercareCard(
                            orderId = selected.id,
                            language = language,
                            strings = strings,
                            pilot = store.pilotOrderAftercareEnabled,
                            load = { orderId ->
                                store.loadOrderReceipt(orderId).also { receipt ->
                                    if (receipt != null) fulfillmentNotice = receipt.fulfillmentNotice
                                }
                            },
                            openSupport = store::openOrderSupport,
                        )
                    }
                }
            } else {
                if (!sample && store.canTrySampleTracking) {
                    item {
                        Surface(
                            color = GoldWash,
                            shape = RoundedCornerShape(16.dp),
                            modifier = Modifier.fillMaxWidth(),
                        ) {
                            Column(
                                Modifier.padding(horizontal = 16.dp, vertical = 10.dp),
                                verticalArrangement = Arrangement.spacedBy(4.dp),
                            ) {
                                Text(strings.getString(R.string.sample_tracking_description), color = Navy)
                                TextButton(onClick = { sample = true }) {
                                    Text(strings.getString(R.string.try_sample_tracking), fontWeight = FontWeight.Bold)
                                }
                            }
                        }
                    }
                }
                when (val current = history) {
                    OrderHistory.Loading -> item {
                        Row(
                            Modifier.padding(vertical = 8.dp).semantics { liveRegion = LiveRegionMode.Polite },
                            horizontalArrangement = Arrangement.spacedBy(12.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
                            Text(strings.getString(R.string.orders_loading), color = Muted)
                        }
                    }
                    OrderHistory.Unavailable -> item {
                        Column {
                            HistoryMessage(strings.getString(R.string.orders_not_loaded), strings.getString(R.string.orders_try_again))
                            TextButton(onClick = { refresh++ }) { Text(strings.getString(R.string.try_again)) }
                        }
                    }
                    is OrderHistory.Ready -> {
                        if (current.orders.isEmpty()) {
                            item {
                                HistoryMessage(strings.getString(R.string.orders_empty), strings.getString(R.string.orders_empty_details))
                            }
                        } else {
                            items(current.orders, key = { it.id.toString() }) { order ->
                                OrderCard(order, language, strings) { selectedId = order.id }
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun PilotOrderCancellationCard(
    order: CustomerOrder,
    language: Language,
    strings: Resources,
    busy: Boolean,
    failed: Boolean,
    confirm: () -> Unit,
    updateRefund: (submit: Boolean) -> Unit,
) {
    Card(colors = CardDefaults.cardColors(containerColor = Color.White), shape = RoundedCornerShape(18.dp)) {
        Column(
            Modifier.fillMaxWidth().padding(17.dp).semantics { liveRegion = LiveRegionMode.Polite },
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            order.pilotRefund?.let { refund ->
                Text(
                    strings.getString(refund.status.messageId),
                    style = MaterialTheme.typography.titleMedium,
                    fontWeight = FontWeight.Bold,
                    modifier = Modifier.semantics { heading() },
                )
                Text(strings.getString(R.string.pilot_order_refund_amount, formatPrice(refund.amountPaise, language)))
                if (refund.status == PilotRefundStatus.Pending || refund.status == PilotRefundStatus.NeedsReview) {
                    TextButton(enabled = !busy, onClick = { updateRefund(false) }) {
                        Text(strings.getString(R.string.pilot_order_refund_check))
                    }
                }
                if (refund.status == PilotRefundStatus.Pending) {
                    TextButton(enabled = !busy, onClick = { updateRefund(true) }) {
                        Text(strings.getString(R.string.pilot_order_refund_retry))
                    }
                }
            }
            if (order.fullRefundAmountPaise != null) {
                TextButton(enabled = !busy, onClick = confirm) {
                    Text(strings.getString(R.string.pilot_order_cancel))
                }
            }
            if (busy) Text(strings.getString(R.string.pilot_order_update_pending), color = Muted)
            if (failed) Text(strings.getString(R.string.pilot_order_update_unconfirmed), color = Muted)
        }
    }
}

@Composable
private fun HistoryMessage(title: String, details: String) {
    Card(colors = CardDefaults.cardColors(containerColor = Color.White)) {
        Column(
            Modifier.fillMaxWidth().padding(18.dp).semantics { liveRegion = LiveRegionMode.Polite },
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Text(title, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold)
            Text(details, color = Muted)
        }
    }
}

@Composable
private fun OrderCard(order: CustomerOrder, language: Language, strings: Resources, open: () -> Unit) {
    Card(
        onClick = open,
        modifier = Modifier.fillMaxWidth(),
        shape = RoundedCornerShape(18.dp),
        colors = CardDefaults.cardColors(containerColor = Color.White),
    ) {
        Column(Modifier.padding(17.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Text(
                strings.getString(order.status.messageId),
                color = Navy,
                fontWeight = FontWeight.Bold,
                modifier = Modifier.background(GoldWash, RoundedCornerShape(9.dp)).padding(horizontal = 10.dp, vertical = 5.dp),
            )
            Text(
                strings.getString(R.string.order_reference, order.shortReference()),
                style = MaterialTheme.typography.titleLarge,
                fontWeight = FontWeight.Bold,
            )
            Text(order.formattedDate(language), color = Muted, style = MaterialTheme.typography.bodyMedium)
            order.deliveryAddress?.let { OrderDestination(it, strings) }
            Text(
                formatPrice(order.subtotalPaise, language),
                fontWeight = FontWeight.Bold,
                style = MaterialTheme.typography.titleMedium,
            )
        }
    }
}

@Composable
private fun OrderProgress(order: CustomerOrder, language: Language, strings: Resources) {
    Card(
        colors = CardDefaults.cardColors(containerColor = Color.White),
        shape = RoundedCornerShape(18.dp),
    ) {
        Column(Modifier.fillMaxWidth().padding(17.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Text(order.formattedDate(language), color = Muted)
            Text(
                strings.getString(R.string.order_progress),
                style = MaterialTheme.typography.titleLarge,
                fontWeight = FontWeight.Bold,
                modifier = Modifier.semantics { heading() },
            )
            val steps = if (order.status == CustomerOrderStatus.Cancelled) listOf(order.status)
                else CustomerOrderStatus.entries.filterNot { it == CustomerOrderStatus.Cancelled }
            for (step in steps) {
                val current = step == order.status
                val label = strings.getString(step.messageId)
                val spoken = when {
                    current -> strings.getString(R.string.order_progress_current, label)
                    step.ordinal < order.status.ordinal -> strings.getString(R.string.order_progress_completed, label)
                    else -> label
                }
                Row(
                    Modifier.fillMaxWidth().clearAndSetSemantics { contentDescription = spoken },
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    val color = when {
                        current -> Marigold
                        step.ordinal < order.status.ordinal -> Navy
                        else -> Color.Transparent
                    }
                    Box(Modifier.size(13.dp).background(color, CircleShape).border(1.dp, if (color == Color.Transparent) Muted else color, CircleShape))
                    Text(
                        label,
                        color = if (step.ordinal <= order.status.ordinal) Navy else Muted,
                        fontWeight = if (current) FontWeight.Bold else FontWeight.Normal,
                        modifier = if (current) Modifier.background(GoldWash, RoundedCornerShape(8.dp)).padding(horizontal = 8.dp, vertical = 4.dp) else Modifier,
                    )
                }
            }
            order.deliveryAddress?.let { address ->
                HorizontalDivider(color = Border)
                OrderDestination(address, strings)
            }
        }
    }
}

@Composable
private fun OrderDestination(address: DeliveryAddressDetails, strings: Resources) {
    Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
        Text(
            strings.getString(R.string.order_delivery_address),
            style = MaterialTheme.typography.titleSmall,
            fontWeight = FontWeight.Bold,
        )
        Text(address.addressLine, style = MaterialTheme.typography.bodyMedium)
        Text(
            strings.getString(R.string.order_delivery_landmark, address.landmark),
            color = Muted,
            style = MaterialTheme.typography.bodyMedium,
        )
    }
}

private sealed interface DeliveryPin {
    data object Hidden : DeliveryPin
    data object Loading : DeliveryPin
    data object Unavailable : DeliveryPin
    data object Failed : DeliveryPin
    data class Shown(val value: String) : DeliveryPin
}

@Composable
private fun DeliveryPinCard(strings: Resources, sample: Boolean, loadPin: suspend () -> String?) {
    var pin by remember { mutableStateOf<DeliveryPin>(DeliveryPin.Hidden) }
    var pinRequest by remember { mutableStateOf<Job?>(null) }
    val scope = rememberCoroutineScope()
    val hidePin = {
        pinRequest?.cancel()
        pinRequest = null
        pin = DeliveryPin.Hidden
    }
    LifecycleResumeEffect(Unit) {
        onPauseOrDispose { hidePin() }
    }
    Card(
        colors = CardDefaults.cardColors(containerColor = Navy, contentColor = Cream),
        shape = RoundedCornerShape(18.dp),
    ) {
        Column(
            Modifier.fillMaxWidth().padding(17.dp).semantics { liveRegion = LiveRegionMode.Polite },
            verticalArrangement = Arrangement.spacedBy(9.dp),
        ) {
            Text(
                strings.getString(R.string.delivery_pin),
                style = MaterialTheme.typography.titleLarge,
                fontWeight = FontWeight.Bold,
                modifier = Modifier.semantics { heading() },
            )
            when (val result = pin) {
                DeliveryPin.Loading -> Text(strings.getString(R.string.delivery_pin_loading))
                DeliveryPin.Unavailable -> Text(strings.getString(R.string.delivery_pin_unavailable))
                DeliveryPin.Failed -> Text(strings.getString(R.string.delivery_pin_failed))
                is DeliveryPin.Shown -> {
                    Text(
                        result.value,
                        Modifier.clearAndSetSemantics { contentDescription = result.value.toList().joinToString(" ") },
                        color = Marigold,
                        style = MaterialTheme.typography.headlineMedium,
                        fontFamily = FontFamily.Monospace,
                        fontWeight = FontWeight.Bold,
                    )
                    Text(strings.getString(if (sample) R.string.sample_pin_note else R.string.delivery_pin_note))
                }
                DeliveryPin.Hidden -> Text(strings.getString(if (sample) R.string.sample_pin_note else R.string.delivery_pin_note))
            }
            if (pin != DeliveryPin.Loading && pin != DeliveryPin.Unavailable) {
                val visible = pin is DeliveryPin.Shown
                Button(
                    onClick = {
                        if (visible) {
                            hidePin()
                        } else {
                            pin = DeliveryPin.Loading
                            pinRequest = scope.launch {
                                pin = try {
                                    loadPin()?.let { DeliveryPin.Shown(it) } ?: DeliveryPin.Unavailable
                                } catch (cancelled: CancellationException) {
                                    throw cancelled
                                } catch (_: Exception) {
                                    DeliveryPin.Failed
                                }
                            }
                        }
                    },
                    colors = ButtonDefaults.buttonColors(containerColor = Marigold, contentColor = Navy),
                ) {
                    Text(strings.getString(if (visible) R.string.hide_delivery_pin else R.string.show_delivery_pin))
                }
            }
        }
    }
}

@Composable
private fun OrderItems(order: CustomerOrder, language: Language, strings: Resources) {
    Card(colors = CardDefaults.cardColors(containerColor = Color.White), shape = RoundedCornerShape(18.dp)) {
        Column(Modifier.fillMaxWidth().padding(17.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Text(
                strings.getString(R.string.order_items),
                style = MaterialTheme.typography.titleLarge,
                fontWeight = FontWeight.Bold,
                modifier = Modifier.semantics { heading() },
            )
            for (item in order.items) {
                Row(
                    Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(16.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                        Text(item.name(language), fontWeight = FontWeight.SemiBold)
                        Text(
                            strings.getString(R.string.hold_line, formatPrice(item.unitPricePaise.toLong(), language), item.quantity),
                            color = Muted,
                            style = MaterialTheme.typography.bodySmall,
                        )
                    }
                    Text(formatPrice(item.totalPaise, language), fontWeight = FontWeight.SemiBold)
                }
            }
            HorizontalDivider(color = Border)
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(16.dp)) {
                Text(strings.getString(R.string.order_subtotal), Modifier.weight(1f), fontWeight = FontWeight.Bold)
                Text(formatPrice(order.subtotalPaise, language), fontWeight = FontWeight.Bold)
            }
        }
    }
}

private fun CustomerOrder.formattedDate(language: Language): String =
    DateTimeFormatter.ofLocalizedDate(FormatStyle.MEDIUM)
        .withLocale(language.locale)
        .withZone(ZoneId.systemDefault())
        .format(createdAt)

internal fun CustomerOrder.shortReference(): String = id.toString().take(8).uppercase(Locale.ROOT)

private const val sampleDeliveryPin = "041592"

private fun sampleLine(productId: String, quantity: Int): ReservationLine {
    val product = sampleCatalog.first { it.id == productId }
    return ReservationLine(product.id, product.nameEn, product.nameTa, quantity, product.pricePaise)
}

private val sampleOrders: List<CustomerOrder> by lazy {
    val matchingLines = listOf(
        listOf(sampleLine("ponni-rice", 1), sampleLine("tomatoes", 2)),
        listOf(sampleLine("toor-dal", 2)),
    )
    matchingLines.mapIndexed { index, items ->
        CustomerOrder(
            id = UUID.fromString("00000000-0000-4000-8000-00000000104${2 - index}"),
            status = if (index == 0) CustomerOrderStatus.OutForDelivery else CustomerOrderStatus.Delivered,
            subtotalPaise = items.sumOf(ReservationLine::totalPaise),
            createdAt = Instant.now().minus(index.toLong(), ChronoUnit.DAYS),
            items = items,
        )
    }
}
