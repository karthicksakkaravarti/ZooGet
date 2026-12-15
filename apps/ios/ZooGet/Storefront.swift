import CoreLocation
import Foundation

enum Category: String, CaseIterable, Decodable, Identifiable {
    case all, pantry, produce, household

    var id: String { rawValue }
}

enum LotExpiryKind: String, Decodable {
    case expiry
    case useBy = "use_by"
}

struct Product: Decodable, Identifiable {
    let id: String
    let slug: String?
    let nameEn: String
    let nameTa: String
    let packSize: String
    let pricePaise: Int
    let category: Category
    let imageURL: URL?
    let aliasesEn: [String]
    let aliasesTa: [String]
    let printedMRPPaise: Int?
    let labelEn: String?
    let labelTa: String?
    let expiryKind: LotExpiryKind?
    let printedExpiry: String?
    let printedBestBefore: String?

    enum CodingKeys: String, CodingKey {
        case id, slug
        case nameEn = "name_en"
        case nameTa = "name_ta"
        case packSize = "pack_size"
        case pricePaise = "price_paise"
        case category
        case imageURL = "image_url"
        case aliasesEn = "aliases_en"
        case aliasesTa = "aliases_ta"
        case printedMRPPaise = "printed_mrp_paise"
        case labelEn = "label_en"
        case labelTa = "label_ta"
        case expiryKind = "expiry_kind"
        case printedExpiry = "printed_expiry"
        case printedBestBefore = "printed_best_before"
    }

    init(from decoder: Decoder) throws {
        try self.init(from: decoder, requiresAliases: false, requiresPackDetails: false)
    }

