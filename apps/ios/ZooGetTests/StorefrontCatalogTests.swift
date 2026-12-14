import Foundation
import XCTest
@testable import ZooGet

final class StorefrontCatalogTests: XCTestCase {
    private let origin = URL(string: "https://catalog.example.com")!
    private let emptyPack = #", "printed_mrp_paise":null, "label_en":null, "label_ta":null"#
    private let emptyLotDates = #", "expiry_kind":null, "printed_expiry":null, "printed_best_before":null"#

    func testCatalogPrefersDatedRevisionAndKeepsPackDetailsPhotoAndAliases() async throws {
        let client = StorefrontClient(baseURL: origin, key: "sb_publishable_fixture") { request in
            XCTAssertEqual(request.url?.path, "/rest/v1/rpc/storefront_catalog_v5")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture")
            let body = try JSONDecoder().decode([String: String].self, from: XCTUnwrap(request.httpBody))
            XCTAssertEqual(body, ["p_hub_slug": "ramanathapuram-city-center"])
            let item = self.item(
                artwork: "\"https://static.example.com/products/rice%20bag.jpg\"", includesAliases: true,
                packDetails: #", "printed_mrp_paise":9900, "label_en":"Store in a dry place.\nLot\tA123", "label_ta":"உலர்ந்த இடத்தில் வைக்கவும்.""#,
                lotDates: #", "expiry_kind":"use_by", "printed_expiry":"2028-02-29", "printed_best_before":"2028-01""#
            )
            return try self.response(request, status: 200, body: "[\(item)]")
        }

        let products = try await client.catalog(accessToken: "fixture")
        let product = try XCTUnwrap(products.first)
        XCTAssertEqual(product.id, "a4a44d19-005f-4ebd-a550-b2eb49f1d401")
        XCTAssertEqual(product.slug, "ponni-rice")
        XCTAssertEqual(product.pricePaise, 7900)
        XCTAssertEqual(product.imageURL?.absoluteString, "https://static.example.com/products/rice%20bag.jpg")
        XCTAssertEqual(product.aliasesEn, ["South Indian rice"])
        XCTAssertEqual(product.aliasesTa, ["சோறு அரிசி"])
        XCTAssertEqual(product.printedMRPPaise, 9900)
        XCTAssertEqual(Language.english.packLabel(product), "Store in a dry place.\nLot\tA123")
        XCTAssertEqual(Language.tamil.packLabel(product), "உலர்ந்த இடத்தில் வைக்கவும்.")
        XCTAssertEqual(product.expiryKind, .useBy)
        XCTAssertEqual(product.printedExpiry, "2028-02-29")
        XCTAssertEqual(product.printedBestBefore, "2028-01")
    }

    func testPackDetailsMayBeNullOrIndependent() async throws {
        let maxLabel = String(repeating: "🌾", count: 1_000)
        let cases = [
            #", "printed_mrp_paise":null, "label_en":null, "label_ta":null"#,
            #", "printed_mrp_paise":7900, "label_en":null, "label_ta":null"#,
            #", "printed_mrp_paise":null, "label_en":"\#(maxLabel)", "label_ta":"அரிசி""#,
        ]
        for (index, fields) in cases.enumerated() {
            let item = item(includesAliases: true, packDetails: fields, lotDates: emptyLotDates)
            let client = StorefrontClient(baseURL: origin, key: "sb_publishable_fixture") { request in
                XCTAssertEqual(request.url?.lastPathComponent, "storefront_catalog_v5")
                return try self.response(request, status: 200, body: "[\(item)]")
            }
            let products = try await client.catalog()
            let product = try XCTUnwrap(products.first)
            XCTAssertEqual(product.printedMRPPaise, index == 1 ? 7900 : nil)
            XCTAssertEqual(product.labelEn, index == 2 ? maxLabel : nil)
            XCTAssertEqual(product.labelTa, index == 2 ? "அரிசி" : nil)
        }
    }

