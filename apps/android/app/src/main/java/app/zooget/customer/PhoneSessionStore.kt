package app.zooget.customer

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.AtomicFile
import java.io.File
import java.io.FileNotFoundException
import java.net.URI
import java.security.KeyStore
import java.security.MessageDigest
import java.util.Locale
import javax.crypto.AEADBadTagException
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONObject

internal interface PhoneSessionStore {
    suspend fun load(): PhoneSession?
    suspend fun save(session: PhoneSession)
    suspend fun clear()
}

internal fun decodeStoredPhoneSession(json: JSONObject): PhoneSession {
    val token = json.getString("access_token")
    return PhoneSession(
        identifier = (json.opt("identifier") as? String) ?: json.getString("phone"),
        accessToken = token,
        refreshToken = json.getString("refresh_token"),
        expiresAtMillis = json.getLong("expires_at_ms"),
        ownerId = canonicalAccountId(json.opt("owner_id") as? String) ?: accountIdFromAccessToken(token),
        deletionReturnCheckPending = json.opt("deletion_return_check_pending") == true,
        confirmedPhone = json.opt("confirmed_phone") == true,
    )
}

internal class KeystorePhoneSessionStore(context: Context, base: URI) : PhoneSessionStore {
    private val origin = "https://${base.host.lowercase(Locale.ROOT)}:${if (base.port == -1) 443 else base.port}"
    private val scope = MessageDigest.getInstance("SHA-256")
        .digest(origin.toByteArray(Charsets.UTF_8)).joinToString("") { "%02x".format(it) }
    private val alias = "zooget.phone-session.v1.$scope"
    private val file = AtomicFile(File(context.noBackupFilesDir, "$alias.bin"))

    override suspend fun load(): PhoneSession? = withContext(Dispatchers.IO) {
        val bytes = try {
            file.readFully()
        } catch (_: FileNotFoundException) {
            return@withContext null
        }
        val key = keyStore().getKey(alias, null) as? SecretKey
        if (key == null || bytes.size <= ivSize + tagSize) {
            file.delete()
            return@withContext null
        }

        val cipher = Cipher.getInstance(transformation)
        cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(tagSize * 8, bytes, 0, ivSize))
        cipher.updateAAD(origin.toByteArray(Charsets.UTF_8))
        val decrypted = try {
            cipher.doFinal(bytes, ivSize, bytes.size - ivSize)
        } catch (_: AEADBadTagException) {
            file.delete()
            return@withContext null
        }

        decodeStoredPhoneSession(JSONObject(decrypted.toString(Charsets.UTF_8)))
    }

    override suspend fun save(session: PhoneSession) = withContext(Dispatchers.IO) {
        val key = keyStore().getKey(alias, null) as? SecretKey ?: generateKey()
        val cipher = Cipher.getInstance(transformation)
        cipher.init(Cipher.ENCRYPT_MODE, key)
        cipher.updateAAD(origin.toByteArray(Charsets.UTF_8))
        check(cipher.iv.size == ivSize)
        val plaintext = JSONObject()
            .put("identifier", session.identifier)
            .put("owner_id", session.ownerId)
            .put("access_token", session.accessToken)
            .put("refresh_token", session.refreshToken)
            .put("expires_at_ms", session.expiresAtMillis)
            .put("deletion_return_check_pending", session.deletionReturnCheckPending)
            .put("confirmed_phone", session.confirmedPhone)
            .toString().toByteArray(Charsets.UTF_8)
        val encrypted = cipher.iv + cipher.doFinal(plaintext)
        val stream = file.startWrite()
        try {
            stream.write(encrypted)
            file.finishWrite(stream)
        } catch (failure: Exception) {
            file.failWrite(stream)
            throw failure
        }
        check(file.readFully().contentEquals(encrypted)) { "Session could not be saved" }
    }

    override suspend fun clear() = withContext(Dispatchers.IO) {
        file.delete()
        val base = file.baseFile
        if (listOf(base, File("${base.path}.bak"), File("${base.path}.new")).any { it.exists() }) {
            keyStore().deleteEntry(alias)
        }
    }

    private fun keyStore(): KeyStore = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }

    private fun generateKey(): SecretKey = KeyGenerator
        .getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        .apply {
            init(
                KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                    .setKeySize(256)
                    .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                    .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                    .build(),
            )
        }.generateKey()

    private companion object {
        const val transformation = "AES/GCM/NoPadding"
        const val ivSize = 12
        const val tagSize = 16
    }
}
