import Foundation
import XCTest
@testable import ZooGet

final class StorefrontCatalogTests: XCTestCase {
    private let origin = URL(string: "https://catalog.example.com")!

    func testCatalogPrefersImageRevisionAndKeepsProductPricing() async throws {
        let client = StorefrontClient(baseURL: origin, key: "sb_publishable_fixture") { request in
            XCTAssertEqual(request.url?.path, "/rest/v1/rpc/storefront_catalog_v2")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture")
            let body = try JSONDecoder().decode([String: String].self, from: XCTUnwrap(request.httpBody))
            XCTAssertEqual(body, ["p_hub_slug": "ramanathapuram-city-center"])
            let item = self.item(artwork: "\"https://static.example.com/products/rice%20bag.jpg\"")
            return try self.response(request, status: 200, body: "[\(item)]")
        }

        let products = try await client.catalog(accessToken: "fixture")
        let product = try XCTUnwrap(products.first)
        XCTAssertEqual(product.id, "a4a44d19-005f-4ebd-a550-b2eb49f1d401")
        XCTAssertEqual(product.slug, "ponni-rice")
        XCTAssertEqual(product.pricePaise, 7900)
        XCTAssertEqual(product.imageURL?.absoluteString, "https://static.example.com/products/rice%20bag.jpg")
    }

    func testMissingOrUnsupportedImagesKeepTheSkuVisible() throws {
        let missing = try JSONDecoder().decode(Product.self, from: Data(item().utf8))
        XCTAssertNil(missing.imageURL)
        for value in [
            "null", "42", "{}",
            #""http://static.example.com/image.png""#,
            #""https://static.example.com/""#,
            #""https://assets.example.internal/image.png""#,
            #""https://127.0.0.1/image.png""#,
            #""https://fixture@static.example.com/image.png""#,
            #""https://static.example.com:8443/image.png""#,
            #""https://static.example.com/image.png?token=secret""#,
            #""https://static.example.com/image.png#preview""#,
            #""https://static.example.com/image.png\u000a""#,
            #""https://static.example.com/"# + String(repeating: "x", count: 512) + "\"",
        ] {
            let product = try JSONDecoder().decode(Product.self, from: Data(item(artwork: value).utf8))
            XCTAssertEqual(product.slug, "ponni-rice")
            XCTAssertNil(product.imageURL, "Rejected image metadata should keep the product visible")
        }
    }

    func testOnlyAMissingVersionFallsBackToTheLegacyCatalog() async throws {
        let compatible = StorefrontClient(baseURL: origin, key: "sb_publishable_fixture") { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture")
            if request.url?.lastPathComponent == "storefront_catalog_v2" {
                return try self.response(request, status: 404, body: #"{"code":"PGRST202","message":"Missing function"}"#)
            }
            XCTAssertEqual(request.url?.lastPathComponent, "storefront_catalog_v1")
            return try self.response(request, status: 200, body: "[\(self.item())]")
        }
        let products = try await compatible.catalog(accessToken: "fixture")
        XCTAssertEqual(products.map(\.slug), ["ponni-rice"])
        XCTAssertNil(products.first?.imageURL)

        let forbidden = StorefrontClient(baseURL: origin, key: "sb_publishable_fixture") { request in
            XCTAssertEqual(request.url?.lastPathComponent, "storefront_catalog_v2")
            return try self.response(request, status: 403, body: #"{"code":"42501","message":"Forbidden"}"#)
        }
        do {
            _ = try await forbidden.catalog(accessToken: "fixture")
            XCTFail("A denied catalog request should surface an error")
        } catch {}
    }

    private func item(artwork: String? = nil) -> String {
        let image = artwork.map { ",\"image_url\":\($0)" } ?? ""
        return """
        {"id":"a4a44d19-005f-4ebd-a550-b2eb49f1d401","slug":"ponni-rice","name_en":"Ponni rice",
        "name_ta":"பொன்னி அரிசி","pack_size":"1 kg","price_paise":7900,"category":"pantry"\(image)}
        """
    }

    private func response(_ request: URLRequest, status: Int, body: String) throws -> (Data, URLResponse) {
        let response = try XCTUnwrap(HTTPURLResponse(
            url: try XCTUnwrap(request.url), statusCode: status, httpVersion: nil, headerFields: nil
        ))
        return (Data(body.utf8), response)
    }
}
