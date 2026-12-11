package app.zooget.customer

import android.content.res.Resources
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun AccountSheet(account: PhoneAccount, strings: Resources, onClose: () -> Unit) {
    val state = account.state
    val challenge = state.challenge
    var phone by remember { mutableStateOf("") }
    var code by remember(challenge) { mutableStateOf("") }
    var useEmail by remember { mutableStateOf(false) }
    val title = if (state.identifier != null || state.needsRestore) R.string.auth_account else R.string.auth_signin

    ModalBottomSheet(
        onDismissRequest = onClose,
        containerColor = MaterialTheme.colorScheme.background,
    ) {
        Column(
            Modifier.fillMaxWidth().imePadding().verticalScroll(rememberScrollState()).padding(20.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Row(
                Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    strings.getString(title),
                    Modifier.weight(1f).semantics { heading() },
                    style = MaterialTheme.typography.titleLarge,
                    fontWeight = FontWeight.Bold,
                )
                TextButton(onClick = onClose) {
                    Text(strings.getString(R.string.close))
                }
            }
            when {
                state.identifier != null -> {
                    Text(strings.getString(R.string.auth_signed_in, state.identifier))
                    AccountAction(strings, R.string.auth_signout, state.busy, account::signOut)
                }
                state.needsRestore -> {
                    AccountAction(strings, R.string.try_again, state.busy, account::restore)
                    TextButton(onClick = account::signOut, enabled = !state.busy) {
                        Text(strings.getString(R.string.auth_signout))
                    }
                }
                challenge != null -> {
                    Text(strings.getString(R.string.auth_code_sent, challenge.phone))
                    OutlinedTextField(
                        value = code,
                        onValueChange = { code = it.filter { digit -> digit in '0'..'9' }.take(6) },
                        modifier = Modifier.fillMaxWidth(),
                        label = { Text(strings.getString(R.string.auth_code)) },
                        enabled = !state.busy,
                        singleLine = true,
                        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number),
                    )
                    AccountAction(strings, R.string.auth_verify, state.busy) { account.verifyCode(code) }
                    TextButton(onClick = account::resendCode, enabled = !state.busy) {
                        Text(strings.getString(R.string.auth_resend))
                    }
                    TextButton(onClick = account::changePhone, enabled = !state.busy) {
                        Text(strings.getString(R.string.auth_change_phone))
                    }
                }
                useEmail && account.stagingEmailSignInEnabled -> StagingEmailForm(account, strings) {
                    useEmail = false
                    account.changePhone()
                }
                else -> {
                    OutlinedTextField(
                        value = phone,
                        onValueChange = { phone = it.take(24) },
                        modifier = Modifier.fillMaxWidth(),
                        label = { Text(strings.getString(R.string.auth_phone)) },
                        placeholder = { Text("+91") },
                        enabled = !state.busy,
                        singleLine = true,
                        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Phone),
                    )
                    AccountAction(strings, R.string.auth_send, state.busy) { account.sendCode(phone) }
                    if (account.stagingEmailSignInEnabled) {
                        TextButton(onClick = {
                            account.changePhone()
                            useEmail = true
                        }, enabled = !state.busy) {
                            Text(strings.getString(R.string.auth_staging_email_option))
                        }
                    }
                }
            }
            state.message?.let {
                Text(
                    strings.getString(it),
                    Modifier.semantics { liveRegion = LiveRegionMode.Polite },
                    color = MaterialTheme.colorScheme.error,
                )
            }
        }
    }
}

@Composable
private fun StagingEmailForm(account: PhoneAccount, strings: Resources, onUsePhone: () -> Unit) {
    var email by remember { mutableStateOf("") }
    var password by remember { mutableStateOf("") }
    val busy = account.state.busy

    OutlinedTextField(
        value = email,
        onValueChange = { email = it.take(254) },
        modifier = Modifier.fillMaxWidth(),
        label = { Text(strings.getString(R.string.auth_staging_email)) },
        enabled = !busy,
        singleLine = true,
        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Email),
    )
    OutlinedTextField(
        value = password,
        onValueChange = { password = it },
        modifier = Modifier.fillMaxWidth(),
        label = { Text(strings.getString(R.string.auth_staging_password)) },
        enabled = !busy,
        singleLine = true,
        visualTransformation = PasswordVisualTransformation(),
        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password),
    )
    AccountAction(strings, R.string.auth_staging_submit, busy) {
        account.signInWithEmail(email, password)
        password = ""
    }
    TextButton(onClick = onUsePhone, enabled = !busy) {
        Text(strings.getString(R.string.auth_staging_use_phone))
    }
}

@Composable
private fun AccountAction(strings: Resources, title: Int, busy: Boolean, action: () -> Unit) {
    Button(
        onClick = action,
        enabled = !busy,
        modifier = Modifier.fillMaxWidth().semantics { liveRegion = LiveRegionMode.Polite },
    ) {
        Text(strings.getString(if (busy) R.string.auth_busy else title))
    }
}
