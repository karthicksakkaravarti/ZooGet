import Foundation

struct DeliveryOrder: Decodable, Identifiable {
    enum Status: String, Decodable {
        case confirmed, picking, packed, outForDelivery = "out_for_delivery", delivered
    }

    let id: UUID
    let status: Status
    let createdAt: Date
    let updatedAt: Date
    let subtotalPaise: Int
    let items: [CheckoutReservation.Item]
    let riderID: UUID?
    let isTestOrder: Bool
    let isPaidPilotOrder: Bool
    let recallHold: Bool
    let lotDateHold: Bool
    let stockHold: Bool
    let latitude: Double?
    let longitude: Double?
    let deliveryAddress: DeliveryAddressDetails?
    let canConfirmDelivery: Bool

    var reference: String { "#" + id.uuidString.prefix(8) }

    private enum CodingKeys: String, CodingKey {
        case id = "order_id"
        case status, items, latitude, longitude
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case subtotalPaise = "subtotal_paise"
        case riderID = "rider_id"
        case isTestOrder = "is_test_order"
        case isPaidPilotOrder = "is_paid_pilot_order"
        case recallHold = "recall_hold"
        case lotDateHold = "lot_date_hold"
        case stockHold = "stock_discrepancy"
        case deliveryAddress = "delivery_address"
        case allowedActions = "allowed_actions"
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        let lines = try fields.decode([CheckoutReservation.Item].self, forKey: .items)
        let subtotal = try fields.decode(Int.self, forKey: .subtotalPaise)
        guard (1...50).contains(lines.count), Set(lines.map(\.id)).count == lines.count,
              lines.allSatisfy({ (1...99).contains($0.quantity) && (1...Int(Int32.max)).contains($0.unitPricePaise) }),
              lines.reduce(0, { $0 + $1.quantity * $1.unitPricePaise }) == subtotal else {
            throw DecodingError.dataCorruptedError(forKey: .items, in: fields, debugDescription: "Invalid delivery item totals")
        }
        let latitude = try fields.decodeIfPresent(Double.self, forKey: .latitude)
        let longitude = try fields.decodeIfPresent(Double.self, forKey: .longitude)
        switch (latitude, longitude) {
        case (nil, nil):
            break
        case let (latitude?, longitude?) where (-90...90).contains(latitude) && (-180...180).contains(longitude):
            break
        default:
            throw DecodingError.dataCorruptedError(forKey: .latitude, in: fields, debugDescription: "Invalid delivery coordinates")
        }
        id = try fields.decode(UUID.self, forKey: .id)
        status = try fields.decode(Status.self, forKey: .status)
        createdAt = try fields.decode(Date.self, forKey: .createdAt)
        updatedAt = try fields.decode(Date.self, forKey: .updatedAt)
        subtotalPaise = subtotal
        items = lines
        riderID = try fields.decodeIfPresent(UUID.self, forKey: .riderID)
        let testOrder = try fields.decodeIfPresent(Bool.self, forKey: .isTestOrder)
        isTestOrder = testOrder ?? false
        let paidPilot = try fields.decodeIfPresent(Bool.self, forKey: .isPaidPilotOrder)
        isPaidPilotOrder = testOrder == false && paidPilot == true
        recallHold = try fields.decodeIfPresent(Bool.self, forKey: .recallHold) ?? false
        lotDateHold = try fields.decodeIfPresent(Bool.self, forKey: .lotDateHold) ?? false
        stockHold = try fields.decodeIfPresent(Bool.self, forKey: .stockHold) ?? false
        self.latitude = latitude
        self.longitude = longitude
        deliveryAddress = try fields.decodeIfPresent(DeliveryAddressDetails.self, forKey: .deliveryAddress)
        if deliveryAddress != nil && latitude == nil {
            throw DecodingError.dataCorruptedError(forKey: .deliveryAddress, in: fields, debugDescription: "Delivery address has no pin")
        }
        let actions = try fields.decode([String].self, forKey: .allowedActions)
        canConfirmDelivery = status == .outForDelivery && !recallHold && !lotDateHold && !stockHold && actions.contains("deliver")
    }
}