    fileprivate init(from decoder: Decoder, requiresAliases: Bool, requiresPackDetails: Bool, requiresLotDates: Bool = false) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        id = try fields.decode(String.self, forKey: .id)
        slug = try? fields.decode(String.self, forKey: .slug)
        nameEn = try fields.decode(String.self, forKey: .nameEn)
        nameTa = try fields.decode(String.self, forKey: .nameTa)
        packSize = try fields.decode(String.self, forKey: .packSize)
        pricePaise = try fields.decode(Int.self, forKey: .pricePaise)
        category = try fields.decode(Category.self, forKey: .category)
        imageURL = (try? fields.decode(String.self, forKey: .imageURL)).flatMap(Self.validImageURL)
        aliasesEn = try Self.decodeAliases(fields, forKey: .aliasesEn, required: requiresAliases)
        aliasesTa = try Self.decodeAliases(fields, forKey: .aliasesTa, required: requiresAliases)
        if requiresPackDetails {
            // Decoding Optional directly distinguishes a required nullable key from an absent key.
            printedMRPPaise = try fields.decode(Int?.self, forKey: .printedMRPPaise)
            if let printedMRPPaise, printedMRPPaise < pricePaise || printedMRPPaise > Int(Int32.max) {
                throw DecodingError.dataCorruptedError(forKey: .printedMRPPaise, in: fields, debugDescription: "Invalid printed MRP")
            }
            labelEn = try Self.decodePackLabel(fields, forKey: .labelEn)
            labelTa = try Self.decodePackLabel(fields, forKey: .labelTa)
            guard (labelEn == nil) == (labelTa == nil) else {
                throw DecodingError.dataCorruptedError(forKey: .labelTa, in: fields, debugDescription: "Incomplete product pack labels")
            }
        } else {
            printedMRPPaise = nil
            labelEn = nil
            labelTa = nil
        }
        if requiresLotDates {
            expiryKind = try fields.decode(LotExpiryKind?.self, forKey: .expiryKind)
            printedExpiry = try Self.decodeLotDate(fields, forKey: .printedExpiry)
            printedBestBefore = try Self.decodeLotDate(fields, forKey: .printedBestBefore)
            guard (expiryKind == nil) == (printedExpiry == nil) else {
                throw DecodingError.dataCorruptedError(forKey: .expiryKind, in: fields, debugDescription: "Incomplete printed expiry")
            }
        } else {
            expiryKind = nil
            printedExpiry = nil
            printedBestBefore = nil
        }
    }

    private static func decodeAliases(
        _ fields: KeyedDecodingContainer<CodingKeys>, forKey key: CodingKeys, required: Bool
    ) throws -> [String] {
        let aliases = try required ? fields.decode([String].self, forKey: key) :
            fields.decodeIfPresent([String].self, forKey: key) ?? []
        let normalized = aliases.map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
        }
        guard aliases.count <= 8,
              !aliases.contains(where: { $0.unicodeScalars.contains { $0.properties.generalCategory == .control } }),
              normalized.allSatisfy({ !$0.isEmpty && $0.unicodeScalars.count <= 80 }) else {
            throw DecodingError.dataCorruptedError(forKey: key, in: fields, debugDescription: "Invalid product aliases")
        }
        return normalized
    }

    private static func decodePackLabel(_ fields: KeyedDecodingContainer<CodingKeys>, forKey key: CodingKeys) throws -> String? {
        guard let label = try fields.decode(String?.self, forKey: key) else { return nil }
        let whitespace = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}"))
        guard !label.trimmingCharacters(in: whitespace).isEmpty,
              label.unicodeScalars.count <= 1_000,
              label.utf8.elementsEqual(label.precomposedStringWithCanonicalMapping.utf8),
              !label.unicodeScalars.contains(where: {
                  $0.properties.generalCategory == .control && $0 != "\n" && $0 != "\t"
              }) else {
            throw DecodingError.dataCorruptedError(forKey: key, in: fields, debugDescription: "Invalid product pack label")
        }
        return label
    }

    private static func decodeLotDate(_ fields: KeyedDecodingContainer<CodingKeys>, forKey key: CodingKeys) throws -> String? {
        guard let value = try fields.decode(String?.self, forKey: key) else { return nil }
        guard value.range(of: #"\A[0-9]{4}-[0-9]{2}(-[0-9]{2})?\z"#, options: .regularExpression) != nil else {
            throw DecodingError.dataCorruptedError(forKey: key, in: fields, debugDescription: "Invalid printed lot date")
        }
        let parts = value.split(separator: "-").compactMap { Int($0) }
        let components = DateComponents(year: parts[0], month: parts[1], day: parts.count == 3 ? parts[2] : 1)
        guard parts[0] > 0, components.isValidDate(in: Calendar(identifier: .gregorian)) else {
            throw DecodingError.dataCorruptedError(forKey: key, in: fields, debugDescription: "Invalid printed lot date")
        }
        return value
    }

    private init(id: String, nameEn: String, nameTa: String, packSize: String, pricePaise: Int, category: Category) {
        self.id = id
        slug = id
        self.nameEn = nameEn
        self.nameTa = nameTa
        self.packSize = packSize
        self.pricePaise = pricePaise
        self.category = category
        imageURL = nil
        aliasesEn = []
        aliasesTa = []
        printedMRPPaise = nil
        labelEn = nil
        labelTa = nil
        expiryKind = nil
        printedExpiry = nil
        printedBestBefore = nil
    }

    static func filtered(_ products: [Product], category: Category, search: String) -> [Product] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
        return products.filter { product in
            guard category == .all || product.category == category else { return false }
            return query.isEmpty || ([product.nameEn, product.nameTa, product.packSize] + product.aliasesEn + product.aliasesTa)
                .contains { $0.precomposedStringWithCanonicalMapping.localizedStandardContains(query) }
        }
    }

    private static func validImageURL(_ value: String) -> URL? {
        let pattern = #"\Ahttps://(?:[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z]{2,63}/(?:[A-Za-z0-9._~!$&'()*+,;=:@/-]|%[A-Fa-f0-9]{2})+\z"#
        guard value.utf8.count <= 512,
              value.range(of: pattern, options: .regularExpression) != nil,
              let url = URL(string: value, encodingInvalidCharacters: false),
              let suffix = url.host()?.lowercased().split(separator: ".").last,
              !["local", "localhost", "internal"].contains(suffix) else { return nil }
        return url
    }

    static let samples = [
        Product(id: "ponni-rice", nameEn: "Ponni rice", nameTa: "பொன்னி அரிசி", packSize: "1 kg", pricePaise: 7_900, category: .pantry),
        Product(id: "toor-dal", nameEn: "Toor dal", nameTa: "துவரம் பருப்பு", packSize: "500 g", pricePaise: 8_900, category: .pantry),
        Product(id: "tomatoes", nameEn: "Tomatoes", nameTa: "தக்காளி", packSize: "500 g", pricePaise: 2_800, category: .produce),
        Product(id: "bananas", nameEn: "Robusta bananas", nameTa: "பச்சை வாழைப்பழம்", packSize: "6 pcs", pricePaise: 4_800, category: .produce),
        Product(id: "dishwashing-bar", nameEn: "Dishwashing bar", nameTa: "பாத்திரம் தேய்க்கும் சோப்பு", packSize: "200 g", pricePaise: 2_500, category: .household),
        Product(id: "handwash", nameEn: "Handwash refill", nameTa: "கை கழுவும் திரவம்", packSize: "200 mL", pricePaise: 4_900, category: .household)
    ]
}

