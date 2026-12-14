package app.zooget.customer

import java.text.Normalizer
import kotlinx.coroutines.runBlocking
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class StorefrontTest {
    @Test
    fun searchesInBothLanguagesAndAppliesCategory() {
        assertEquals(listOf("ponni-rice"), visibleProducts(sampleCatalog, Category.Pantry, " PONNI ").map { it.id })
        assertEquals(listOf("tomatoes"), visibleProducts(sampleCatalog, null, "தக்காளி").map { it.id })
        assertEquals(listOf("toor-dal"), visibleProducts(sampleCatalog, Category.Pantry, "500 G").map { it.id })
        assertTrue(visibleProducts(sampleCatalog, Category.Household, "rice").isEmpty())
    }

    @Test
    fun searchesAliasesAndCanonicallyEquivalentTextWithinTheSelectedCategory() {
        val product = sampleCatalog.first().copy(
            nameEn = "Café rice",
            aliasesEn = listOf("Cooked rice"),
            aliasesTa = listOf("சோறு"),
        )
        val products = listOf(product, sampleCatalog[1])
        assertEquals(listOf(product), visibleProducts(products, Category.Pantry, " CAFE\u0301 "))
        assertEquals(listOf(product), visibleProducts(products, null, "cOoKeD"))
        val tamilQuery = Normalizer.normalize("சோறு", Normalizer.Form.NFD)
        assertEquals(listOf(product), visibleProducts(products, Category.Pantry, tamilQuery))
        assertTrue(visibleProducts(products, Category.Produce, tamilQuery).isEmpty())
        assertEquals(products, visibleProducts(products, Category.Pantry, " "))
    }

    @Test
    fun catalogV3KeepsHostedPhotoAndReadsBothAliasLists(): Unit = runBlocking {
        val url = "https://images.example.com/catalog/rice%20pack.webp"
        val english = listOf("Cooked rice", "🌾".repeat(80))
        val tamil = listOf("சோறு")
        for (sampleArt in listOf(false, true)) {
            val product = readStorefrontCatalog("test-bearer", sampleArt) { function, params, token ->
                assertEquals("storefront_catalog_v3", function)
                assertEquals("ramanathapuram-city-center", params.getString("p_hub_slug"))
                assertEquals("test-bearer", token)
                catalogReply(url, JSONArray(english), JSONArray(tamil))
            }.single()
            assertEquals(url, product.imageUrl.toString())
            assertEquals(if (sampleArt) R.drawable.product_ponni_rice else null, product.sampleImage)
            assertEquals(english, product.aliasesEn)
            assertEquals(tamil, product.aliasesTa)
        }
    }

    @Test
    fun unsafeOrMissingPhotosKeepTheProductVisible(): Unit = runBlocking {
        val rejected = listOf(
            null,
            42,
            "http://images.example.com/rice.webp",
            "https://person@images.example.com/rice.webp",
            "https://images.example.com:443/rice.webp",
            "https://images.example.com/rice.webp?token=sample",
            "https://images.example.com/rice.webp#sample",
            "https://images.example.com/rice%broken.webp",
            "https://images.internal/rice.webp",
            "https://127.0.0.1/rice.webp",
            "https://images.example.com/" + "x".repeat(512),
        )
        for (photo in rejected) {
            val product = readStorefrontCatalog(null, false) { _, _, _ -> catalogReply(photo) }.single()
            assertEquals("catalog-rice", product.id)
            assertEquals(7900, product.pricePaise)
            assertNull(product.imageUrl)
            assertNull(product.sampleImage)
        }
    }

    @Test
    fun catalogFallsBackToV2AndV1OnlyWhenTheNewerFunctionIsMissing(): Unit = runBlocking {
        val calls = mutableListOf<String>()
        val url = "https://images.example.com/catalog/rice.webp"
        for (legacyVersion in listOf(2, 1)) {
            calls.clear()
            val product = readStorefrontCatalog("test-bearer", false) { function, params, token ->
                calls += function
                assertEquals("ramanathapuram-city-center", params.getString("p_hub_slug"))
                assertEquals("test-bearer", token)
                if (function == "storefront_catalog_v$legacyVersion") {
                    catalogReply(if (legacyVersion == 2) url else null, null, null)
                } else {
                    StorefrontReply(404, """{"code":"PGRST202"}""")
                }
            }.single()
            assertEquals((3 downTo legacyVersion).map { "storefront_catalog_v$it" }, calls)
            assertEquals(if (legacyVersion == 2) url else null, product.imageUrl?.toString())
            assertTrue(product.aliasesEn.isEmpty())
            assertTrue(product.aliasesTa.isEmpty())
        }
    }

    @Test
    fun failedAndMalformedCatalogsDoNotTriggerACompatibilityFallback(): Unit = runBlocking {
        val failures = listOf(
            StorefrontReply(401, ""),
            StorefrontReply(404, "{}"),
            StorefrontReply(503, """{"code":"PGRST202"}"""),
            catalogReply(null, aliasesEn = null),
            catalogReply(null, aliasesTa = "சோறு"),
            catalogReply(null, aliasesTa = JSONArray().put(42)),
            catalogReply(null, aliasesEn = JSONArray().put(" \t ")),
            catalogReply(null, aliasesEn = JSONArray().put("Cooked\nrice")),
            catalogReply(null, aliasesEn = JSONArray().put("🌾".repeat(81))),
            catalogReply(null, aliasesEn = JSONArray(List(9) { "Product alias $it" })),
        )
        for (failure in failures) {
            val calls = mutableListOf<String>()
            val result = runCatching {
                readStorefrontCatalog("test-bearer", false) { function, _, _ ->
                    calls += function
                    failure
                }
            }
            assertTrue(result.isFailure)
            assertEquals(listOf("storefront_catalog_v3"), calls)
        }

        val calls = mutableListOf<String>()
        val denied = runCatching {
            readStorefrontCatalog("test-bearer", false) { function, _, _ ->
                calls += function
                if (function == "storefront_catalog_v3") StorefrontReply(404, """{"code":"PGRST202"}""")
                else StorefrontReply(403, """{"code":"PGRST202"}""")
            }
        }
        assertTrue(denied.isFailure)
        assertEquals(listOf("storefront_catalog_v3", "storefront_catalog_v2"), calls)
    }

    private fun catalogReply(image: Any?, aliasesEn: Any? = JSONArray(), aliasesTa: Any? = JSONArray()): StorefrontReply {
        val row = JSONObject()
            .put("id", "catalog-rice")
            .put("slug", "staging-ponni-rice-1kg")
            .put("name_en", "Ponni rice")
            .put("name_ta", "பொன்னி அரிசி")
            .put("pack_size", "1 kg")
            .put("price_paise", 7900)
            .put("category", "pantry")
        if (image != null) row.put("image_url", image)
        if (aliasesEn != null) row.put("aliases_en", aliasesEn)
        if (aliasesTa != null) row.put("aliases_ta", aliasesTa)
        return StorefrontReply(200, JSONArray().put(row).toString())
    }

    @Test
    fun basketRemovesAnItemAtZeroAndUsesIntegerPaise() {
        val filled = Basket().change("ponni-rice", 2).change("tomatoes", 1)
        assertEquals(3, filled.count)
        assertEquals(18_600L, filled.subtotal(sampleCatalog))
        assertEquals(mapOf("ponni-rice" to 2), filled.change("tomatoes", -1).quantities)
        assertEquals(99, filled.change("ponni-rice", 100).quantity("ponni-rice"))
    }

    @Test
    fun onlyAbsentConfigurationEnablesPreview() {
        assertEquals(Storefront.Preview, Storefront.fromConfig("", "", allowPreview = true))
        assertEquals(Storefront.Unavailable, Storefront.fromConfig("", ""))
        assertEquals(Storefront.Unavailable, Storefront.fromConfig("https://example.supabase.co", "", allowPreview = true))
        assertEquals(Storefront.Unavailable, Storefront.fromConfig("https://example.supabase.co", ""))
        assertEquals(Storefront.Unavailable, Storefront.fromConfig("http://example.supabase.co", "test-public-key"))
        assertTrue(Storefront.fromConfig("https://example.supabase.co", "test-public-key") is Storefront.Connected)
    }

    @Test
    fun gateAllowsPreviewButFailsClosedForIncompleteConnection() {
        assertEquals(StorefrontAccess.Shop, Storefront.fromConfig("", "", allowPreview = true).accessFor(null))
        assertEquals(StorefrontAccess.Unavailable, Storefront.fromConfig("", "").accessFor(null))
        assertEquals(
            StorefrontAccess.Unavailable,
            Storefront.fromConfig("https://example.supabase.co", "").accessFor(null),
        )
    }
}
