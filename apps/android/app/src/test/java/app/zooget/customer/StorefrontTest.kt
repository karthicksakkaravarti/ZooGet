package app.zooget.customer

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class StorefrontTest {
    @Test
    fun searchesInBothLanguagesAndAppliesCategory() {
        assertEquals(listOf("ponni-rice"), visibleProducts(sampleCatalog, Category.Pantry, " PONNI ").map { it.id })
        assertEquals(listOf("tomatoes"), visibleProducts(sampleCatalog, null, "தக்காளி").map { it.id })
        assertTrue(visibleProducts(sampleCatalog, Category.Household, "rice").isEmpty())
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
        assertEquals(Storefront.Preview, Storefront.fromConfig("", ""))
        assertEquals(Storefront.Unavailable, Storefront.fromConfig("https://example.supabase.co", ""))
        assertEquals(Storefront.Unavailable, Storefront.fromConfig("http://example.supabase.co", "test-public-key"))
        assertTrue(Storefront.fromConfig("https://example.supabase.co", "test-public-key") is Storefront.Connected)
    }

    @Test
    fun gateAllowsPreviewButFailsClosedForIncompleteConnection() {
        assertEquals(StorefrontAccess.Shop, Storefront.fromConfig("", "").accessFor(null))
        assertEquals(
            StorefrontAccess.Unavailable,
            Storefront.fromConfig("https://example.supabase.co", "").accessFor(null),
        )
    }
}
