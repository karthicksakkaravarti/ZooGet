package app.zooget.customer

import android.content.res.Resources
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.autofill.ContentType
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusDirection
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.contentType
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.delay

@Composable
internal fun WelcomeScreen(
    account: PhoneAccount?,
    access: StorefrontAccess,
    language: Language,
    strings: Resources,
    onChangeLanguage: () -> Unit,
) {
    Surface(Modifier.fillMaxSize(), color = Cream) {
        Box(
            Modifier.windowInsetsPadding(WindowInsets.safeDrawing).verticalScroll(rememberScrollState()),
            contentAlignment = Alignment.TopCenter,
        ) {
            Column(
                Modifier.widthIn(max = 448.dp).fillMaxWidth().padding(horizontal = 24.dp, vertical = 14.dp),
                verticalArrangement = Arrangement.spacedBy(18.dp),
            ) {
                Row(
                    Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Row(
                        Modifier.semantics(mergeDescendants = true) { contentDescription = "ZooGet" },
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Image(painterResource(R.drawable.zooget_mark), null, Modifier.size(28.dp, 36.dp))
                        Image(
                            painterResource(R.drawable.zooget_wordmark),
                            null,
                            Modifier.width(106.dp),
                            contentScale = ContentScale.FillWidth,
                        )
                    }
                    OutlinedButton(
                        onClick = onChangeLanguage,
                        modifier = Modifier.defaultMinSize(minHeight = 48.dp),
                        border = BorderStroke(1.dp, Border),
                        colors = ButtonDefaults.outlinedButtonColors(containerColor = Color.White, contentColor = Navy),
                    ) {
                        Text(if (language == Language.English) "தமிழ்" else "English", fontWeight = FontWeight.SemiBold)
                    }
                }
                Image(
                    painterResource(R.drawable.welcome_market),
                    null,
                    Modifier.fillMaxWidth().aspectRatio(2.3f).clip(RoundedCornerShape(24.dp)),
                    contentScale = ContentScale.Crop,
                )
                when (access) {
                    StorefrontAccess.Unavailable -> {
                        WelcomeHeading(strings.getString(R.string.auth_shop_unavailable))
                        Text(strings.getString(R.string.connection_unavailable), color = Muted)
                    }
                    StorefrontAccess.Restoring -> {
                        Row(
                            Modifier.semantics { liveRegion = LiveRegionMode.Polite },
                            horizontalArrangement = Arrangement.spacedBy(12.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            CircularProgressIndicator(Modifier.size(22.dp), color = Navy, strokeWidth = 2.dp)
                            Text(strings.getString(R.string.auth_restoring), color = Navy)
                        }
                    }
                    StorefrontAccess.Retry -> if (account != null) {
                        WelcomeHeading(strings.getString(R.string.auth_reconnect))
                        account.state.message?.let { AuthMessage(strings, it) }
                        PrimaryAction(strings, R.string.try_again, account.state.busy, onClick = account::restore)
                        TextButton(onClick = account::signOut, enabled = !account.state.busy) {
                            Text(strings.getString(R.string.auth_signout))
                        }
                    }
                    StorefrontAccess.SignIn -> if (account != null) SignInForm(account, strings)
                    StorefrontAccess.Shop -> Unit
                }
            }
        }
    }
}

@Composable
private fun SignInForm(account: PhoneAccount, strings: Resources) {
    val state = account.state
    val challenge = state.challenge
    var phone by remember { mutableStateOf("") }
    val title = if (challenge == null) R.string.auth_welcome_title else R.string.auth_verify
    val subtitle = if (challenge == null) {
        strings.getString(R.string.auth_welcome_subtitle)
    } else {
        strings.getString(R.string.auth_code_sent, challenge.phone)
    }
    Column(verticalArrangement = Arrangement.spacedBy(5.dp)) {
        WelcomeHeading(strings.getString(title))
        Text(subtitle, color = Muted, style = MaterialTheme.typography.bodyMedium)
    }
    Column(
        Modifier.fillMaxWidth(),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        when {
            account.stagingEmailSignInEnabled -> EmailForm(account, strings)
            challenge != null -> CodeForm(account, strings, challenge)
            else -> PhoneForm(account, strings, phone) { phone = it }
        }
    }
}

@Composable
private fun WelcomeHeading(title: String) {
    Text(
        title,
        Modifier.semantics { heading() },
        color = Navy,
        style = MaterialTheme.typography.headlineMedium,
        fontWeight = FontWeight.Bold,
    )
}

@Composable
private fun PhoneForm(account: PhoneAccount, strings: Resources, phone: String, onPhoneChange: (String) -> Unit) {
    val keyboard = LocalSoftwareKeyboardController.current
    val state = account.state
    val submit = {
        keyboard?.hide()
        account.sendCode(phone)
    }
    AuthField(
        label = strings.getString(R.string.auth_phone),
        value = phone,
        onValueChange = { onPhoneChange(normalizeIndianPhone(it)?.removePrefix("+91") ?: it.take(24)) },
        busy = state.busy,
        keyboardType = KeyboardType.Phone,
        autofillType = ContentType.PhoneNumber,
        keyboardAction = submit,
        leading = {
            Text("+91", color = Navy, fontWeight = FontWeight.SemiBold, modifier = Modifier.padding(horizontal = 14.dp))
        },
    )
    state.message?.let { AuthMessage(strings, it) }
    PrimaryAction(strings, R.string.auth_send, state.busy, submit)
}

@Composable
private fun CodeForm(account: PhoneAccount, strings: Resources, challenge: PhoneCodeChallenge) {
    val keyboard = LocalSoftwareKeyboardController.current
    val state = account.state
    var code by remember(challenge) { mutableStateOf("") }
    var resendSeconds by remember(challenge) { mutableStateOf(remainingSeconds(challenge)) }
    LaunchedEffect(challenge) {
        while (resendSeconds > 0) {
            delay(1_000)
            resendSeconds = remainingSeconds(challenge)
        }
    }
    val submit = {
        keyboard?.hide()
        account.verifyCode(code)
    }
    AuthField(
        label = strings.getString(R.string.auth_code),
        value = code,
        onValueChange = { code = it.filter { digit -> digit in '0'..'9' }.take(6) },
        busy = state.busy,
        keyboardType = KeyboardType.Number,
        autofillType = ContentType.SmsOtpCode,
        keyboardAction = submit,
    )
    state.message?.let { AuthMessage(strings, it) }
    PrimaryAction(strings, R.string.auth_verify, state.busy, submit)
    Column(horizontalAlignment = Alignment.CenterHorizontally) {
        TextButton(onClick = account::resendCode, enabled = !state.busy && resendSeconds == 0) {
            Text(
                if (resendSeconds == 0) strings.getString(R.string.auth_resend)
                else strings.getString(R.string.auth_resend_wait, resendSeconds),
            )
        }
        TextButton(onClick = account::changePhone, enabled = !state.busy) {
            Text(strings.getString(R.string.auth_change_phone))
        }
    }
}

private fun remainingSeconds(challenge: PhoneCodeChallenge): Int =
    ((challenge.resendAfterMillis - System.currentTimeMillis() + 999) / 1_000).coerceAtLeast(0L).toInt()

@Composable
private fun EmailForm(account: PhoneAccount, strings: Resources) {
    val focus = LocalFocusManager.current
    val keyboard = LocalSoftwareKeyboardController.current
    val state = account.state
    var email by remember { mutableStateOf("") }
    var password by remember { mutableStateOf("") }
    var showPassword by remember { mutableStateOf(false) }
    val submit = {
        keyboard?.hide()
        account.signInWithEmail(email, password)
        password = ""
        showPassword = false
    }
    AuthField(
        label = strings.getString(R.string.auth_staging_email),
        value = email,
        onValueChange = { email = it.take(254) },
        busy = state.busy,
        keyboardType = KeyboardType.Email,
        autofillType = ContentType.EmailAddress,
        imeAction = ImeAction.Next,
        keyboardAction = { focus.moveFocus(FocusDirection.Next) },
    )
    AuthField(
        label = strings.getString(R.string.auth_staging_password),
        value = password,
        onValueChange = { password = it },
        busy = state.busy,
        keyboardType = KeyboardType.Password,
        autofillType = ContentType.Password,
        keyboardAction = submit,
        transformation = if (showPassword) VisualTransformation.None else PasswordVisualTransformation(),
        trailing = {
            val toggleTitle = strings.getString(if (showPassword) R.string.auth_hide_password else R.string.auth_show_password)
            val toggleDescription = strings.getString(
                if (showPassword) R.string.auth_hide_password_description else R.string.auth_show_password_description,
            )
            TextButton(
                onClick = { showPassword = !showPassword },
                enabled = !state.busy,
                modifier = Modifier.semantics { contentDescription = toggleDescription },
            ) {
                Text(toggleTitle)
            }
        },
    )
    state.message?.let { AuthMessage(strings, it) }
    PrimaryAction(strings, R.string.auth_signin, state.busy, submit)
}

@Composable
private fun AuthField(
    label: String,
    value: String,
    onValueChange: (String) -> Unit,
    busy: Boolean,
    keyboardType: KeyboardType,
    autofillType: ContentType,
    keyboardAction: () -> Unit,
    imeAction: ImeAction = ImeAction.Done,
    transformation: VisualTransformation = VisualTransformation.None,
    leading: (@Composable () -> Unit)? = null,
    trailing: (@Composable () -> Unit)? = null,
) {
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Text(
            label,
            Modifier.clearAndSetSemantics {},
            color = Navy,
            style = MaterialTheme.typography.labelLarge,
            fontWeight = FontWeight.SemiBold,
        )
        OutlinedTextField(
            value = value,
            onValueChange = onValueChange,
            modifier = Modifier.fillMaxWidth().semantics {
                contentDescription = label
                contentType = autofillType
            },
            enabled = !busy,
            singleLine = true,
            leadingIcon = leading,
            trailingIcon = trailing,
            shape = RoundedCornerShape(16.dp),
            visualTransformation = transformation,
            colors = OutlinedTextFieldDefaults.colors(
                unfocusedContainerColor = Color.White,
                focusedContainerColor = Color.White,
                disabledContainerColor = Color.White,
            ),
            keyboardOptions = KeyboardOptions(keyboardType = keyboardType, imeAction = imeAction, autoCorrectEnabled = false),
            keyboardActions = KeyboardActions(onDone = { keyboardAction() }, onNext = { keyboardAction() }),
        )
    }
}

@Composable
private fun PrimaryAction(strings: Resources, title: Int, busy: Boolean, onClick: () -> Unit) {
    Button(
        onClick = onClick,
        enabled = !busy,
        modifier = Modifier.fillMaxWidth().defaultMinSize(minHeight = 54.dp)
            .semantics { liveRegion = LiveRegionMode.Polite },
        shape = RoundedCornerShape(16.dp),
        colors = ButtonDefaults.buttonColors(containerColor = Marigold, contentColor = Navy),
    ) {
        Text(
            strings.getString(if (busy) R.string.auth_busy else title),
            textAlign = TextAlign.Center,
            fontWeight = FontWeight.Bold,
        )
    }
}

@Composable
internal fun AuthMessage(strings: Resources, message: Int) {
    Text(
        strings.getString(message),
        Modifier.fillMaxWidth().semantics { liveRegion = LiveRegionMode.Polite },
        color = MaterialTheme.colorScheme.error,
        style = MaterialTheme.typography.bodyMedium,
    )
}
