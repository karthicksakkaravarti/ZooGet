import MapKit
import SwiftUI

struct DeliveryAddressView: View {
    private enum Action: Equatable {
        case locate
        case select(UUID)
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize
    @FocusState private var searching: Bool
    @State private var query = ""
    @State private var mapQuery: String?
    @State private var draft: DeliveryAddressDraft?
    @State private var pendingRemoval: SavedDeliveryPlace?
    @State private var action: Action?
    @State private var feedback: String?
    @State private var checkingArea = false
    let model: StorefrontModel
    let language: Language

    private var english: Bool { language == .english }
    private var copy: DeliveryAddressCopy { language.deliveryAddressCopy }
    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canEdit: Bool { model.canEditDeliveryAddress && action == nil }

    private var matchingPlaces: [SavedDeliveryPlace] {
        let places = model.savedDeliveryPlaces
        guard !term.isEmpty else { return places }
        return places.filter { place in
            [place.label.title(.english), place.label.title(.tamil), place.destination.addressLine, place.destination.landmark]
                .contains { $0.localizedCaseInsensitiveContains(term) }
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    heading
                    searchBar
                    if let feedback {
                        DeliveryAddressFeedback(message: feedback, language: language,
                                                showSettings: model.locationStatus == .permissionDenied)
                    }
                    if action != nil {
                        ProgressView(checkingArea ? copy.checking : copy.locating)
                            .frame(maxWidth: .infinity)
                    }
                    let matches = matchingPlaces
                    if term.isEmpty { addressActions }
                    if model.deliveryPlaceStorageFailed {
                        if feedback != copy.storageFailed {
                            DeliveryAddressFeedback(message: copy.storageFailed, language: language)
                        }
                        Button {
                            if model.retryDeliveryPlaceStorage() { feedback = nil }
                        } label: {
                            Label(english ? "Retry saved addresses" : "முகவரிகளை மீண்டும் ஏற்று",
                                  systemImage: "arrow.clockwise")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(Brand.Action(fill: Brand.goldWash))
                        .accessibilityIdentifier("retry-saved-addresses")
                    }
                    if !matches.isEmpty {
                        savedPlaces(matches)
                    }
                    if !term.isEmpty {
                        mapResults
                    } else if matches.isEmpty, !model.deliveryPlaceStorageFailed {
                        emptyState
                    }
                }
                .frame(maxWidth: 560)
                .padding(18)
                .frame(maxWidth: .infinity)
                .disabled(action != nil)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Brand.cream.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(item: $draft) { draft in
                DeliveryAddressEditor(model: model, language: language, draft: draft, finish: { dismiss() })
                    .toolbar(.visible, for: .navigationBar)
            }
        }
        .tint(Brand.navy)
        .foregroundStyle(Brand.navy)
        .opacity(scenePhase == .active ? 1 : 0)
        .accessibilityHidden(scenePhase != .active)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(28)
        .interactiveDismissDisabled(action != nil)
        .task(id: action) {
            if let action { await perform(action) }
        }
        .onChange(of: term) { _, text in
            // Deleting or changing a local match should never start a remote search.
            mapQuery = !text.isEmpty && matchingPlaces.isEmpty && !model.deliveryPlaceStorageFailed ? text : nil
        }
        .onChange(of: model.account?.sessionID) { _, _ in dismiss() }
        .alert(english ? "Remove this address?" : "இந்த முகவரியை நீக்கவா?",
               isPresented: Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }),
               presenting: pendingRemoval) { place in
            Button(english ? "Remove" : "நீக்கு", role: .destructive) {
                feedback = model.deleteDeliveryPlace(place.id) ? nil : copy.storageFailed
            }
            .accessibilityIdentifier("confirm-remove-delivery-place")
            Button(english ? "Cancel" : "ரத்து செய்", role: .cancel) {}
        } message: { _ in
            Text(english ? "This removes the saved address from this device. Existing orders will stay the same."
                 : "இந்தச் சாதனத்திலிருந்து முகவரி நீக்கப்படும். ஏற்கெனவே செய்த ஆர்டர்கள் மாறாது.")
        }
    }

    @ViewBuilder
    private var mapResults: some View {
        if mapQuery == term {
            DeliveryPlaceSearch(
                query: term, language: language,
                onChoose: { result in start(.init(result: result)) },
                onAdd: { start(.init()) }
            )
            .id(term)
        } else {
            Button { mapQuery = term } label: {
                Label(english ? "Search Apple Maps" : "ஆப்பிள் வரைபடத்தில் தேடு", systemImage: "map")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(Brand.Action(fill: Brand.goldWash))
            .accessibilityIdentifier("search-delivery-map")
        }
    }

    private var heading: some View {
        HStack(spacing: 12) {
            Text(english ? "Select a location" : "இடத்தைத் தேர்ந்தெடுக்கவும்")
                .font(.title2.weight(.bold))
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityAddTraits(.isHeader)
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.subheadline.bold())
                    .frame(width: 34, height: 34)
                    .background(.white, in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(language.copy.close)
            .accessibilityIdentifier("close-delivery-address")
        }
    }

    private var searchBar: some View {
        let hint = typeSize >= .xLarge
            ? (english ? "Search places" : "இடம் தேடு")
            : (english ? "Search area, street or saved places" : "பகுதி, தெரு, முகவரியைத் தேடு")
        return HStack(spacing: 12) {
            Image(systemName: "magnifyingglass").foregroundStyle(Brand.muted).accessibilityHidden(true)
            TextField(hint, text: $query, prompt: Text(hint).foregroundColor(Brand.muted))
                .focused($searching)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit { searching = false }
                .privacySensitive()
                .accessibilityIdentifier("delivery-place-search")
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Brand.muted)
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(english ? "Clear search" : "தேடலை அழி")
                .accessibilityIdentifier("clear-delivery-place-search")
            }
        }
        .padding(.leading, 15)
        .padding(.trailing, query.isEmpty ? 15 : 2)
        .padding(.vertical, 4)
        .frame(minHeight: 54)
        .background(.white, in: .rect(cornerRadius: 16))
        .overlay {
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(searching ? Brand.gold : Brand.line)
                .allowsHitTesting(false)
        }
    }

    private var addressActions: some View {
        VStack(spacing: 0) {
            Button {
                feedback = nil
                searching = false
                action = .locate
            } label: {
                actionLabel(english ? "Use current location" : "தற்போதைய இடத்தைப் பயன்படுத்து", icon: "location.fill")
            }
            .accessibilityIdentifier("use-device-delivery-location")
            Divider().padding(.leading, 66)
            Button { start(.init()) } label: {
                actionLabel(english ? "Add new address" : "புதிய முகவரியைச் சேர்", icon: "plus")
            }
            .accessibilityIdentifier("add-delivery-address")
        }
        .buttonStyle(.plain)
        .background(.white, in: .rect(cornerRadius: 20))
        .disabled(!canEdit)
    }

    private func actionLabel(_ text: String, icon: String) -> some View {
        HStack(spacing: 13) {
            Image(systemName: icon)
                .frame(width: 38, height: 38)
                .background(Brand.goldWash, in: .rect(cornerRadius: 12))
                .accessibilityHidden(true)
            Text(text).frame(maxWidth: .infinity, alignment: .leading).multilineTextAlignment(.leading)
            Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(Brand.muted).accessibilityHidden(true)
        }
        .font(.body.weight(.semibold))
        .padding(14)
        .contentShape(Rectangle())
    }

    private func savedPlaces(_ matches: [SavedDeliveryPlace]) -> some View {
        let selectedID = model.locationStatus == .inside ? model.selectedDeliveryPlace?.id : nil
        return VStack(alignment: .leading, spacing: 12) {
            Text(english ? "Saved addresses" : "சேமித்த முகவரிகள்")
                .font(.title3.weight(.bold))
                .accessibilityAddTraits(.isHeader)
            ForEach(matches) { place in
                SavedDeliveryPlaceCard(
                    place: place, language: language, isSelected: selectedID == place.id,
                    onSelect: {
                        feedback = nil
                        searching = false
                        action = .select(place.id)
                    },
                    onEdit: { start(.init(place: place)) },
                    onRemove: {
                        searching = false
                        pendingRemoval = place
                    },
                    onPin: { feedback = model.toggleDeliveryPlacePin(place.id) ? nil : copy.storageFailed }
                )
            }
        }
        .disabled(!canEdit)
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image("DeliveryArea").resizable().scaledToFit().frame(maxWidth: 300).accessibilityHidden(true)
            Text(english ? "No saved addresses yet" : "சேமித்த முகவரிகள் இல்லை")
                .font(.headline)
            Text(english ? "Save a place for faster checkout on this device."
                 : "அடுத்த முறை விரைவாக ஆர்டர் செய்ய இந்தச் சாதனத்தில் முகவரியைச் சேமிக்கவும்.")
                .font(.subheadline)
                .foregroundStyle(Brand.muted)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .accessibilityIdentifier("delivery-places-empty")
    }

    private func start(_ newDraft: DeliveryAddressDraft) {
        guard model.canEditDeliveryAddress else { return }
        searching = false
        feedback = nil
        draft = newDraft
    }

    private func perform(_ requested: Action) async {
        defer {
            checkingArea = false
            action = nil
        }
        let status: LocationStatus?
        switch requested {
        case .locate:
            guard let coordinate = await model.suggestedDeliveryCoordinate() else {
                feedback = model.locationStatus == .permissionDenied ? copy.denied : copy.locationFailed
                return
            }
            guard !Task.isCancelled else { return }
            checkingArea = true
            status = await model.checkDeliveryCoverage(at: coordinate)
            if status == .inside, !Task.isCancelled {
                start(.init(coordinate: coordinate))
                return
            }
        case let .select(id):
            checkingArea = true
            status = await model.selectDeliveryPlace(id)
        }
        guard !Task.isCancelled else { return }
        switch status {
        case .inside, .outside: dismiss()
        default: feedback = model.deliveryPlaceStorageFailed ? copy.storageFailed : copy.failed
        }
    }
}

