import MapKit
import SwiftUI

struct DeliverySearchResult: Identifiable {
    let id = UUID()
    let title: String
    let subtitle: String?
    let coordinate: CLLocationCoordinate2D

    init?(_ item: MKMapItem) {
        let place = item.placemark
        guard CLLocationCoordinate2DIsValid(place.coordinate),
              let title = (item.name ?? place.name)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !title.isEmpty else { return nil }
        self.title = title
        coordinate = place.coordinate
        let details = [place.subLocality, place.locality, place.administrativeArea]
            .compactMap { $0 }
            .filter { !$0.isEmpty && $0 != title }
            .joined(separator: ", ")
        subtitle = details.isEmpty ? nil : details
    }
}

/// Only explicit search text reaches Apple Maps. Saved address fields and landmarks stay out of the request.
struct DeliveryPlaceSearch: View {
    let query: String
    let language: Language
    let onChoose: (DeliverySearchResult) -> Void
    let onAdd: () -> Void

    @State private var search: MKLocalSearch?
    @State private var results: [DeliverySearchResult] = []
    @State private var loading = true
    @State private var failed = false
    @State private var retry = 0

    private var english: Bool { language == .english }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(english ? "Apple Maps" : "ஆப்பிள் வரைபடம்")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            if query.count < 2 {
                Text(english ? "Type at least two characters to search." : "தேடக் குறைந்தது இரண்டு எழுத்துகளை உள்ளிடவும்.")
                    .font(.subheadline)
                    .foregroundStyle(Brand.muted)
            } else if loading {
                ProgressView(english ? "Searching nearby…" : "அருகில் தேடுகிறோம்…")
                    .frame(maxWidth: .infinity, minHeight: 60)
            } else if results.isEmpty {
                Label(failed
                      ? (english ? "Map search is unavailable." : "வரைபடத்தில் தேட முடியவில்லை.")
                      : (english ? "No matching places" : "பொருந்தும் இடங்கள் இல்லை"),
                      systemImage: failed ? "wifi.exclamationmark" : "magnifyingglass")
                    .font(.body.weight(.semibold))
                    .accessibilityIdentifier("delivery-search-empty")
                Text(english ? "Try a nearby street or place the pin yourself."
                     : "அருகிலுள்ள தெருவைத் தேடவும் அல்லது வரைபடத்தில் இடத்தைக் குறிக்கவும்.")
                    .font(.subheadline)
                    .foregroundStyle(Brand.muted)
                if failed {
                    Button(english ? "Try again" : "மீண்டும் முயல்க") { retry += 1 }
                        .buttonStyle(Brand.Action(fill: Brand.goldWash))
                        .accessibilityIdentifier("delivery-search-retry")
                }
            } else {
                ForEach(results) { result in
                    Button {
                        onChoose(result)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "mappin.circle")
                                .font(.title2)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(verbatim: result.title).font(.body.weight(.semibold))
                                if let subtitle = result.subtitle {
                                    Text(verbatim: subtitle).font(.subheadline).foregroundStyle(Brand.muted)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .multilineTextAlignment(.leading)
                            .privacySensitive()
                            Image(systemName: "chevron.right").font(.caption.bold()).accessibilityHidden(true)
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("delivery-search-result")
                    Divider()
                }
            }
            Button(action: onAdd) {
                Label(english ? "Place a pin on the map" : "வரைபடத்தில் இடத்தைக் குறி", systemImage: "map")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(Brand.Action(fill: Brand.goldWash))
            .accessibilityIdentifier("delivery-search-manual")
        }
        .padding(16)
        .background(.white, in: .rect(cornerRadius: 20))
        .task(id: retry) { await lookUp() }
        .onDisappear {
            search?.cancel()
            search = nil
        }
    }

    // The caller keys the view by trimmed query, so edits cancel the previous debounce or active request.
    private func lookUp() async {
        guard query.count >= 2 else { return }
        loading = true
        failed = false
        do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
        guard !Task.isCancelled else { return }
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        request.resultTypes = [.address, .pointOfInterest]
        request.region = MKCoordinateRegion(
            center: DeliveryAddressDraft.cityCenter, latitudinalMeters: 18_000, longitudinalMeters: 18_000
        )
        let operation = MKLocalSearch(request: request)
        search = operation
        defer {
            if search === operation {
                search = nil
                loading = false
            }
        }
        do {
            let response = try await operation.start()
            guard !Task.isCancelled, search === operation else { return }
            results = Array(response.mapItems.compactMap(DeliverySearchResult.init).prefix(6))
        } catch {
            guard !Task.isCancelled, search === operation else { return }
            results = []
            failed = (error as? MKError)?.code != .placemarkNotFound
        }
    }
}
