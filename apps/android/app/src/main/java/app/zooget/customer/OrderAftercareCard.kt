package app.zooget.customer

import android.content.res.Resources
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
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
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import java.util.Locale
import java.util.UUID
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

private sealed interface ReceiptDisplay {
    data object Loading : ReceiptDisplay
    data object Unavailable : ReceiptDisplay
    data object Failed : ReceiptDisplay
    data class Ready(val receipt: OrderReceipt) : ReceiptDisplay
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun OrderAftercareCard(
    orderId: UUID,
    language: Language,
    strings: Resources,
    pilot: Boolean,
    load: suspend (UUID) -> OrderReceipt?,
    openSupport: suspend (OrderSupportRequest) -> OrderSupportTicket,
) {
    var shown by remember(orderId) { mutableStateOf(false) }
    var revision by remember(orderId) { mutableIntStateOf(0) }
    var display by remember(orderId) { mutableStateOf<ReceiptDisplay>(ReceiptDisplay.Loading) }
    var selected by remember(orderId) { mutableStateOf<OrderSupportCategory?>(null) }
    var pending by remember(orderId) { mutableStateOf<OrderSupportRequest?>(null) }
    var submitting by remember(orderId) { mutableStateOf(false) }
    var feedback by remember(orderId) { mutableStateOf<Int?>(null) }
    val scope = rememberCoroutineScope()

    LaunchedEffect(orderId, shown, revision) {
        if (!shown) return@LaunchedEffect
        display = ReceiptDisplay.Loading
        display = try {
            val receipt = load(orderId)
            if (receipt?.tickets?.any { it.category == pending?.category && it.status == OrderSupportStatus.Open } == true) {
                pending = null
                selected = null
                feedback = null
            }
            receipt?.let(ReceiptDisplay::Ready) ?: ReceiptDisplay.Unavailable
        } catch (error: CancellationException) {
            throw error
        } catch (_: Exception) {
            ReceiptDisplay.Failed
        }
    }

    Card(colors = CardDefaults.cardColors(containerColor = Color.White), shape = RoundedCornerShape(18.dp)) {
        Column(Modifier.fillMaxWidth().padding(17.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Text(
                strings.getString(if (pilot) R.string.order_aftercare_paid else R.string.order_aftercare),
                style = MaterialTheme.typography.titleLarge,
                fontWeight = FontWeight.Bold,
                modifier = Modifier.semantics { heading() },
            )
            if (!shown) {
                TextButton(onClick = { shown = true }) { Text(strings.getString(R.string.order_aftercare_view)) }
                return@Column
            }
            val live = Modifier.semantics { liveRegion = LiveRegionMode.Polite }
            when (val result = display) {
                ReceiptDisplay.Loading -> Text(strings.getString(R.string.order_receipt_loading), live, color = Muted)
                ReceiptDisplay.Unavailable -> Text(
                    strings.getString(if (pilot) R.string.order_receipt_paid_unavailable else R.string.order_receipt_unavailable),
                    live, color = Muted,
                )
                ReceiptDisplay.Failed -> {
                    Text(strings.getString(R.string.order_receipt_failed), live, color = MaterialTheme.colorScheme.error)
                    TextButton(onClick = { revision++ }) { Text(strings.getString(R.string.try_again)) }
                }
                is ReceiptDisplay.Ready -> {
                    val receipt = result.receipt
                    val dateFormat = remember(language) {
                        DateTimeFormatter.ofLocalizedDate(FormatStyle.MEDIUM).withLocale(language.locale)
                            .withZone(ZoneId.of("Asia/Kolkata"))
                    }
                    Text(strings.getString(receipt.kind.messageId), fontWeight = FontWeight.SemiBold)
                    Text(strings.getString(R.string.order_reference, receipt.order.shortReference()), color = Muted)
                    Text(dateFormat.format(receipt.order.createdAt), color = Muted)
                    receipt.fulfillmentNotice?.let { notice ->
                        Text(
                            strings.getString(notice.messageId),
                            live.fillMaxWidth().background(Marigold.copy(alpha = 0.18f), RoundedCornerShape(10.dp))
                                .padding(10.dp),
                            color = Navy,
                            fontWeight = FontWeight.SemiBold,
                        )
                    }
                    val paidAmounts = receipt.pilotAmounts
                    if (paidAmounts != null) {
                        ReceiptAmount(strings.getString(R.string.order_subtotal), formatPrice(receipt.order.subtotalPaise, language))
                        ReceiptAmount(strings.getString(R.string.pilot_quote_delivery), formatPrice(paidAmounts.deliveryFeePaise, language))
                        ReceiptAmount(strings.getString(R.string.pilot_quote_tax_included), formatPrice(paidAmounts.includedTaxPaise, language))
                        ReceiptAmount(strings.getString(R.string.pilot_quote_tax_additional), formatPrice(paidAmounts.additionalTaxPaise, language))
                        ReceiptAmount(strings.getString(R.string.order_receipt_paid_total), formatPrice(paidAmounts.paidTotalPaise, language))
                    } else {
                        ReceiptAmount(strings.getString(R.string.order_receipt_total), formatPrice(receipt.order.subtotalPaise, language))
                        ReceiptAmount(strings.getString(R.string.order_receipt_charge), formatPrice(0, language))
                    }
                    val refunds = if (paidAmounts != null) listOf(
                        R.string.pilot_order_refund_processed to receipt.processedRefundPaise,
                        R.string.pilot_order_refund_pending to receipt.pendingRefundPaise,
                        R.string.pilot_order_refund_failed to receipt.failedRefundPaise,
                        R.string.pilot_order_refund_review to receipt.reviewRefundPaise,
                    ) else listOf(
                        R.string.order_receipt_processed to receipt.processedRefundPaise,
                        R.string.order_receipt_pending to receipt.pendingRefundPaise,
                        R.string.order_receipt_refund_failed to receipt.failedRefundPaise,
                    )
                    for ((label, amount) in refunds) {
                        if (amount > 0) ReceiptAmount(strings.getString(label), formatPrice(amount, language))
                    }
                    HorizontalDivider(color = Border)
                    Text(
                        strings.getString(R.string.order_support),
                        style = MaterialTheme.typography.titleMedium,
                        fontWeight = FontWeight.Bold,
                        modifier = Modifier.semantics { heading() },
                    )
                    for (ticket in receipt.tickets) {
                        Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                            Text(strings.getString(R.string.order_support_reference, ticket.id.toString().take(8).uppercase(Locale.ROOT)), fontWeight = FontWeight.SemiBold)
                            Text(strings.getString(ticket.category.messageId), color = Muted)
                            Text(strings.getString(ticket.status.messageId))
                        }
                    }
                    val available = OrderSupportCategory.entries.filter { option ->
                        receipt.tickets.none { it.category == option && it.status == OrderSupportStatus.Open }
                    }
                    if (available.isNotEmpty()) {
                        Text(strings.getString(R.string.order_support_choose_issue), color = Muted)
                        FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            for (option in available) {
                                FilterChip(
                                    selected = selected == option,
                                    enabled = !submitting && (pending == null || pending?.category == option),
                                    onClick = { selected = option; feedback = null },
                                    label = { Text(strings.getString(option.messageId)) },
                                )
                            }
                        }
                        Button(
                            enabled = !submitting && selected in available,
                            onClick = {
                                val category = selected ?: return@Button
                                if (submitting || category !in available) return@Button
                                val request = pending ?: OrderSupportRequest(orderId, category)
                                pending = request
                                feedback = null
                                submitting = true
                                scope.launch {
                                    try {
                                        val ticket = openSupport(request)
                                        display = ReceiptDisplay.Ready(receipt.copy(
                                            tickets = listOf(ticket) + receipt.tickets.filterNot { it.id == ticket.id },
                                        ))
                                        pending = null
                                        selected = null
                                        feedback = R.string.order_support_submitted
                                    } catch (error: CancellationException) {
                                        throw error
                                    } catch (error: OrderSupportRejected) {
                                        pending = null
                                        feedback = error.failure.messageId
                                        if (error.failure == OrderSupportFailure.TicketAlreadyOpen) revision++
                                    } catch (_: Exception) {
                                        feedback = R.string.order_support_retry
                                    } finally {
                                        submitting = false
                                    }
                                }
                            },
                            colors = ButtonDefaults.buttonColors(containerColor = Marigold, contentColor = Navy),
                        ) {
                            Text(strings.getString(when {
                                submitting -> R.string.order_support_submitting
                                pending != null -> R.string.try_again
                                else -> R.string.order_support_submit
                            }))
                        }
                    }
                    feedback?.let { Text(strings.getString(it), live, color = if (it == R.string.order_support_submitted) Navy else MaterialTheme.colorScheme.error) }
                    TextButton(enabled = !submitting, onClick = { revision++ }) { Text(strings.getString(R.string.refresh_orders)) }
                }
            }
        }
    }
}

@Composable
private fun ReceiptAmount(label: String, amount: String) {
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        Text(label, Modifier.weight(1f), color = Muted)
        Text(amount, fontWeight = FontWeight.SemiBold)
    }
}