struct DeliveryAddressFeedback: View {
    @Environment(\.openURL) private var openURL
    let message: String
    let language: Language
    var showSettings = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(message, systemImage: "info.circle")
                .font(.subheadline.weight(.medium))
                .accessibilityIdentifier("delivery-address-feedback")
            if showSettings, let settings = URL(string: UIApplication.openSettingsURLString) {
                Button(language == .english ? "Open Settings" : "அமைப்புகளைத் திற") { openURL(settings) }
                    .buttonStyle(Brand.Action(fill: .white))
                    .accessibilityIdentifier("delivery-location-settings")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Brand.goldWash, in: .rect(cornerRadius: 16))
        .onAppear { AccessibilityNotification.Announcement(message).post() }
    }
}

struct DeliveryAddressLines: View {
    @Environment(\.scenePhase) private var scenePhase
    let addressLine: String
    let landmark: String
    let language: Language

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(addressLine).font(.subheadline.weight(.semibold))
            Text("\(language.deliveryAddressCopy.landmark) · \(landmark)").font(.footnote)
        }
        .privacySensitive()
        .redacted(reason: scenePhase == .active ? [] : .privacy)
        .accessibilityHidden(scenePhase != .active)
    }
}

struct DeliveryAddressCopy {
    let title: String
    let setAddress: String
    let editAddress: String
    let addressLine: String
    let landmark: String
    let confirm: String
    let pinHint: String
    let mapLabel: String
    let locating: String
    let useLocation: String
    let checking: String
    let moveMap: String
    let outside: String
    let failed: String
    let invalid: String
    let denied: String
    let locationFailed: String
    let storageFailed: String
}

