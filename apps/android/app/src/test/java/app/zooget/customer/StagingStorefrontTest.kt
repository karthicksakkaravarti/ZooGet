package app.zooget.customer

import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test

class StagingStorefrontTest {
    @Test
    fun readsConfiguredCatalogAndChecksOutsideCoverage() = runBlocking {
        assumeTrue(System.getenv("ZOOGET_RUN_STAGING_SMOKE") == "1")

        val storefront = Storefront.fromConfig(BuildConfig.SUPABASE_URL, BuildConfig.SUPABASE_PUBLISHABLE_KEY)
        check(storefront is Storefront.Connected) { "Set the staging URL and publishable key before running this test" }

        val products = storefront.catalog(accessToken = null)
        assertFalse("A synthetic point outside the pilot city must be unserviceable", storefront.serviceable(0.0, 0.0, accessToken = null))
        println("Configured Android client read ${products.size} catalog rows and confirmed outside coverage")

        if (System.getenv("ZOOGET_EXPECT_CLOSED_STAGING") == "1") {
            assertTrue("The closed staging storefront should have no available products", products.isEmpty())
            assertFalse("The closed staging hub must not report city-center coverage", storefront.serviceable(9.37, 78.83, accessToken = null))
            println("The closed staging hub also rejected the city-center reference point")
        }
    }
}
