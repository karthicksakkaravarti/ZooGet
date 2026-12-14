package app.zooget.customer

import android.content.Intent
import android.content.res.Resources
import android.net.Uri
import java.net.URI
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun AccountSheet(account: PhoneAccount, language: Language, strings: Resources, onClose: () -> Unit) {
    val state = account.state
    val identifier = state.identifier ?: return
    val context = LocalContext.current

    ModalBottomSheet(
        onDismissRequest = onClose,
        containerColor = MaterialTheme.colorScheme.background,
    ) {
        Column(
            Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(20.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Row(
                Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    strings.getString(R.string.auth_account),
                    Modifier.weight(1f).semantics { heading() },
                    style = MaterialTheme.typography.titleLarge,
                    fontWeight = FontWeight.Bold,
                )
                TextButton(onClick = onClose) { Text(strings.getString(R.string.close)) }
            }
            Text(strings.getString(R.string.auth_signed_in, identifier))
            Button(
                onClick = account::signOut,
                enabled = !state.busy,
                modifier = Modifier.fillMaxWidth(),
            ) {
                Text(strings.getString(if (state.busy) R.string.auth_busy else R.string.auth_signout))
            }
            if (account.stagingDeletionAvailable || account.pilotDeletionAvailable) {
                val pilot = account.pilotDeletionAvailable
                val help = if (pilot) R.string.pilot_account_deletion_web_help else R.string.account_deletion_web_help
                val title = if (pilot) R.string.pilot_account_deletion_title else R.string.account_deletion_title
                Text(strings.getString(help), color = Muted)
                TextButton(
                    onClick = {
                        val open: (URI) -> Boolean = { url ->
                            runCatching {
                                val intent = Intent(Intent.ACTION_VIEW, Uri.parse(url.toString()))
                                    .addCategory(Intent.CATEGORY_BROWSABLE)
                                context.startActivity(intent)
                            }.isSuccess
                        }
                        if (pilot) account.openPilotDeletionPage(language, open)
                        else account.openStagingDeletionPage(language, open)
                    },
                    enabled = !state.busy,
                ) {
                    Text(strings.getString(title))
                }
            }
            state.message?.let { AuthMessage(strings, it) }
        }
    }
}