enum StorefrontConfiguration {
    case preview
    case unavailable
    case connected(StorefrontClient)

    static func read(bundle: Bundle = .main) -> Self {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--uitest") { return .preview }
        if ProcessInfo.processInfo.arguments.contains("--uitest-unavailable") { return .unavailable }
        if let fixture = StorefrontFixture.client { return .connected(fixture) }
        #endif

        let urlString = (bundle.object(forInfoDictionaryKey: "ZooGetSupabaseURL") as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let key = (bundle.object(forInfoDictionaryKey: "ZooGetSupabasePublishableKey") as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if urlString.isEmpty && key.isEmpty { return .preview }

        guard var url = URLComponents(string: urlString), url.scheme == "https", url.host != nil,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              url.path.isEmpty || url.path == "/", key.hasPrefix("sb_publishable_"),
              key.count > "sb_publishable_".count else {
            return .unavailable
        }

        url.path = ""
        guard let baseURL = url.url else { return .unavailable }
        let allowsTestCheckout = bundle.object(forInfoDictionaryKey: "ZooGetStagingTestCheckout") as? String == "1"
        let allowsRazorpayCheckout = bundle.object(forInfoDictionaryKey: "ZooGetStagingRazorpayCheckout") as? String == "1"
        let deliveryAddressOptIn = bundle.object(forInfoDictionaryKey: "ZooGetDeliveryAddress") as? String == "1"
        let pilotQuoteProjectURL = bundle.object(forInfoDictionaryKey: "ZooGetPilotQuoteProjectURL") as? String
        let pilotPaymentOptIn = bundle.object(forInfoDictionaryKey: "ZooGetRazorpayPilotCheckout") as? String == "1"
        let stagingOrderCancellationOptIn = bundle.object(forInfoDictionaryKey: "ZooGetStagingOrderCancellation") as? String == "1"
        let stagingItemRefundsOptIn = bundle.object(forInfoDictionaryKey: "ZooGetStagingItemRefunds") as? String == "1"
        let stagingOrderAftercareOptIn = bundle.object(forInfoDictionaryKey: "ZooGetStagingOrderAftercare") as? String == "1"
        let pilotOrderAftercareOptIn = bundle.object(forInfoDictionaryKey: "ZooGetPilotOrderAftercare") as? String == "1"
        let pilotOrderCancellationOptIn = bundle.object(forInfoDictionaryKey: "ZooGetPilotOrderCancellation") as? String == "1"
        return .connected(StorefrontClient(
            baseURL: baseURL, key: key, stagingTestCheckoutOptIn: allowsTestCheckout,
            stagingRazorpayCheckoutOptIn: allowsRazorpayCheckout, deliveryAddressOptIn: deliveryAddressOptIn,
            stagingOrderCancellationOptIn: stagingOrderCancellationOptIn, stagingItemRefundsOptIn: stagingItemRefundsOptIn,
            stagingOrderAftercareOptIn: stagingOrderAftercareOptIn, pilotQuoteProjectURL: pilotQuoteProjectURL,
            pilotPaymentOptIn: pilotPaymentOptIn, pilotOrderAftercareOptIn: pilotOrderAftercareOptIn,
            pilotOrderCancellationOptIn: pilotOrderCancellationOptIn
        ))
    }
}

struct StorefrontClient {
    let baseURL: URL
    let key: String
    let allowsStagingTestCheckout: Bool
    let allowsDeliveryAddress: Bool
    let allowsPilotQuote: Bool
    let allowsStagingOrderCancellation: Bool
    let allowsStagingItemRefunds: Bool
    let allowsStagingOrderAftercare: Bool
    let allowsPilotOrderAftercare: Bool
    let allowsPilotOrderCancellation: Bool
    var allowsOrderAftercare: Bool { allowsStagingOrderAftercare || allowsPilotOrderAftercare }
    var allowsOrderCancellation: Bool { allowsStagingOrderCancellation || allowsPilotOrderCancellation }
    let razorpayPaymentClient: RazorpayPaymentClient
    private let transport: (URLRequest) async throws -> (Data, URLResponse)

    init(
        baseURL: URL,
        key: String,
        stagingTestCheckoutOptIn: Bool = false,
        stagingRazorpayCheckoutOptIn: Bool = false,
        deliveryAddressOptIn: Bool = false,
        stagingOrderCancellationOptIn: Bool = false,
        stagingItemRefundsOptIn: Bool = false,
        stagingOrderAftercareOptIn: Bool = false,
        pilotQuoteProjectURL: String? = nil,
        pilotPaymentOptIn: Bool = false,
        pilotOrderAftercareOptIn: Bool = false,
        pilotOrderCancellationOptIn: Bool = false,
        transport: @escaping (URLRequest) async throws -> (Data, URLResponse) = { try await ZooGetHTTPTransport.session.data(for: $0) }
    ) {
        self.baseURL = baseURL
        self.key = key
        let isZooGetStaging = baseURL.absoluteString == "https://ylmsejecbgavymaqscjt.supabase.co"
        allowsStagingTestCheckout = stagingTestCheckoutOptIn && isZooGetStaging
        allowsPilotQuote = !isZooGetStaging &&
            pilotQuoteProjectURL?.trimmingCharacters(in: .whitespacesAndNewlines) == baseURL.absoluteString &&
            baseURL.absoluteString.range(of: #"\Ahttps://[a-z0-9]{20}\.supabase\.co\z"#, options: .regularExpression) != nil
        allowsDeliveryAddress = (deliveryAddressOptIn && isZooGetStaging) || allowsPilotQuote
        let usesPublishableKey = key.hasPrefix("sb_publishable_") && key.count > "sb_publishable_".count
        let usesStagingPublishableKey = isZooGetStaging && usesPublishableKey
        allowsStagingOrderCancellation = stagingOrderCancellationOptIn && usesStagingPublishableKey
        allowsStagingItemRefunds = stagingItemRefundsOptIn && usesStagingPublishableKey
        allowsStagingOrderAftercare = stagingOrderAftercareOptIn && usesStagingPublishableKey
        allowsPilotOrderAftercare = pilotOrderAftercareOptIn && allowsPilotQuote && usesPublishableKey
        allowsPilotOrderCancellation = pilotOrderCancellationOptIn && allowsPilotOrderAftercare
        razorpayPaymentClient = RazorpayPaymentClient(
            baseURL: baseURL, key: key,
            optedIn: allowsPilotQuote ? pilotPaymentOptIn : stagingRazorpayCheckoutOptIn,
            pilotProjectURL: pilotQuoteProjectURL, transport: transport
        )
        self.transport = transport
    }

    #if ZOOGET_HOME_LAYOUT
    func publishedHome(accessToken: String) async throws -> PublishedHome {
        try await rpc("storefront_home_v1", ["p_hub_slug": "ramanathapuram-city-center"], accessToken: accessToken)
    }
    #endif

    func catalog(accessToken: String? = nil) async throws -> [Product] {
        let parameters = ["p_hub_slug": "ramanathapuram-city-center"]
        let products: [Product]
        do {
            let rows: [DatedCatalogProduct] = try await rpc("storefront_catalog_v5", parameters, accessToken: accessToken)
            products = rows.map(\.product)
        } catch StorefrontError.catalogVersionUnavailable {
            do {
                let rows: [PackDetailsCatalogProduct] = try await rpc("storefront_catalog_v4", parameters, accessToken: accessToken)
                products = rows.map(\.product)
            } catch StorefrontError.catalogVersionUnavailable {
                products = try await legacyCatalog(parameters, accessToken: accessToken)
            }
        }
        guard products.allSatisfy({ product in
            !product.id.isEmpty && !product.nameEn.isEmpty && !product.nameTa.isEmpty &&
                !product.packSize.isEmpty && product.pricePaise > 0 &&
                product.pricePaise <= Int(Int32.max) && product.category != .all
        }), Set(products.map(\.id)).count == products.count else {
            throw StorefrontError.invalidResponse
        }
        return products
    }

    private func legacyCatalog(_ parameters: [String: String], accessToken: String?) async throws -> [Product] {
        do {
            let rows: [AliasCatalogProduct] = try await rpc("storefront_catalog_v3", parameters, accessToken: accessToken)
            return rows.map(\.product)
        } catch StorefrontError.catalogVersionUnavailable {
            do {
                return try await rpc("storefront_catalog_v2", parameters, accessToken: accessToken)
            } catch StorefrontError.catalogVersionUnavailable {
                return try await rpc("storefront_catalog_v1", parameters, accessToken: accessToken)
            }
        }
    }

    func isServiceable(at coordinate: CLLocationCoordinate2D, accessToken: String? = nil) async throws -> Bool {
        guard CLLocationCoordinate2DIsValid(coordinate) else { return false }
        let rows: [Serviceability] = try await rpc("check_serviceability_v1", [
            "p_latitude": coordinate.latitude,
            "p_longitude": coordinate.longitude
        ], accessToken: accessToken)
        guard rows.count == 1, let row = rows.first else { throw StorefrontError.invalidResponse }
        return row.serviceable
    }

    func reserve(_ attempt: CheckoutAttempt, accessToken: String) async throws -> CheckoutReservation {
        guard !accessToken.isEmpty else { throw StorefrontError.requestFailed }
        guard attempt.validLocation else { throw CheckoutNotice.outsideZone }
        guard let quantities = attempt.quantities else { throw CheckoutNotice.invalidBasket }
        guard allowsDeliveryAddress == (attempt.deliveryAddress != nil) else { throw CheckoutNotice.invalidDeliveryAddress }
        let function = allowsDeliveryAddress ? "reserve_checkout_v2" : "reserve_checkout_v1"
        let rows: [CheckoutReservation] = try await rpc(function, attempt, accessToken: accessToken)
        guard rows.count == 1, let reservation = rows.first, reservation.matches(quantities),
              reservation.deliveryAddress == attempt.deliveryAddress else {
            throw StorefrontError.invalidResponse
        }
        return reservation
    }

    func release(_ reservationID: UUID, accessToken: String) async throws -> Bool {
        guard !accessToken.isEmpty else { throw StorefrontError.requestFailed }
        return try await rpc("release_checkout_v1", ["p_reservation_id": reservationID], accessToken: accessToken)
    }

    func reviewPilotQuote(
        for reservation: CheckoutReservation, accepting offer: PilotCheckoutQuote? = nil, accessToken: String
    ) async throws -> PilotCheckoutQuote {
        guard allowsPilotQuote, !accessToken.isEmpty, reservation.deliveryAddress != nil else {
            throw PilotCheckoutQuoteError.unavailable
        }
        guard reservation.expiresAt > .now else { throw PilotCheckoutQuoteError.expired }
        var parameters = ["p_reservation_id": reservation.id]
        if let offer {
            guard offer.acceptedAt == nil, offer.matches(reservation) else { throw PilotCheckoutQuoteError.unavailable }
            parameters["p_quote_id"] = offer.id
        }
        let quote: PilotCheckoutQuote = try await rpc(
            offer == nil ? "customer_checkout_quote_v1" : "accept_checkout_quote_v1", parameters, accessToken: accessToken
        )
        guard quote.expiresAt > .now, reservation.expiresAt > .now else { throw PilotCheckoutQuoteError.expired }
        guard quote.matches(reservation), offer.map({ quote.isAcceptance(of: $0) }) ?? true else {
            throw StorefrontError.invalidResponse
        }
        return quote
    }

    func placeStagingTestOrder(_ attempt: StagingTestOrderAttempt, accessToken: String) async throws -> StagingTestOrder {
        guard allowsStagingTestCheckout, !accessToken.isEmpty else { throw StorefrontError.requestFailed }
        let endpoint = baseURL.appending(path: "functions/v1/staging-test-checkout")
        var request = URLRequest(url: endpoint, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(key, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONEncoder().encode(["reservationId": attempt.reservationID])
        let (data, response) = try await transport(request)

        guard let http = response as? HTTPURLResponse else { throw StorefrontError.requestFailed }
        guard http.statusCode == 200 else {
            if [400, 403, 409].contains(http.statusCode),
               let failure = try? JSONDecoder().decode(RPCErrorCode.self, from: data),
               let notice = StagingTestOrderNotice(rawValue: failure.code) {
                throw notice
            }
            throw StorefrontError.requestFailed
        }
        let result = try JSONDecoder().decode(StagingTestOrder.self, from: data)
        guard result.matches(attempt) else { throw StorefrontError.invalidResponse }
        return result
    }

    func orders(accessToken: String) async throws -> [CustomerOrder] {
        guard !accessToken.isEmpty else { throw StorefrontError.requestFailed }
        let function: String
        if allowsPilotOrderCancellation {
            function = "customer_pilot_orders_v1"
        } else if allowsStagingItemRefunds {
            function = "customer_orders_v5"
        } else if allowsStagingOrderCancellation {
            function = "customer_orders_v4"
        } else {
            function = allowsDeliveryAddress ? "customer_orders_v3" : "customer_orders_v2"
        }
        let orders: [CustomerOrder] = try await rpc(function, [String: String](), accessToken: accessToken)
        guard orders.count <= 25, Set(orders.map(\.id)).count == orders.count,
              orders.allSatisfy({ $0.usesPilotCancellation == allowsPilotOrderCancellation }) else {
            throw StorefrontError.invalidResponse
        }
        return orders
    }

    func receipt(for orderID: UUID, accessToken: String) async throws -> CustomerOrderReceipt? {
        guard allowsOrderAftercare else { throw CustomerOrderAftercareError.unavailable }
        guard !accessToken.isEmpty else { throw CustomerOrderAftercareError.forbidden }
        let function = allowsPilotOrderAftercare ? "customer_pilot_order_receipt_v1" : "customer_order_receipt_v1"
        let receipt: CustomerOrderReceipt? = try await rpc(
            function, ["p_order_id": orderID], accessToken: accessToken
        )
        if let receipt, receipt.orderID != orderID || (receipt.kind == .razorpayLive) != allowsPilotOrderAftercare {
            throw StorefrontError.invalidResponse
        }
        return receipt
    }

    func deliveryTarget(
        for order: CustomerOrder, receipt: CustomerOrderReceipt, accessToken: String
    ) async throws -> CustomerDeliveryTarget? {
        guard allowsOrderAftercare, !accessToken.isEmpty, CustomerDeliveryTarget.isActive(order.status),
              receipt.orderID == order.id, receipt.status == order.status,
              receipt.createdAt == order.createdAt, receipt.subtotalPaise == order.subtotalPaise,
              receipt.fulfillmentNotice == nil,
              (receipt.kind == .razorpayLive) == allowsPilotOrderAftercare else { return nil }
        let target: CustomerDeliveryTarget? = try await rpc(
            "customer_delivery_target_v1", ["p_order_id": order.id], accessToken: accessToken
        )
        guard let target else { return nil }
        guard target.orderID == order.id, target.status == order.status,
              target.mode == receipt.kind, target.observedAt >= order.createdAt else {
            throw StorefrontError.invalidResponse
        }
        return target
    }

    func openSupport(
        for orderID: UUID, category: CustomerOrderSupportCategory, requestID: UUID, accessToken: String
    ) async throws -> CustomerOrderSupportTicket {
        guard allowsOrderAftercare else { throw CustomerOrderAftercareError.unavailable }
        guard !accessToken.isEmpty else { throw CustomerOrderAftercareError.forbidden }
        let function = allowsPilotOrderAftercare ? "customer_open_pilot_order_support_v1" : "customer_open_order_support_v1"
        let rows: [CustomerOrderSupportTicket] = try await rpc(function, [
            "p_order_id": orderID.uuidString.lowercased(),
            "p_category": category.rawValue,
            "p_request_id": requestID.uuidString.lowercased()
        ], accessToken: accessToken)
        guard rows.count == 1, let ticket = rows.first, ticket.orderID == orderID, ticket.category == category else {
            throw StorefrontError.invalidResponse
        }
        return ticket
    }

    func updateCancellation(
        _ action: CustomerCancellationAction, for order: CustomerOrder, accessToken: String
    ) async throws -> CustomerOrderRefund {
        guard allowsOrderCancellation, order.usesPilotCancellation == allowsPilotOrderCancellation else {
            throw CustomerCancellationError.disabled
        }
        guard !accessToken.isEmpty else { throw StorefrontError.requestFailed }
        let function = allowsPilotOrderCancellation ? "pilot-order-cancellation" : "staging-order-cancellation"
        let endpoint = baseURL.appending(path: "functions/v1/\(function)")
        var request = URLRequest(url: endpoint, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(key, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONEncoder().encode(CancellationRequest(action: action, orderId: order.id))
        let (data, response) = try await transport(request)
        guard let http = response as? HTTPURLResponse else { throw StorefrontError.requestFailed }
        guard http.statusCode == 200 else {
            if let issue = try? JSONDecoder().decode(RPCErrorCode.self, from: data),
               let failure = CustomerCancellationError(rawValue: issue.code) {
                throw failure
            }
            throw StorefrontError.requestFailed
        }
        let result = try JSONDecoder().decode(CancellationResponse.self, from: data)
        guard result.orderId == order.id, result.status == .cancelled else { throw StorefrontError.invalidResponse }
        if allowsPilotOrderCancellation {
            let expected = order.refund?.amountPaise ?? (action == .cancel ? order.fullRefundAmountPaise : nil)
            guard let expected, let cancelledAt = result.cancelledAt,
                  let timestamp = CheckoutReservation.parseTimestamp(cancelledAt), timestamp >= order.createdAt,
                  let refund = CustomerOrderRefund(
                    pilotStatus: result.refundStatus, amountPaise: result.refundAmountPaise,
                    merchandisePaise: order.subtotalPaise, expectedAmount: expected
                  ) else { throw StorefrontError.invalidResponse }
            return refund
        }
        guard let refund = CustomerOrderRefund(
            status: result.refundStatus, amountPaise: result.refundAmountPaise, subtotalPaise: order.subtotalPaise
        ) else { throw StorefrontError.invalidResponse }
        return refund
    }

    func deliveryPIN(for orderID: UUID, accessToken: String) async throws -> String? {
        guard !accessToken.isEmpty else { throw StorefrontError.requestFailed }
        let pin: String? = try await rpc(
            "get_order_delivery_pin_v1", ["p_order_id": orderID], accessToken: accessToken
        )
        if let pin, pin.utf8.count != 6 || pin.utf8.contains(where: { !(48...57).contains($0) }) {
            throw StorefrontError.invalidResponse
        }
        return pin
    }

    private func rpc<Response: Decodable, Parameters: Encodable>(
        _ function: String,
        _ parameters: Parameters,
        accessToken: String? = nil
    ) async throws -> Response {
        let endpoint = baseURL.appending(path: "rest/v1/rpc").appending(path: function)
        var request = URLRequest(url: endpoint, timeoutInterval: 8)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(key, forHTTPHeaderField: "apikey")
        if let accessToken {
            request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try JSONEncoder().encode(parameters)

        let (data, response) = try await transport(request)
        guard let http = response as? HTTPURLResponse else { throw StorefrontError.requestFailed }
        if !(200..<300).contains(http.statusCode) {
            if ["storefront_catalog_v5", "storefront_catalog_v4", "storefront_catalog_v3", "storefront_catalog_v2"].contains(function), http.statusCode == 404,
               let issue = try? JSONDecoder().decode(RPCErrorCode.self, from: data), issue.code == "PGRST202" {
                throw StorefrontError.catalogVersionUnavailable
            }
            if ["customer_checkout_quote_v1", "accept_checkout_quote_v1"].contains(function),
               let issue = try? JSONDecoder().decode(RPCError.self, from: data),
               issue.code == "P0001", issue.message == "reservation_expired" {
                throw PilotCheckoutQuoteError.expired
            }
            if ["customer_order_receipt_v1", "customer_open_order_support_v1",
                "customer_pilot_order_receipt_v1", "customer_open_pilot_order_support_v1"].contains(function) {
                if http.statusCode == 401 || http.statusCode == 403 { throw CustomerOrderAftercareError.forbidden }
                if let issue = try? JSONDecoder().decode(RPCError.self, from: data) {
                    if http.statusCode == 404, issue.code == "PGRST202" { throw CustomerOrderAftercareError.unavailable }
                    if issue.code == "P0001", let error = CustomerOrderAftercareError(rawValue: issue.message) {
                        throw error
                    }
                }
            }
            if ["customer_orders_v2", "customer_orders_v3", "customer_orders_v4", "customer_orders_v5",
                "customer_pilot_orders_v1"].contains(function),
               http.statusCode == 404,
               let issue = try? JSONDecoder().decode(RPCError.self, from: data), issue.code == "PGRST202" {
                throw CustomerOrdersError.unavailable
            }
            if ["reserve_checkout_v1", "reserve_checkout_v2", "release_checkout_v1"].contains(function),
               let issue = try? JSONDecoder().decode(RPCError.self, from: data) {
                if issue.code == "P0001", let notice = CheckoutNotice(rawValue: issue.message), notice != .released {
                    throw notice
                }
                // Before migrations reach a hosted environment, PostgREST reports a missing RPC.
                if http.statusCode == 404, issue.code == "PGRST202" { throw CheckoutNotice.checkoutClosed }
            }
            throw StorefrontError.requestFailed
        }
        return try JSONDecoder().decode(Response.self, from: data)
    }

    private struct RPCError: Decodable {
        let code: String
        let message: String
    }

    private struct AliasCatalogProduct: Decodable {
        let product: Product

        init(from decoder: Decoder) throws {
            product = try Product(from: decoder, requiresAliases: true, requiresPackDetails: false)
        }
    }

    #if ZOOGET_WINTER_CATALOG
    static func winterProducts(from json: String) -> [Product] {
        (try? JSONDecoder().decode([DatedCatalogProduct].self, from: Data(json.utf8)).map(\.product)) ?? []
    }
    #endif

    private struct DatedCatalogProduct: Decodable {
        let product: Product

        init(from decoder: Decoder) throws {
            product = try Product(from: decoder, requiresAliases: true, requiresPackDetails: true, requiresLotDates: true)
        }
    }

    private struct PackDetailsCatalogProduct: Decodable {
        let product: Product

        init(from decoder: Decoder) throws {
            product = try Product(from: decoder, requiresAliases: true, requiresPackDetails: true)
        }
    }

    private struct Serviceability: Decodable { let serviceable: Bool }
    private struct RPCErrorCode: Decodable {
        let code: String
    }
    private struct CancellationRequest: Encodable {
        let action: CustomerCancellationAction
        let orderId: UUID
    }
    private struct CancellationResponse: Decodable {
        let orderId: UUID
        let status: CustomerOrder.Status
        let refundStatus: CustomerOrderRefund.Status
        let refundAmountPaise: Int
        let cancelledAt: String?
    }
    private enum StorefrontError: Error { case invalidResponse, requestFailed, catalogVersionUnavailable }
}
