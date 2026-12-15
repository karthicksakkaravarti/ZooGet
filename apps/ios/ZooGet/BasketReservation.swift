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

        var deliveryAddress: DeliveryAddressDetails? {
            if case let .retry(attempt) = self { return attempt.deliveryAddress }
            return reservation?.deliveryAddress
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
        let nextState: State
        do {
            let reservation = try await client.reserve(attempt, accessToken: accessToken)
            nextState = .held(reservation)
        } catch let notice as CheckoutNotice {
            nextState = .idle(notice)
        } catch {
            // The server may already hold stock. Retry exactly the original request.
            nextState = .retry(attempt)
        }
        guard ownerID == owner else { return }
        currentState = nextState
        expireIfNeeded()
    }

    func release(for owner: String, accessToken: String) async {
        guard !accessToken.isEmpty, !inFlight else { return }
        expireIfNeeded()
        guard case let .held(reservation, _) = state(for: owner) else { return }
        currentState = .releasing(reservation)
        inFlight = true
        defer { inFlight = false }
        let nextState: State
        do {
            let released = try await client.release(reservation.id, accessToken: accessToken)
            nextState = .idle(released ? .released : .reservationExpired)
        } catch {
            nextState = .held(reservation, releaseFailed: true)
        }
        guard ownerID == owner else { return }
        currentState = nextState
        expireIfNeeded()
    }

    func clearLocalState(for owner: String) {
        guard ownerID == owner else { return }
        ownerID = nil
        currentState = .idle()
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
