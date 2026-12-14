package app.zooget.customer

import android.content.res.Resources
import androidx.compose.material3.Button
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable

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