struct DeliveryClient {
    typealias Transport = (URLRequest) async throws -> (Data, URLResponse)

    enum Failure: Error, Equatable {
        case forbidden, sessionExpired, invalidPIN, lockedPIN, staleOrder, recallHold, lotDateHold, invalidRequest, requestFailed
    }

    enum Mode: Equatable { case staging, paidPilot }

    static let stagingOrigin = "https://ylmsejecbgavymaqscjt.supabase.co"
    static let hub = "ramanathapuram-city-center"

    let baseURL: URL
    let mode: Mode?
    private let key: String
    private let transport: Transport

    var isPaidPilot: Bool { mode == .paidPilot }
    var handoffNamespace: String? { isPaidPilot ? baseURL.host() : nil }

    init(
        baseURL: URL,
        key: String,
        stagingEmailOptIn: Bool = true,
        paidPilotOptIn: Bool = false,
        pilotProjectURL: String? = nil,
        transport: @escaping Transport = { try await ZooGetHTTPTransport.session.data(for: $0) }
    ) {
        self.baseURL = baseURL
        self.key = key
        self.transport = transport
        let origin = baseURL.absoluteString
        if !key.hasPrefix("sb_publishable_") || key.count <= "sb_publishable_".count {
            mode = nil
        } else if stagingEmailOptIn && !paidPilotOptIn && origin == Self.stagingOrigin {
            mode = .staging
        } else if paidPilotOptIn && !stagingEmailOptIn && origin != Self.stagingOrigin &&
                    pilotProjectURL == origin &&
                    origin.range(of: #"\Ahttps://[a-z0-9]{20}\.supabase\.co\z"#, options: .regularExpression) != nil {
            mode = .paidPilot
        } else {
            mode = nil
        }
    }

    func authClient() -> PhoneAuthClient? {
        guard let mode else { return nil }
        return PhoneAuthClient(baseURL: baseURL, key: key, stagingEmailOptIn: mode == .staging,
                               allowsAccountCreation: false, transport: transport)
    }

    func accepts(_ session: PhoneSession, riderID: UUID) -> Bool {
        guard let mode, UUID(uuidString: session.ownerID) == riderID else { return false }
        switch mode {
        case .staging: return session.email != nil
        case .paidPilot: return session.email == nil && PhoneAuthClient.indianPhoneNumber(session.phone) != nil
        }
    }

    static func isValidPIN(_ pin: String) -> Bool {
        pin.utf8.count == 6 && pin.utf8.allSatisfy { (48...57).contains($0) }
    }

    func orders(accessToken: String, riderID: UUID) async throws -> [DeliveryOrder] {
        let queue: Queue = try await rpc(
            isPaidPilot ? "hub_pilot_fulfillment_v1" : "hub_fulfillment_v1",
            parameters: ["p_hub_slug": Self.hub],
            accessToken: accessToken
        )
        guard queue.roles.contains("rider") else { throw Failure.forbidden }
        let assigned = queue.orders.filter { $0.riderID == riderID }
        guard Set(assigned.map(\.id)).count == assigned.count,
              assigned.allSatisfy({ isPaidPilot ? $0.isPaidPilotOrder : $0.isTestOrder }) else {
            throw Failure.requestFailed
        }
        return assigned
    }

    func activity(accessToken: String) async throws -> DeliveryActivity {
        guard mode == .staging else { throw Failure.invalidRequest }
        return try await rpc("staging_delivery_workspace_v1", parameters: [String: String](), accessToken: accessToken)
    }