    func testSearchMatchesNamesPackAndAliasesAndStillHonorsCategory() throws {
        let product = try JSONDecoder().decode(Product.self, from: Data(item(includesAliases: true).utf8))
        let tamilQuery = "சோறு".decomposedStringWithCanonicalMapping
        XCTAssertNotEqual(Array(tamilQuery.unicodeScalars), Array("சோறு".unicodeScalars))

        for search in ["PONNI", "பொன்னி", "1 kg", "  SOUTH INDIAN  ", tamilQuery] {
            XCTAssertEqual(Product.filtered([product], category: .pantry, search: search).map(\.id), [product.id], search)
        }
        XCTAssertTrue(Product.filtered([product], category: .produce, search: tamilQuery).isEmpty)
        XCTAssertTrue(Product.filtered([product], category: .all, search: "Ginger").isEmpty)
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
        let versions = ["storefront_catalog_v5", "storefront_catalog_v4", "storefront_catalog_v3", "storefront_catalog_v2", "storefront_catalog_v1"]
        for supportedIndex in 1...4 {
            var requests: [String] = []
            let compatible = StorefrontClient(baseURL: origin, key: "sb_publishable_fixture") { request in
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture")
                let function = try XCTUnwrap(request.url?.lastPathComponent)
                requests.append(function)
                if function == versions[supportedIndex] {
                    let row = self.item(includesAliases: supportedIndex <= 2, packDetails: supportedIndex == 1 ? self.emptyPack : "")
                    return try self.response(request, status: 200, body: "[\(row)]")
                }
                return try self.response(request, status: 404, body: #"{"code":"PGRST202"}"#)
            }
            let products = try await compatible.catalog(accessToken: "fixture")
            let product = try XCTUnwrap(products.first)
            XCTAssertEqual(requests, Array(versions[...supportedIndex]))
            XCTAssertEqual(product.slug, "ponni-rice")
            XCTAssertNil(product.imageURL)
            XCTAssertEqual(product.aliasesEn, supportedIndex <= 2 ? ["South Indian rice"] : [])
            XCTAssertEqual(product.aliasesTa, supportedIndex <= 2 ? ["சோறு அரிசி"] : [])
            XCTAssertNil(product.printedMRPPaise)
            XCTAssertNil(product.labelEn)
            XCTAssertNil(product.labelTa)
            XCTAssertNil(product.expiryKind)
            XCTAssertNil(product.printedExpiry)
            XCTAssertNil(product.printedBestBefore)
        }
    }

    func testPermissionAndUnrelatedNotFoundErrorsDoNotFallBack() async throws {
        for (status, code) in [(403, "42501"), (404, "PGRST205"), (503, "PGRST202")] {
            let unavailable = StorefrontClient(baseURL: origin, key: "sb_publishable_fixture") { request in
                XCTAssertEqual(request.url?.lastPathComponent, "storefront_catalog_v5")
                return try self.response(request, status: status, body: #"{"code":"\#(code)","message":"Unavailable"}"#)
            }
            do {
                _ = try await unavailable.catalog(accessToken: "fixture")
                XCTFail("An unavailable catalog should surface its error")
            } catch {}
        }
    }

    func testInvalidAliasRevisionDoesNotFallBack() async throws {
        let invalidAliases = [
            #", "aliases_en":[]"#,
            #", "aliases_en":null, "aliases_ta":[]"#,
            #", "aliases_en":["  "], "aliases_ta":[]"#,
            #", "aliases_en":["rice\u0085"], "aliases_ta":[]"#,
            #", "aliases_en":["\#(String(repeating: "🌾", count: 81))"], "aliases_ta":[]"#,
        ]
        for aliases in invalidAliases {
            let row = item().dropLast() + aliases + "}"
            var versions: [String] = []
            let invalid = StorefrontClient(baseURL: origin, key: "sb_publishable_fixture") { request in
                let function = try XCTUnwrap(request.url?.lastPathComponent)
                versions.append(function)
                if ["storefront_catalog_v5", "storefront_catalog_v4"].contains(function) {
                    return try self.response(request, status: 404, body: #"{"code":"PGRST202","message":"Missing function"}"#)
                }
                return try self.response(request, status: 200, body: "[\(row)]")
            }
            do {
                _ = try await invalid.catalog(accessToken: "fixture")
                XCTFail("An invalid alias response should surface its error")
            } catch is DecodingError {}
            XCTAssertEqual(versions, ["storefront_catalog_v5", "storefront_catalog_v4", "storefront_catalog_v3"])
        }
    }

    func testInvalidPackDetailsDoNotFallBack() async throws {
        let invalidFields = [
            #", "label_en":null, "label_ta":null"#,
            #", "printed_mrp_paise":7900, "label_ta":null"#,
            #", "printed_mrp_paise":7900, "label_en":null"#,
            #", "printed_mrp_paise":7899, "label_en":null, "label_ta":null"#,
            #", "printed_mrp_paise":2147483648, "label_en":null, "label_ta":null"#,
            #", "printed_mrp_paise":7900.5, "label_en":null, "label_ta":null"#,
            #", "printed_mrp_paise":"7900", "label_en":null, "label_ta":null"#,
            #", "printed_mrp_paise":null, "label_en":"Unpaired", "label_ta":null"#,
            #", "printed_mrp_paise":null, "label_en":42, "label_ta":"அரிசி""#,
            #", "printed_mrp_paise":null, "label_en":" \t\n", "label_ta":"அரிசி""#,
            #", "printed_mrp_paise":null, "label_en":" \uFEFF ", "label_ta":"அரிசி""#,
            #", "printed_mrp_paise":null, "label_en":"Cafe\u0301", "label_ta":"அரிசி""#,
            #", "printed_mrp_paise":null, "label_en":"Line\rbreak", "label_ta":"அரிசி""#,
            #", "printed_mrp_paise":null, "label_en":"Line\u0085break", "label_ta":"அரிசி""#,
            #", "printed_mrp_paise":null, "label_en":"\#(String(repeating: "🌾", count: 1_001))", "label_ta":"அரிசி""#,
        ]
        for fields in invalidFields {
            let row = item(includesAliases: true, packDetails: fields, lotDates: emptyLotDates)
            let invalid = StorefrontClient(baseURL: origin, key: "sb_publishable_fixture") { request in
                XCTAssertEqual(request.url?.lastPathComponent, "storefront_catalog_v5")
                return try self.response(request, status: 200, body: "[\(row)]")
            }
            do {
                _ = try await invalid.catalog(accessToken: "fixture")
                XCTFail("An invalid pack details response should surface its error")
            } catch is DecodingError {}
        }
    }

    func testInvalidLotDatesDoNotFallBack() async throws {
        for dates in [
            #", "expiry_kind":null, "printed_expiry":null"#,
            #", "expiry_kind":"use_by", "printed_expiry":"2027-02-29", "printed_best_before":null"#,
            #", "expiry_kind":"expiry", "printed_expiry":"2028-13", "printed_best_before":null"#,
            #", "expiry_kind":null, "printed_expiry":"2028-02", "printed_best_before":null"#,
            #", "expiry_kind":"best_before", "printed_expiry":"2028-02", "printed_best_before":null"#,
            #", "expiry_kind":null, "printed_expiry":null, "printed_best_before":"2028-02\n""#,
        ] {
            let row = item(includesAliases: true, packDetails: emptyPack, lotDates: dates)
            let client = StorefrontClient(baseURL: origin, key: "sb_publishable_fixture") { request in
                XCTAssertEqual(request.url?.lastPathComponent, "storefront_catalog_v5")
                return try self.response(request, status: 200, body: "[\(row)]")
            }
            do {
                _ = try await client.catalog()
                XCTFail("An invalid lot date should surface its error")
            } catch is DecodingError {}
        }
    }

    private func item(artwork: String? = nil, includesAliases: Bool = false, packDetails: String = "", lotDates: String = "") -> String {
        let image = artwork.map { ",\"image_url\":\($0)" } ?? ""
        let aliases = includesAliases ? #", "aliases_en":["South Indian rice"], "aliases_ta":["சோறு அரிசி"]"# : ""
        return """
        {"id":"a4a44d19-005f-4ebd-a550-b2eb49f1d401","slug":"ponni-rice","name_en":"Ponni rice",
        "name_ta":"பொன்னி அரிசி","pack_size":"1 kg","price_paise":7900,"category":"pantry"\(image)\(aliases)\(packDetails)\(lotDates)}
        """
    }

    private func response(_ request: URLRequest, status: Int, body: String) throws -> (Data, URLResponse) {
        let response = try XCTUnwrap(HTTPURLResponse(
            url: try XCTUnwrap(request.url), statusCode: status, httpVersion: nil, headerFields: nil
        ))
        return (Data(body.utf8), response)
    }
}
