package app.zooget.customer

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.os.SystemClock
import android.util.LruCache
import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.res.painterResource
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.net.URI
import java.util.Locale
import javax.net.ssl.HttpsURLConnection
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull

@Composable
internal fun StorefrontProductPhoto(
    product: Product,
    modifier: Modifier = Modifier,
    fallback: @Composable () -> Unit,
) {
    val url = product.imageUrl
    // Changing the catalog URL also replaces the image state, even during recomposition.
    val bitmap = key(url) {
        val photo by produceState<Bitmap?>(initialValue = null) {
            value = url?.let { CatalogPhotos.load(it) }
        }
        photo
    }
    Box(modifier, contentAlignment = Alignment.Center) {
        val drawable = product.sampleImage
        when {
            bitmap != null -> Image(
                bitmap = remember(bitmap) { bitmap.asImageBitmap() },
                contentDescription = null,
                modifier = Modifier.fillMaxSize(),
                contentScale = ContentScale.Fit,
            )
            drawable != null -> Image(
                painter = painterResource(drawable),
                contentDescription = null,
                modifier = Modifier.fillMaxSize(),
                contentScale = ContentScale.Fit,
            )
            else -> fallback()
        }
    }
}

private object CatalogPhotos {
    private const val MaxResponseBytes = 2_000_000
    private const val MaxSourceDimension = 8192
    private const val MaxImageDimension = 720
    private const val MaxDownloadMillis = 8_000L
    private const val MaxAgeMillis = 5 * 60 * 1_000L
    private val mimeTypes = setOf("image/jpeg", "image/png", "image/webp", "image/avif", "image/heic", "image/heif")
    private val permits = Semaphore(3)
    private data class Entry(val bitmap: Bitmap, val loadedAtMillis: Long)
    private val cache = object : LruCache<URI, Entry>(12 * 1024 * 1024) {
        override fun sizeOf(key: URI, value: Entry): Int = value.bitmap.allocationByteCount
    }

    suspend fun load(url: URI): Bitmap? = withContext(Dispatchers.IO) {
        permits.withPermit {
            val cached = cache.get(url)
            if (cached != null && SystemClock.elapsedRealtime() - cached.loadedAtMillis < MaxAgeMillis) {
                return@withPermit cached.bitmap
            }
            try {
                withTimeoutOrNull(MaxDownloadMillis) { download(url) }
                    ?.also { cache.put(url, Entry(it, SystemClock.elapsedRealtime())) }
            } catch (_: IOException) {
                null
            } catch (_: IllegalArgumentException) {
                null
            }
        }
    }

    private suspend fun download(url: URI): Bitmap? {
        // Public product photos use an independent download without Supabase credentials or redirects.
        val connection = url.toURL().openConnection() as? HttpsURLConnection ?: return null
        val bytes = try {
            connection.instanceFollowRedirects = false
            connection.useCaches = false
            connection.connectTimeout = 8_000
            connection.readTimeout = 8_000
            if (connection.responseCode != 200) return null
            val mime = connection.contentType?.substringBefore(';')?.trim()?.lowercase(Locale.ROOT)
            if (mime !in mimeTypes || connection.contentLengthLong > MaxResponseBytes) return null

            connection.inputStream.use { stream ->
                val result = ByteArrayOutputStream()
                val buffer = ByteArray(8192)
                while (true) {
                    currentCoroutineContext().ensureActive()
                    val count = stream.read(buffer)
                    if (count < 0) break
                    if (count > MaxResponseBytes - result.size()) return null
                    result.write(buffer, 0, count)
                }
                result.toByteArray()
            }
        } finally {
            connection.disconnect()
        }
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
        if (bounds.outWidth !in 1..MaxSourceDimension || bounds.outHeight !in 1..MaxSourceDimension) return null
        val longestSide = maxOf(bounds.outWidth, bounds.outHeight)
        var sample = 1
        while (longestSide > MaxImageDimension * sample) sample *= 2
        val options = BitmapFactory.Options().apply { inSampleSize = sample }
        return BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options)
    }
}