    func submit(_ change: DeliveryActivityChange, accessToken: String) async throws {
        guard mode == .staging else { throw Failure.invalidRequest }
        let requestID = change.requestID.uuidString.lowercased()
        let receipt: ActivityReceipt
        switch change.action {
        case let .availability(available):
            receipt = try await rpc("staging_set_rider_availability_v1",
                                    parameters: AvailabilityUpdate(p_available: available, p_request_id: requestID),
                                    accessToken: accessToken)
        case let .pickup(id, revision), let .report(id, revision, _):
            guard revision.wholeMatch(of: #/[0-9a-f]{32}/#) != nil else { throw Failure.invalidRequest }
            var parameters = ["p_order_id": id.uuidString.lowercased(), "p_revision": revision, "p_request_id": requestID]
            parameters["p_category"] = change.category?.rawValue
            let endpoint = change.category == nil ? "staging_acknowledge_pickup_v1" : "staging_report_delivery_issue_v1"
            receipt = try await rpc(endpoint, parameters: parameters, accessToken: accessToken)
        }
        guard receipt.ok else { throw Failure.requestFailed }
    }

    private struct AvailabilityUpdate: Encodable {
        let p_available: Bool
        let p_request_id: String
    }

    private struct ActivityReceipt: Decodable {
        let ok: Bool
    }

    func confirmDelivery(
        orderID: UUID, pin: String, requestID: UUID, accessToken: String, riderID: UUID
    ) async throws {
        guard Self.isValidPIN(pin) else { throw Failure.invalidRequest }
        let rows: [Confirmation] = try await rpc(
            "advance_order_fulfillment_v1",
            parameters: [
                "p_order_id": orderID.uuidString.lowercased(),
                "p_action": "deliver",
                "p_request_id": requestID.uuidString.lowercased(),
                "p_delivery_pin": pin
            ],
            accessToken: accessToken
        )
        guard rows.count == 1, let result = rows.first, result.id == orderID, result.riderID == riderID else {
            throw Failure.requestFailed
        }
        if let code = result.errorCode { throw Self.failure(code: code) }
        guard result.status == .delivered else { throw Failure.requestFailed }
    }

    private func rpc<Parameters: Encodable, Value: Decodable>(
        _ name: String, parameters: Parameters, accessToken: String
    ) async throws -> Value {
        guard mode != nil else { throw Failure.invalidRequest }
        guard !accessToken.isEmpty else { throw Failure.sessionExpired }
        var request = URLRequest(url: baseURL.appending(path: "rest/v1/rpc").appending(path: name), timeoutInterval: 12)
        request.httpMethod = "POST"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue(key, forHTTPHeaderField: "apikey")
        request.setValue("Bearer " + accessToken, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(parameters)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await transport(request)
        } catch {
            throw Failure.requestFailed
        }
        guard let http = response as? HTTPURLResponse else { throw Failure.requestFailed }
        if http.statusCode == 401 { throw Failure.sessionExpired }
        if http.statusCode == 403 { throw Failure.forbidden }
        guard (200..<300).contains(http.statusCode) else {
            let error = try? JSONDecoder().decode(RPCError.self, from: data)
            // P0001 carries a known domain error in its message field.
            throw Self.failure(code: error?.code == "P0001" ? error?.message : error?.code)
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let field = try decoder.singleValueContainer()
            let timestamp = try field.decode(String.self)
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = formatter.date(from: timestamp) { return date }
            formatter.formatOptions = [.withInternetDateTime]
            guard let date = formatter.date(from: timestamp) else {
                throw DecodingError.dataCorruptedError(in: field, debugDescription: "Invalid delivery timestamp")
            }
            return date
        }
        guard let value = try? decoder.decode(Value.self, from: data) else { throw Failure.requestFailed }
        return value
    }

    private static func failure(code: String?) -> Failure {
        switch code {
        case "forbidden", "fulfillment_disabled", "42501": .forbidden
        case "pin_invalid": .invalidPIN
        case "pin_locked": .lockedPIN
        case "product_recall_hold": .recallHold
        case "lot_date_hold": .lotDateHold
        case "stale_transition", "request_conflict", "delivery_hold": .staleOrder
        case "invalid_action", "invalid_request": .invalidRequest
        default: .requestFailed
        }
    }

    private struct Queue: Decodable {
        let roles: [String]
        let orders: [DeliveryOrder]
    }

    private struct Confirmation: Decodable {
        let id: UUID
        let riderID: UUID
        let status: DeliveryOrder.Status
        let updatedAt: Date
        let errorCode: String?

        enum CodingKeys: String, CodingKey {
            case id = "order_id"
            case riderID = "rider_id"
            case status
            case updatedAt = "updated_at"
            case errorCode = "error_code"
        }
    }

    private struct RPCError: Decodable {
        let code: String?
        let message: String?
    }
}