extension Language {
    var deliveryAddressCopy: DeliveryAddressCopy {
        switch self {
        case .english:
            DeliveryAddressCopy(
                title: "Delivery address", setAddress: "Set delivery address", editAddress: "Edit delivery address",
                addressLine: "House number and street", landmark: "Nearby landmark", confirm: "Confirm delivery address",
                pinHint: "Move the map until the pin marks your drop-off spot.",
                mapLabel: "Delivery pin map", locating: "Finding location…", useLocation: "Use my location",
                checking: "Checking delivery area…", moveMap: "Move the map to set your pin.",
                outside: "This pin is outside the delivery area. Move it within Ramanathapuram city center.",
                failed: "We couldn’t check this address. Try again.",
                invalid: "Enter a house number and street (up to 160 characters) and a landmark (up to 120).",
                denied: "Location access is off. Allow it in Settings or place a pin on the map.",
                locationFailed: "We couldn’t find your location. Try again or place a pin on the map.",
                storageFailed: "We couldn’t access saved addresses on this device. Please try again."
            )
        case .tamil:
            DeliveryAddressCopy(
                title: "விநியோக முகவரி", setAddress: "விநியோக முகவரியைச் சேர்", editAddress: "விநியோக முகவரியை மாற்று",
                addressLine: "வீட்டு எண் மற்றும் தெரு", landmark: "அருகிலுள்ள அடையாளம்",
                confirm: "விநியோக முகவரியை உறுதிசெய்",
                pinHint: "பொருட்களைப் பெறும் இடத்தில் முள் இருக்குமாறு வரைபடத்தை நகர்த்தவும்.",
                mapLabel: "விநியோக இட வரைபடம்", locating: "இடம் தேடப்படுகிறது…", useLocation: "எனது இருப்பிடத்தைப் பயன்படுத்து",
                checking: "விநியோகப் பகுதி சரிபார்க்கப்படுகிறது…", moveMap: "முள்ளை வைக்க வரைபடத்தை நகர்த்தவும்.",
                outside: "இந்த இடம் விநியோகப் பகுதிக்கு வெளியே உள்ளது. இராமநாதபுரம் நகர மையத்திற்குள் முள்ளை நகர்த்தவும்.",
                failed: "முகவரியைச் சரிபார்க்க முடியவில்லை. மீண்டும் முயற்சிக்கவும்.",
                invalid: "வீட்டு எண், தெருவை 160 எழுத்துகளுக்குள்ளும் அடையாளத்தை 120 எழுத்துகளுக்குள்ளும் உள்ளிடவும்.",
                denied: "இருப்பிட அனுமதி இல்லை. அமைப்புகளில் அனுமதிக்கவும் அல்லது வரைபடத்தில் இடத்தைக் குறிக்கவும்.",
                locationFailed: "இருப்பிடத்தைக் கண்டறிய முடியவில்லை. மீண்டும் முயலவும் அல்லது வரைபடத்தில் இடத்தைக் குறிக்கவும்.",
                storageFailed: "இந்தச் சாதனத்தில் சேமித்த முகவரிகளை அணுக முடியவில்லை. மீண்டும் முயலவும்."
            )
        }
    }
}
