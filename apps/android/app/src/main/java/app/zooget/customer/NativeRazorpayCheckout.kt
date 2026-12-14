package app.zooget.customer

import android.app.Activity
import android.content.Context
import com.razorpay.Checkout as RazorpayCheckout
import com.razorpay.PaymentData
import java.net.URI
import java.time.Duration
import java.time.Instant
import org.json.JSONObject

internal object NativeRazorpayCheckout {
    private val testEnabled = runCatching {
        razorpayTestPaymentAllowed(
            URI(BuildConfig.SUPABASE_URL),
            BuildConfig.SUPABASE_PUBLISHABLE_KEY,
            BuildConfig.ENABLE_DELIVERY_ADDRESS,
            BuildConfig.ENABLE_STAGING_RAZORPAY_CHECKOUT,
        )
    }.getOrDefault(false)
    private val pilotEnabled = runCatching {
        pilotRazorpayPaymentAllowed(
            URI(BuildConfig.SUPABASE_URL),
            BuildConfig.PILOT_QUOTE_SUPABASE_URL,
            BuildConfig.SUPABASE_PUBLISHABLE_KEY,
            BuildConfig.ENABLE_RAZORPAY_PILOT_CHECKOUT,
        )
    }.getOrDefault(false)

    fun open(
        activity: Activity,
        presentation: RazorpayPaymentPresentation,
        language: Language = Language.English,
    ): Boolean {
        val gateway = presentation.gateway
        val remaining = Duration.between(Instant.now(), presentation.expiresAt)
        val available = when (gateway.mode) {
            RazorpayPaymentMode.Test -> testEnabled
            RazorpayPaymentMode.Pilot -> pilotEnabled
        }
        if (!available || !gateway.isValid() || remaining.isNegative || remaining.isZero) {
            return false
        }
        if (presentation.amountPaise < 100) return false
        if (activity.isFinishing || activity.isDestroyed) return false

        return runCatching {
            val options = JSONObject()
                .put("name", "ZooGet")
                .put("description", if (gateway.mode == RazorpayPaymentMode.Test) "ZooGet Test Mode" else "ZooGet")
                .put("currency", "INR")
                .put("amount", presentation.amountPaise)
                .put("order_id", gateway.orderId)
                .put("timeout", remaining.seconds.coerceIn(1, 600))
                .put("theme", JSONObject().put("color", "#0B2245"))
                .put("config", JSONObject().put(
                    "display",
                    JSONObject().put("language", if (language == Language.Tamil) "tam" else "en"),
                ))
            RazorpayCheckout().apply {
                setKeyID(gateway.keyId)
                setImage(R.drawable.zooget_mark)
                open(activity, options)
            }
        }.isSuccess
    }

    fun receiptFrom(callbackPaymentId: String?, data: PaymentData?): RazorpayPaymentReceipt? {
        if ((!testEnabled && !pilotEnabled) || data == null) return null
        val orderId = data.orderId ?: return null
        val paymentId = data.paymentId ?: callbackPaymentId ?: return null
        val signature = data.signature ?: return null
        if (callbackPaymentId != null && callbackPaymentId != paymentId) return null
        return RazorpayPaymentReceipt(orderId, paymentId, signature).takeIf(RazorpayPaymentReceipt::isValid)
    }

    fun clearUserData(context: Context) {
        if (testEnabled || pilotEnabled) runCatching { RazorpayCheckout.clearUserData(context.applicationContext) }
    }
}
