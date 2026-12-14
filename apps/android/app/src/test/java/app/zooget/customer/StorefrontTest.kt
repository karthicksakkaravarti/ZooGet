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
    fun catalogV5KeepsPhotoAliasesAndBasketPriceWhileReadingPackDetailsAndDates(): Unit = runBlocking {
        val url = "https://images.example.com/catalog/rice%20pack.webp"
        val english = listOf("Cooked rice", "🌾".repeat(80))
        val tamil = listOf("சோறு")
        val labelEn = "Store in a cool, dry place.\nLot\tA123"
        val labelTa = "குளிர்ச்சியான, உலர்ந்த இடத்தில் வைக்கவும்."
        for (sampleArt in listOf(false, true)) {
            val product = readStorefrontCatalog("test-bearer", sampleArt) { function, params, token ->
                assertEquals("storefront_catalog_v5", function)
                assertEquals("ramanathapuram-city-center", params.getString("p_hub_slug"))
                assertEquals("test-bearer", token)
                catalogReply(url, JSONArray(english), JSONArray(tamil), packFields(9900, labelEn, labelTa),
                    lotDates("use_by", "2028-02-29", "2028-02"))
            }.single()
            assertEquals(url, product.imageUrl.toString())
            assertEquals(if (sampleArt) R.drawable.product_ponni_rice else null, product.sampleImage)
            assertEquals(english, product.aliasesEn)
            assertEquals(tamil, product.aliasesTa)
            assertEquals(9900, product.printedMrpPaise)
            assertEquals(labelEn, product.packLabel(Language.English))
            assertEquals(labelTa, product.packLabel(Language.Tamil))
            assertEquals(LotExpiryKind.UseBy, product.expiryKind)
            assertEquals("2028-02-29", product.printedExpiry)
            assertEquals("2028-02", product.printedBestBefore)
            assertEquals(15_800L, Basket().change(product.id, 2).subtotal(listOf(product)))
        }
    }

    @Test
    fun catalogAcceptsNullPackDetailsAndIndependentPricesAndLabels(): Unit = runBlocking {
        val maxLabel = "🌾".repeat(1_000)
        val cases = listOf(packFields(), packFields(mrp = 7900), packFields(english = maxLabel, tamil = "அரிசி"))
        for ((index, fields) in cases.withIndex()) {
            val product = readStorefrontCatalog(null, false) { _, _, _ -> catalogReply(null, packDetails = fields) }.single()
            assertEquals(if (index == 1) 7900 else null, product.printedMrpPaise)
            assertEquals(if (index == 2) maxLabel else null, product.labelEn)
            assertEquals(if (index == 2) "அரிசி" else null, product.labelTa)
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
    fun catalogFallsBackToOlderVersionsOnlyWhenTheNewerFunctionIsMissing(): Unit = runBlocking {
        val calls = mutableListOf<String>()
        val url = "https://images.example.com/catalog/rice.webp"
        for (legacyVersion in 4 downTo 1) {
            calls.clear()
            val product = readStorefrontCatalog("test-bearer", false) { function, params, token ->
                calls += function
                assertEquals("ramanathapuram-city-center", params.getString("p_hub_slug"))
                assertEquals("test-bearer", token)
                if (function == "storefront_catalog_v$legacyVersion") {
                    val alias = if (legacyVersion >= 3) JSONArray().put("Rice alias") else null
                    catalogReply(if (legacyVersion >= 2) url else null, alias, alias,
                        if (legacyVersion == 4) packFields() else emptyMap(), emptyMap())
                } else {
                    StorefrontReply(404, """{"code":"PGRST202"}""")
                }
            }.single()
            assertEquals((5 downTo legacyVersion).map { "storefront_catalog_v$it" }, calls)
            assertEquals(if (legacyVersion >= 2) url else null, product.imageUrl?.toString())
            assertEquals(if (legacyVersion >= 3) listOf("Rice alias") else emptyList<String>(), product.aliasesEn)
            assertNull(product.printedMrpPaise)
            assertNull(product.labelEn)
            assertNull(product.labelTa)
            assertNull(product.expiryKind)
            assertNull(product.printedExpiry)
            assertNull(product.printedBestBefore)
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
            assertEquals(listOf("storefront_catalog_v5"), calls)
        }

        val calls = mutableListOf<String>()
        val denied = runCatching {
            readStorefrontCatalog("test-bearer", false) { function, _, _ ->
                calls += function
                if (function == "storefront_catalog_v5") StorefrontReply(404, """{"code":"PGRST202"}""")
                else StorefrontReply(403, """{"code":"PGRST202"}""")
            }
        }
        assertTrue(denied.isFailure)
        assertEquals(listOf("storefront_catalog_v5", "storefront_catalog_v4"), calls)
    }

    @Test
    fun invalidPackDetailsFailWithoutFallingBack(): Unit = runBlocking {
        val invalid = listOf(
            packFields() - "printed_mrp_paise",
            packFields() - "label_en",
            packFields() - "label_ta",
            packFields(mrp = 7899),
            packFields(mrp = Long.MAX_VALUE),
            packFields(mrp = 7900.5),
            packFields(mrp = "7900"),
            packFields(english = "Unpaired"),
            packFields(english = 42, tamil = "அரிசி"),
            packFields(english = " \t\n", tamil = "அரிசி"),
            packFields(english = " \uFEFF ", tamil = "அரிசி"),
            packFields(english = "Cafe\u0301", tamil = "அரிசி"),
            packFields(english = "Line\rbreak", tamil = "அரிசி"),
            packFields(english = "Line\u0085break", tamil = "அரிசி"),
            packFields(english = "🌾".repeat(1_001), tamil = "அரிசி"),
        )
        for (details in invalid) {
            val calls = mutableListOf<String>()
            val result = runCatching {
                readStorefrontCatalog(null, false) { function, _, _ ->
                    calls += function
                    catalogReply(null, packDetails = details)
                }
            }
            assertTrue(result.isFailure)
            assertEquals(listOf("storefront_catalog_v5"), calls)
        }
    }

    @Test
    fun catalogRejectsInvalidOrIncompletePrintedDatesWithoutFallingBack(): Unit = runBlocking {
        val invalid = listOf(
            lotDates() - "printed_best_before",
            lotDates("use_by", "2027-02-29"),
            lotDates("expiry", "2028-13"),
            lotDates("expiry", "0000-03"),
            lotDates(expiry = "2028-02"),
            lotDates("best_before", "2028-02"),
            lotDates(bestBefore = "2028-02\n"),
        )
        for (dates in invalid) {
            val calls = mutableListOf<String>()
            val result = runCatching {
                readStorefrontCatalog(null, false) { function, _, _ ->
                    calls += function
                    catalogReply(null, lotDates = dates)
                }
            }
            assertTrue(result.isFailure)
            assertEquals(listOf("storefront_catalog_v5"), calls)
        }
    }

    private fun packFields(mrp: Any = JSONObject.NULL, english: Any = JSONObject.NULL, tamil: Any = JSONObject.NULL) =
        mapOf("printed_mrp_paise" to mrp, "label_en" to english, "label_ta" to tamil)

    private fun lotDates(kind: Any = JSONObject.NULL, expiry: Any = JSONObject.NULL, bestBefore: Any = JSONObject.NULL) =
        mapOf("expiry_kind" to kind, "printed_expiry" to expiry, "printed_best_before" to bestBefore)

    private fun catalogReply(
        image: Any?, aliasesEn: Any? = JSONArray(), aliasesTa: Any? = JSONArray(), packDetails: Map<String, Any> = packFields(),
        lotDates: Map<String, Any> = lotDates(),
    ): StorefrontReply {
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
        packDetails.forEach { (key, value) -> row.put(key, value) }
        lotDates.forEach { (key, value) -> row.put(key, value) }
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
