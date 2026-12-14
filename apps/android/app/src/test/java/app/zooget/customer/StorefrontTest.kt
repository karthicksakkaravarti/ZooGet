package app.zooget.customer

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
    fun catalogV2KeepsHostedPhotoAndOnlyAddsSampleArtWhenEnabled(): Unit = runBlocking {
        val url = "https://images.example.com/catalog/rice%20pack.webp"
        for (sampleArt in listOf(false, true)) {
            val product = readStorefrontCatalog("test-bearer", sampleArt) { function, params, token ->
                assertEquals("storefront_catalog_v2", function)
                assertEquals("ramanathapuram-city-center", params.getString("p_hub_slug"))
                assertEquals("test-bearer", token)
                catalogReply(url)
            }.single()
            assertEquals(url, product.imageUrl.toString())
            assertEquals(if (sampleArt) R.drawable.product_ponni_rice else null, product.sampleImage)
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
    fun catalogRetriesV1OnlyForMissingV2Function(): Unit = runBlocking {
        val calls = mutableListOf<String>()
        val products = readStorefrontCatalog("test-bearer", false) { function, params, token ->
            calls += function
            assertEquals("ramanathapuram-city-center", params.getString("p_hub_slug"))
            assertEquals("test-bearer", token)
            if (function == "storefront_catalog_v2") StorefrontReply(404, """{"code":"PGRST202"}""")
            else catalogReply(null)
        }
        assertEquals(listOf("storefront_catalog_v2", "storefront_catalog_v1"), calls)
        assertNull(products.single().imageUrl)

        for (failure in listOf(StorefrontReply(401, ""), StorefrontReply(404, "{}"), StorefrontReply(503, ""))) {
            calls.clear()
            val result = runCatching {
                readStorefrontCatalog("test-bearer", false) { function, _, _ ->
                    calls += function
                    failure
                }
            }
            assertTrue(result.isFailure)
            assertEquals(listOf("storefront_catalog_v2"), calls)
        }
    }

    private fun catalogReply(image: Any?): StorefrontReply {
        val row = JSONObject()
            .put("id", "catalog-rice")
            .put("slug", "staging-ponni-rice-1kg")
            .put("name_en", "Ponni rice")
            .put("name_ta", "பொன்னி அரிசி")
            .put("pack_size", "1 kg")
            .put("price_paise", 7900)
            .put("category", "pantry")
        if (image != null) row.put("image_url", image)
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
