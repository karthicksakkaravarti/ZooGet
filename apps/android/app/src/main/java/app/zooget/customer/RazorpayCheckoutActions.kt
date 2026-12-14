package app.zooget.customer

import android.content.res.Resources
import androidx.compose.material3.Button
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.key

@Composable
internal fun RazorpayCheckoutActions(store: StorefrontViewModel, strings: Resources, openOrders: () -> Unit) {
    CheckoutNotice(strings, R.string.razorpay_test_no_charge)
    val state = store.razorpayState
    when (state) {
        RazorpayCheckoutState.Idle -> {
            val held = store.checkoutState as? CheckoutState.Held
            if (held != null && held.reservation.subtotalPaise < 100) {
                CheckoutNotice(strings, R.string.razorpay_test_minimum)
            }
        }
        RazorpayCheckoutState.Working, is RazorpayCheckoutState.Presenting ->
            CheckoutNotice(strings, R.string.razorpay_test_working)
        is RazorpayCheckoutState.Pending -> CheckoutNotice(strings, state.message ?: R.string.razorpay_test_recover)
        is RazorpayCheckoutState.Failed -> CheckoutNotice(strings, state.message)
        is RazorpayCheckoutState.Confirmed -> CheckoutNotice(
            strings, R.string.razorpay_test_confirmed, state.orderId.toString().take(8).uppercase(),
        )
        RazorpayCheckoutState.ExpiredUnpaid -> CheckoutNotice(strings, R.string.razorpay_test_expired)
        RazorpayCheckoutState.RefundRequired -> CheckoutNotice(strings, R.string.razorpay_test_refund_required)
    }
    if (store.canStartRazorpayCheckout) {
        Button(onClick = store::startRazorpayCheckout) {
            Text(strings.getString(if (store.razorpayRecoveryPending) R.string.razorpay_test_resume else R.string.razorpay_test_pay))
        }
    }
    if (store.canCheckRazorpayStatus) {
        TextButton(onClick = store::checkRazorpayStatus) { Text(strings.getString(R.string.razorpay_test_status)) }
    }
    if (state == RazorpayCheckoutState.ExpiredUnpaid) {
        Button(onClick = store::abandonExpiredRazorpay) { Text(strings.getString(R.string.razorpay_test_return)) }
    }
    if (store.razorpayRecoveryPending || state is RazorpayCheckoutState.Confirmed || state == RazorpayCheckoutState.RefundRequired) {
        TextButton(onClick = openOrders) { Text(strings.getString(R.string.razorpay_test_orders)) }
    }
}

@Composable
internal fun PreviousPilotPaymentActions(store: StorefrontViewModel, strings: Resources, openOrders: () -> Unit) {
    for (payment in store.previousPilotPayments) key(payment.id) {
        HorizontalDivider()
        CheckoutNotice(strings, R.string.pilot_payment_previous, payment.id.toString().take(8).uppercase())
        CheckoutNotice(strings, R.string.pilot_payment_saved_total, formatPrice(payment.attempt.amountPaise, store.language))
        when (val state = payment.state) {
            is RazorpayCheckoutState.Confirmed -> {
                CheckoutNotice(strings, R.string.pilot_payment_confirmed, state.orderId.toString().take(8).uppercase())
                TextButton(onClick = openOrders) { Text(strings.getString(R.string.razorpay_test_orders)) }
            }
            RazorpayCheckoutState.RefundRequired -> CheckoutNotice(strings, R.string.pilot_payment_refund_required)
            RazorpayCheckoutState.ExpiredUnpaid -> CheckoutNotice(strings, R.string.pilot_payment_expired_without_binding)
            RazorpayCheckoutState.Working -> CheckoutNotice(strings, R.string.razorpay_test_working)
            else -> {
                val message = (state as? RazorpayCheckoutState.Pending)?.message
                CheckoutNotice(strings, message ?: R.string.pilot_payment_previous_pending)
                TextButton(
                    onClick = { store.checkPreviousPilotPayment(payment.id) },
                    enabled = store.canCheckPreviousPilotPayment,
                ) { Text(strings.getString(R.string.razorpay_test_status)) }
            }
        }
    }
}

@Composable
internal fun PilotRazorpayCheckoutActions(store: StorefrontViewModel, strings: Resources, openOrders: () -> Unit) {
    val state = store.razorpayState
    store.pilotPendingPayable?.let { amount ->
        CheckoutNotice(strings, R.string.pilot_payment_saved_total, formatPrice(amount, store.language))
    }
    when (state) {
        RazorpayCheckoutState.Idle -> Unit
        RazorpayCheckoutState.Working, is RazorpayCheckoutState.Presenting -> CheckoutNotice(strings, R.string.razorpay_test_working)
        is RazorpayCheckoutState.Pending -> CheckoutNotice(strings, state.message ?: R.string.pilot_payment_recover)
        is RazorpayCheckoutState.Failed -> CheckoutNotice(strings, state.message)
        is RazorpayCheckoutState.Confirmed -> CheckoutNotice(
            strings, R.string.pilot_payment_confirmed, state.orderId.toString().take(8).uppercase(),
        )
        RazorpayCheckoutState.ExpiredUnpaid -> CheckoutNotice(strings, R.string.pilot_payment_expired_without_binding)
        RazorpayCheckoutState.RefundRequired -> CheckoutNotice(strings, R.string.pilot_payment_refund_required)
    }
    if (store.canStartRazorpayCheckout) {
        val payable = store.pilotQuoteReview.quote?.payablePaise
        val label = when {
            store.razorpayRecoveryPending -> strings.getString(R.string.pilot_payment_resume)
            payable != null -> strings.getString(R.string.pilot_payment_pay, formatPrice(payable, store.language))
            else -> null
        }
        if (label != null) Button(onClick = store::startRazorpayCheckout) { Text(label) }
    }
    if (store.canCheckRazorpayStatus) {
        TextButton(onClick = store::checkRazorpayStatus) { Text(strings.getString(R.string.razorpay_test_status)) }
    }
    if (state is RazorpayCheckoutState.Confirmed || state == RazorpayCheckoutState.RefundRequired) {
        TextButton(onClick = openOrders) { Text(strings.getString(R.string.razorpay_test_orders)) }
    }
}
