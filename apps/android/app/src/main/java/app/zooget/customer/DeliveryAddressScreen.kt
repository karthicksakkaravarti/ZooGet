package app.zooget.customer

import android.content.res.Resources
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.unit.dp

@Composable
internal fun DeliveryAddressSection(
    strings: Resources,
    address: DeliveryAddressDetails?,
    locationMessage: Int?,
    locationVerified: Boolean,
    checking: Boolean,
    locked: Boolean,
    onCheckLocation: () -> Unit,
    onConfirm: (DeliveryAddressDetails) -> Unit,
    held: Boolean = false,
) {
    var editorOpen by remember(locationVerified, locked) { mutableStateOf(false) }
    Card(
        colors = CardDefaults.cardColors(containerColor = GoldWash),
        shape = RoundedCornerShape(18.dp),
    ) {
        Column(Modifier.fillMaxWidth().padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(
                strings.getString(R.string.delivery_address_title),
                modifier = Modifier.semantics { heading() },
                style = MaterialTheme.typography.titleMedium,
                fontWeight = FontWeight.Bold,
            )
            if (address != null) {
                Text(address.addressLine, fontWeight = FontWeight.SemiBold)
                Text(strings.getString(R.string.delivery_address_landmark_value, address.landmark), color = Muted)
            }
            if (held) {
                if (address != null) Text(strings.getString(R.string.delivery_address_held), color = Muted)
            } else {
                val status = when {
                    checking -> R.string.location_checking
                    locationVerified -> R.string.delivery_address_location_verified
                    else -> locationMessage ?: R.string.delivery_address_location_hint
                }
                Text(
                    strings.getString(status),
                    modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite },
                    color = Muted,
                )
                if (locationVerified && !checking) {
                    Button(
                        onClick = { editorOpen = true },
                        enabled = !locked,
                        modifier = Modifier.fillMaxWidth(),
                    ) {
                        val action = if (address == null) R.string.delivery_address_add else R.string.delivery_address_edit
                        Text(strings.getString(action))
                    }
                }
                OutlinedButton(
                    onClick = onCheckLocation,
                    enabled = !locked && !checking,
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    val action = if (locationVerified) R.string.delivery_address_check_again else R.string.delivery_address_use_current
                    Text(strings.getString(action))
                }
            }
        }
    }
    if (editorOpen && locationVerified && !checking && !locked) {
        DeliveryAddressDialog(strings, address, dismiss = { editorOpen = false }) {
            onConfirm(it)
            editorOpen = false
        }
    }
}

@Composable
private fun DeliveryAddressDialog(
    strings: Resources,
    address: DeliveryAddressDetails?,
    dismiss: () -> Unit,
    confirm: (DeliveryAddressDetails) -> Unit,
) {
    var street by remember(address) { mutableStateOf(address?.addressLine.orEmpty()) }
    var landmark by remember(address) { mutableStateOf(address?.landmark.orEmpty()) }
    val candidate = DeliveryAddressDetails.validated(street, landmark)
    AlertDialog(
        onDismissRequest = dismiss,
        title = { Text(strings.getString(R.string.delivery_address_title)) },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                OutlinedTextField(
                    value = street,
                    onValueChange = { if (it.codePointCount(0, it.length) <= 160) street = it },
                    label = { Text(strings.getString(R.string.delivery_address_street)) },
                    modifier = Modifier.fillMaxWidth(),
                    keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Words, imeAction = ImeAction.Next),
                    singleLine = true,
                )
                OutlinedTextField(
                    value = landmark,
                    onValueChange = { if (it.codePointCount(0, it.length) <= 120) landmark = it },
                    label = { Text(strings.getString(R.string.delivery_address_landmark)) },
                    modifier = Modifier.fillMaxWidth(),
                    keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Words, imeAction = ImeAction.Done),
                    singleLine = true,
                )
                if (street.isNotBlank() && landmark.isNotBlank() && candidate == null) {
                    Text(strings.getString(R.string.delivery_address_invalid), color = MaterialTheme.colorScheme.error)
                }
            }
        },
        confirmButton = {
            TextButton(enabled = candidate != null, onClick = { candidate?.let(confirm) }) {
                Text(strings.getString(R.string.delivery_address_confirm))
            }
        },
        dismissButton = { TextButton(onClick = dismiss) { Text(strings.getString(R.string.close)) } },
    )
}

@Composable
internal fun SandboxOrderActions(
    strings: Resources,
    submitting: Boolean,
    canSubmit: Boolean,
    retry: Boolean,
    orderReference: String?,
    message: Int?,
    onPlace: () -> Unit,
    onViewOrders: () -> Unit,
) {
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text(strings.getString(R.string.sandbox_order_no_charge), color = Muted)
        if (orderReference != null) {
            Text(
                strings.getString(R.string.sandbox_order_confirmed, orderReference),
                modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite },
                fontWeight = FontWeight.Bold,
            )
            Button(onClick = onViewOrders, modifier = Modifier.fillMaxWidth()) {
                Text(strings.getString(R.string.sandbox_order_view))
            }
        } else {
            val notice = message ?: R.string.sandbox_order_unconfirmed.takeIf { retry }
            if (notice != null) {
                Text(strings.getString(notice), Modifier.semantics { liveRegion = LiveRegionMode.Polite }, color = Muted)
            }
            if (canSubmit || submitting || retry) {
                Button(
                    onClick = onPlace,
                    enabled = canSubmit && !submitting,
                    modifier = Modifier.fillMaxWidth().semantics { liveRegion = LiveRegionMode.Polite },
                    colors = ButtonDefaults.buttonColors(containerColor = Marigold, contentColor = Navy),
                ) {
                    val action = when {
                        submitting -> R.string.sandbox_order_submitting
                        retry -> R.string.sandbox_order_retry
                        else -> R.string.sandbox_order_place
                    }
                    Text(strings.getString(action))
                }
            }
            if (retry && !submitting) {
                TextButton(onClick = onViewOrders, modifier = Modifier.fillMaxWidth()) {
                    Text(strings.getString(R.string.sandbox_order_view))
                }
            }
        }
    }
}
