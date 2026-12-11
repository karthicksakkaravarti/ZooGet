import CoreLocation
import Foundation
import Observation

@MainActor
@Observable
final class BasketReservation {
    enum State {
        case idle(CheckoutNotice? = nil)
        case reserving
        case retry(CheckoutAttempt)
        case held(CheckoutReservation, releaseFailed: Bool = false)
        case releasing(CheckoutReservation)

        var reservation: CheckoutReservation? {
            switch self {
            case let .held(reservation, _), let .releasing(reservation): reservation
            default: nil
            }
        }

        var locked: Bool {
            if case .idle = self { return false }
            return true
        }
    }

    private let client: StorefrontClient
    private var ownerID: String?
    private var currentState: State = .idle()
    private(set) var inFlight = false

    init(client: StorefrontClient) {
        self.client = client
    }

    func state(for owner: String?) -> State {
        guard let owner, owner == ownerID else { return .idle() }
        return currentState
    }

    func reserve(
        for owner: String,
        accessToken: String,
        location: CLLocationCoordinate2D?,
        items: [CheckoutAttempt.Item],
        deliveryAddress: DeliveryAddressDetails? = nil
    ) async {
        guard !accessToken.isEmpty, !inFlight else { return }
        expireIfNeeded()
        let attempt: CheckoutAttempt
        switch state(for: owner) {
        case let .retry(previous): attempt = previous
        case .idle:
            guard let location, !items.isEmpty else { return }
            attempt = CheckoutAttempt(location: location, items: items, deliveryAddress: deliveryAddress)
        default: return
        }

        ownerID = owner
        currentState = .reserving
        inFlight = true
        defer { inFlight = false }
        do {
            let reservation = try await client.reserve(attempt, accessToken: accessToken)
            currentState = .held(reservation)
            expireIfNeeded()
        } catch let notice as CheckoutNotice {
            currentState = .idle(notice)
        } catch {
            // The server may already hold stock. Retry exactly the original request.
            currentState = .retry(attempt)
        }
    }

    func release(for owner: String, accessToken: String) async {
        guard !accessToken.isEmpty, !inFlight else { return }
        expireIfNeeded()
        guard case let .held(reservation, _) = state(for: owner) else { return }
        currentState = .releasing(reservation)
        inFlight = true
        defer { inFlight = false }
        do {
            let released = try await client.release(reservation.id, accessToken: accessToken)
            currentState = .idle(released ? .released : .reservationExpired)
        } catch {
            currentState = .held(reservation, releaseFailed: true)
            expireIfNeeded()
        }
    }

    func expireIfNeeded(at now: Date = .now) {
        if case let .held(reservation, _) = currentState, reservation.expiresAt <= now {
            currentState = .idle(.reservationExpired)
        }
    }

    func finishTestOrder(for owner: String, reservationID: UUID) {
        guard ownerID == owner, currentState.reservation?.id == reservationID else { return }
        currentState = .idle()
    }
}
